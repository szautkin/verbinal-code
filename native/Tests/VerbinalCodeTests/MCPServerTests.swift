import XCTest
import Foundation
import TestSupport
@testable import VerbinalCode

@MainActor
final class MCPServerTests: XCTestCase {
    private func rpc(_ obj: [String: Any]) -> Data { try! JSONRPC.request(obj) }
    private func parse(_ data: Data?) -> [String: Any]? { (try? JSONRPC.response(data)) ?? nil }

    func testInitialize() {
        let server = MCPServer(tools: VerbinalTools.all(model: .shared))
        let resp = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                            "params": ["protocolVersion": "2024-11-05"]])))
        let result = resp?["result"] as? [String: Any]
        let info = result?["serverInfo"] as? [String: Any]
        XCTAssertEqual(info?["name"] as? String, "verbinal-code")
        // Instance identity — lets a client tell WHICH instance/build it reached (stale/duplicate-instance
        // diagnosis). pid is this process; build/buildStamp identify the binary.
        XCTAssertEqual(info?["pid"] as? Int, Int(getpid()))
        XCTAssertNotNil(info?["build"] as? String)
        XCTAssertNotNil(info?["buildStamp"] as? String)
        XCTAssertEqual(resp?["id"] as? Int, 1)
    }

    func testToolsList() {
        let server = MCPServer(tools: VerbinalTools.all(model: .shared))
        let resp = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])))
        let tools = (resp?["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        let names = Set((tools ?? []).compactMap { $0["name"] as? String })
        XCTAssertTrue(names.isSuperset(of: ["camera_orbit", "select_function", "get_current_view",
                                            "set_view_mode", "set_category_style", "show_info"]))
        XCTAssertTrue(names.contains("apply_edit"), "code-edit tools are always listed; the person decides per kind (Edit code asks by default)")
    }

    func testToolCallDescribe() {
        let server = MCPServer(tools: VerbinalTools.all(model: .shared))
        let call: [String: Any] = ["jsonrpc": "2.0", "id": 3, "method": "tools/call",
                                   "params": ["name": "describe_app", "arguments": [String: Any]()]]
        let resp = parse(server.handle(rpc(call)))
        let content = (resp?["result"] as? [String: Any])?["content"] as? [[String: Any]]
        XCTAssertTrue((content?.first?["text"] as? String)?.hasPrefix("Verbinal Code — a native macOS app.") ?? false, "describe_app returns the CodeWorld overview, not just any string mentioning Verbinal")
    }

    /// A misnamed argument must FAIL LOUDLY, never silently no-op: `camera_orbit {"azimuthDeg": 15}`
    /// used to return "ok" while doing nothing — the calling agent believed it had acted. The -32602
    /// names the valid params so the agent can self-correct in one round-trip.
    func testUnknownArgumentKeyIsRejectedWithValidList() {
        let server = MCPServer(tools: VerbinalTools.all(model: .shared))
        let call: [String: Any] = ["jsonrpc": "2.0", "id": 7, "method": "tools/call",
                                   "params": ["name": "camera_orbit", "arguments": ["azimuthDeg": 15]]]
        let err = (parse(server.handle(rpc(call)))?["error"] as? [String: Any])
        XCTAssertEqual(err?["code"] as? Int, -32602)
        let msg = err?["message"] as? String ?? ""
        XCTAssertTrue(msg.contains("unknown argument `azimuthDeg`"), "names the bad key: \(msg)")
        XCTAssertTrue(msg.contains("azimuth") && msg.contains("elevation"), "lists the valid params: \(msg)")
    }

    /// And a recognizable-but-empty motion call says "nothing to do" instead of pretending to act.
    func testCameraOrbitWithNoMotionSaysSo() {
        let server = MCPServer(tools: VerbinalTools.all(model: .shared))
        let call: [String: Any] = ["jsonrpc": "2.0", "id": 8, "method": "tools/call",
                                   "params": ["name": "camera_orbit", "arguments": [String: Any]()]]
        let content = (parse(server.handle(rpc(call)))?["result"] as? [String: Any])?["content"] as? [[String: Any]]
        XCTAssertEqual(content?.first?["text"] as? String, "nothing to do — pass azimuth and/or elevation (degrees)")
    }

    /// focus_base takes `id` as an alias for `base` — the one tool whose param name differed from every
    /// sibling was a reliable agent stumble.
    func testFocusBaseAcceptsIdAlias() {
        let server = MCPServer(tools: VerbinalTools.all(model: .shared))
        let call: [String: Any] = ["jsonrpc": "2.0", "id": 9, "method": "tools/call",
                                   "params": ["name": "focus_base", "arguments": ["id": "base:nonexistent"]]]
        let content = (parse(server.handle(rpc(call)))?["result"] as? [String: Any])?["content"] as? [[String: Any]]
        let text = content?.first?["text"] as? String ?? ""
        XCTAssertTrue(text.hasPrefix("unknown island"), "the alias reaches the action (a schema reject would be -32602): \(text)")
    }

    func testUnknownMethodAndTool() {
        let server = MCPServer(tools: [])
        let bogus = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 4, "method": "bogus"])))
        XCTAssertEqual((bogus?["error"] as? [String: Any])?["code"] as? Int, -32601, "unknown method → -32601 Method not found")
        XCTAssertNil(server.handle(rpc(["jsonrpc": "2.0", "method": "notifications/initialized"])), "notifications get no reply")
    }

    func testFrameCodecRoundTrip() throws {
        for mode in [FrameCodec.Mode.ndjson, .contentLength] {
            let payload = Data(#"{"jsonrpc":"2.0","method":"ping"}"#.utf8)
            let dec = FrameCodec.Decoder(mode: mode)
            XCTAssertEqual(try dec.feed(FrameCodec.encode(payload, mode: mode)), [payload])
        }
    }

    /// End-to-end over a real unix socket: server accepts, MCPServer serves, client gets the reply.
    func testSocketRoundTrip() async throws {
        let path = NSTemporaryDirectory() + "verbinal-mcp-\(getpid()).sock"
        let server = SocketServer(socketPath: path)
        try server.start()
        defer { server.stop() }
        let mcp = MCPServer(tools: VerbinalTools.all(model: .shared))
        let serveTask = Task { for await t in server.connections { Task { await mcp.serve(on: t) } } }
        defer { serveTask.cancel() }

        let client = SocketTransport.client(socketPath: path)
        defer { Task { await client.close() } }
        let request = rpc(["jsonrpc": "2.0", "id": 9, "method": "tools/list"])   // build off the hot path

        // Bound the whole client exchange (connect → send → first reply): if serve/accept is broken and no
        // reply ever arrives, the `for try await` would hang forever and stall CI. The timeout converts
        // that into a fast, explicit failure.
        let got = try await Self.withTimeout(seconds: 5) {
            try await client.start()
            try await client.send(request)
            for try await frame in client.incoming { return frame }
            return Data()                        // stream ended with no frame → fails the assert below
        }

        let tools = (parse(got)?["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        let names = Set((tools ?? []).compactMap { $0["name"] as? String })
        XCTAssertGreaterThan(names.count, 5, "round-tripped tools/list over the socket")
        XCTAssertTrue(names.contains("camera_orbit"), "the socket round-tripped the REAL tool list, not a garbled frame")
    }

    struct TimeoutError: Error {}
    /// Run `op`, failing with `TimeoutError` if it hasn't finished within `seconds` — so a broken serve
    /// makes the test fail fast instead of hanging the suite. Races the work against a sleep and cancels
    /// the loser. `nonisolated` so the child tasks run off the main actor.
    nonisolated static func withTimeout<T: Sendable>(seconds: Double, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await op() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TimeoutError()
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw TimeoutError() }
            return first
        }
    }

    func testToolCallRejectsMistypedArgument() {
        let server = MCPServer(tools: VerbinalTools.all(model: .shared))
        // `set_view_mode` wants a string `mode`; passing an array is Invalid params (-32602), not a silent
        // coercion to the default — the exact "array where a string is expected" case the validator guards.
        let resp = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": ["name": "set_view_mode", "arguments": ["mode": ["function"]]]])))
        XCTAssertEqual((resp?["error"] as? [String: Any])?["code"] as? Int, -32602)
    }

    func testToolCallAcceptsNumericStringForNumber() {
        let server = MCPServer(tools: VerbinalTools.all(model: .shared))
        // The tools coerce numeric strings, so the validator must NOT reject "200" for a number param.
        let resp = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 6, "method": "tools/call",
            "params": ["name": "list_files", "arguments": ["limit": "200"]]])))
        XCTAssertNil(resp?["error"], "a numeric string is a valid number arg (matches the tools' coercion)")
        XCTAssertNotNil(resp?["result"], "valid call returns a result")
    }

    func testToolCallRejectsMissingRequiredArgument() {
        let server = MCPServer(tools: VerbinalTools.all(model: .shared))
        // `select_file` requires `path` (its closure has a `?? ""` failure sentinel, not a meaningful
        // default). Omitting it is Invalid params (-32602), and the message names the missing param.
        let resp = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 10, "method": "tools/call",
            "params": ["name": "select_file", "arguments": [String: Any]()]])))
        let error = resp?["error"] as? [String: Any]
        XCTAssertEqual(error?["code"] as? Int, -32602)
        XCTAssertTrue((error?["message"] as? String)?.contains("path") ?? false, "message names the missing param")
        XCTAssertNil(resp?["result"])
    }

    func testToolCallRejectsOneMissingOfSeveralRequired() {
        let server = MCPServer(tools: VerbinalTools.all(model: .shared))
        // `set_construct` requires both `node` and `construct`. Supplying only `node` still fails (-32602),
        // and the report points at the one that's missing.
        let resp = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 11, "method": "tools/call",
            "params": ["name": "set_construct", "arguments": ["node": "fn:foo"]]])))
        let error = resp?["error"] as? [String: Any]
        XCTAssertEqual(error?["code"] as? Int, -32602)
        XCTAssertTrue((error?["message"] as? String)?.contains("construct") ?? false)
    }

    func testExplicitNullForRequiredArgumentIsMissing() {
        let server = MCPServer(tools: VerbinalTools.all(model: .shared))
        // An explicit JSON null is treated as omitted (matching the type-validator + the tools' coercion):
        // it must not sneak past the required check as "present".
        let resp = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 12, "method": "tools/call",
            "params": ["name": "select_file", "arguments": ["path": NSNull()]]])))
        XCTAssertEqual((resp?["error"] as? [String: Any])?["code"] as? Int, -32602)
    }

    func testToolCallAllowsOmittedOptionalArguments() {
        let server = MCPServer(tools: VerbinalTools.all(model: .shared))
        // These tools all give every param a MEANINGFUL default (`?? "function"`, all-optional, `?? 0`), so
        // an empty `arguments` is a valid call — enforcement must NOT over-restrict them.
        for name in ["set_view_mode", "find_nodes", "camera_orbit", "list_files", "capture_scene"] {
            let resp = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 13, "method": "tools/call",
                "params": ["name": name, "arguments": [String: Any]()]])))
            XCTAssertNil(resp?["error"], "\(name) has only optional params; omitting them must still succeed")
            XCTAssertNotNil(resp?["result"], "\(name) returns a result with no args")
        }
    }

    func testToolsListAdvertisesRequired() {
        let server = MCPServer(tools: VerbinalTools.all(model: .shared))
        let resp = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 14, "method": "tools/list"])))
        let tools = (resp?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        let byName = Dictionary(uniqueKeysWithValues: tools.compactMap { t -> (String, [String: Any])? in
            (t["name"] as? String).map { ($0, t) }
        })
        // A required-bearing tool advertises its `required` array in the schema…
        let selectFileReq = (byName["select_file"]?["inputSchema"] as? [String: Any])?["required"] as? [String]
        XCTAssertEqual(selectFileReq, ["path"])
        let setConstructReq = Set((byName["set_construct"]?["inputSchema"] as? [String: Any])?["required"] as? [String] ?? [])
        XCTAssertEqual(setConstructReq, ["node", "construct", "why"], "a change also requires its `why`")
        // …and an all-optional tool advertises none.
        XCTAssertNil((byName["set_view_mode"]?["inputSchema"] as? [String: Any])?["required"],
                     "a tool with a meaningful default must not declare `required`")
    }

    func testMalformedRequestWithIdGetsInvalidRequest() {
        let server = MCPServer(tools: [])
        // Valid JSON, has an id, but no `method` → -32600 (previously: silent nil, leaving the client hung).
        let resp = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 7, "params": [String: Any]()])))
        XCTAssertEqual((resp?["error"] as? [String: Any])?["code"] as? Int, -32600)
        // No id and no method → a notification, still no reply.
        XCTAssertNil(server.handle(rpc(["jsonrpc": "2.0", "params": [String: Any]()])))
    }
}
