import XCTest
import Foundation
@testable import VerbinalCode

@MainActor
final class MCPServerTests: XCTestCase {
    private func rpc(_ obj: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: obj) }
    private func parse(_ data: Data?) -> [String: Any]? {
        guard let data else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    func testInitialize() {
        let server = MCPServer(tools: VerbinalTools.all())
        let resp = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                            "params": ["protocolVersion": "2024-11-05"]])))
        let result = resp?["result"] as? [String: Any]
        XCTAssertEqual((result?["serverInfo"] as? [String: Any])?["name"] as? String, "verbinal-code")
        XCTAssertEqual(resp?["id"] as? Int, 1)
    }

    func testToolsList() {
        let server = MCPServer(tools: VerbinalTools.all())
        let resp = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])))
        let tools = (resp?["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        let names = Set((tools ?? []).compactMap { $0["name"] as? String })
        XCTAssertTrue(names.isSuperset(of: ["camera_orbit", "select_function", "get_current_view",
                                            "set_view_mode", "set_category_style", "show_info"]))
        XCTAssertFalse(names.contains("apply_edit"), "code-edit tools must be off unless VERBINAL_MCP_ALLOW_EDIT")
    }

    func testToolCallDescribe() {
        let server = MCPServer(tools: VerbinalTools.all())
        let call: [String: Any] = ["jsonrpc": "2.0", "id": 3, "method": "tools/call",
                                   "params": ["name": "describe_app", "arguments": [String: Any]()]]
        let resp = parse(server.handle(rpc(call)))
        let content = (resp?["result"] as? [String: Any])?["content"] as? [[String: Any]]
        XCTAssertTrue((content?.first?["text"] as? String)?.contains("Verbinal") ?? false)
    }

    func testUnknownMethodAndTool() {
        let server = MCPServer(tools: [])
        XCTAssertNotNil(parse(server.handle(rpc(["jsonrpc": "2.0", "id": 4, "method": "bogus"])))?["error"])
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
        let mcp = MCPServer(tools: VerbinalTools.all())
        let serveTask = Task { for await t in server.connections { Task { await mcp.serve(on: t) } } }
        defer { serveTask.cancel() }

        let client = SocketTransport.client(socketPath: path)
        try await client.start()
        try await client.send(rpc(["jsonrpc": "2.0", "id": 9, "method": "tools/list"]))

        var got: Data?
        for try await frame in client.incoming { got = frame; break }
        await client.close()

        let tools = (parse(got)?["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        XCTAssertGreaterThan(tools?.count ?? 0, 5, "round-tripped tools/list over the socket")
    }

    func testToolCallRejectsMistypedArgument() {
        let server = MCPServer(tools: VerbinalTools.all())
        // `set_view_mode` wants a string `mode`; passing an array is Invalid params (-32602), not a silent
        // coercion to the default — the exact "array where a string is expected" case the validator guards.
        let resp = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 5, "method": "tools/call",
            "params": ["name": "set_view_mode", "arguments": ["mode": ["function"]]]])))
        XCTAssertEqual((resp?["error"] as? [String: Any])?["code"] as? Int, -32602)
    }

    func testToolCallAcceptsNumericStringForNumber() {
        let server = MCPServer(tools: VerbinalTools.all())
        // The tools coerce numeric strings, so the validator must NOT reject "200" for a number param.
        let resp = parse(server.handle(rpc(["jsonrpc": "2.0", "id": 6, "method": "tools/call",
            "params": ["name": "list_files", "arguments": ["limit": "200"]]])))
        XCTAssertNil(resp?["error"], "a numeric string is a valid number arg (matches the tools' coercion)")
        XCTAssertNotNil(resp?["result"], "valid call returns a result")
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
