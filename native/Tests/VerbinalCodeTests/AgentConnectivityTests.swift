import XCTest
@testable import VerbinalCode

/// A1 of dev_info/agent-transparency-plan.md: the bridge keeps an assistant connected through app restarts, and the
/// app knows — and can close — every assistant connected. Driven as real JSON-RPC conversations over in-memory pipes.
@MainActor
final class AgentConnectivityTests: XCTestCase {

    // MARK: the bridge

    func testWhileTheAppIsClosedTheBridgeAnswersTheAssistantItself() async throws {
        let manifest = try manifestCache(saving: [["name": "camera_orbit", "description": "orbit"]])
        let rig = BridgeRig(manifest: manifest)
        rig.start()

        try await rig.assistant.send(rpc(1, "initialize", ["protocolVersion": "2025-06-18"]))
        let hello = try XCTUnwrapAsync(await rig.toAssistant.next { $0["id"] as? Int == 1 })
        let result = try XCTUnwrap(hello["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
        let words = try XCTUnwrap(result["instructions"] as? String)
        XCTAssertTrue(words.contains("Verbinal Code is not running"), words)
        XCTAssertTrue(words.contains("start_session"), "the handshake already says how to begin")

        try await rig.assistant.send(rpc(2, "tools/list"))
        let list = try XCTUnwrapAsync(await rig.toAssistant.next { $0["id"] as? Int == 2 })
        let tools = try XCTUnwrap((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.first?["name"] as? String, "camera_orbit", "the tools the app listed last")

        try await rig.assistant.send(rpc(3, "tools/call", ["name": "camera_orbit", "arguments": [:]]))
        let call = try XCTUnwrapAsync(await rig.toAssistant.next { $0["id"] as? Int == 3 })
        let callResult = try XCTUnwrap(call["result"] as? [String: Any])
        XCTAssertEqual(callResult["isError"] as? Bool, true, "a tool error the assistant reads, not a protocol error")
        await rig.end()
    }

    func testWhenTheAppAppearsTheBridgeIntroducesItselfAndReplaysTheHandshake() async throws {
        let rig = BridgeRig(manifest: try manifestCache(saving: []))
        rig.start()
        try await rig.assistant.send(rpc(1, "initialize", ["protocolVersion": "2024-11-05",
                                                            "clientInfo": ["name": "claude-ai", "version": "0.1.0"]]))
        _ = await rig.toAssistant.next { $0["id"] as? Int == 1 }                 // answered by the bridge (app closed)
        try await rig.assistant.send(note("notifications/initialized"))

        let app = rig.appArrives()
        let intro = try XCTUnwrapAsync(await app.inbox.next())
        XCTAssertEqual(intro["method"] as? String, AgentSession.relayNotification, "the bridge introduces itself FIRST")
        let introParams = try XCTUnwrap(intro["params"] as? [String: Any])
        XCTAssertNotNil(AgentSession.relayFingerprint(introduction: introParams))
        XCTAssertEqual(AgentSession.relayIdentity(introduction: introParams)?.pid, getpid())

        let replay = try XCTUnwrapAsync(await app.inbox.next())
        XCTAssertEqual(replay["method"] as? String, "initialize", "then replays the assistant's handshake")
        XCTAssertEqual(((replay["params"] as? [String: Any])?["clientInfo"] as? [String: Any])?["name"] as? String, "claude-ai")
        try await app.end.send(json(["jsonrpc": "2.0", "id": replay["id"]!, "result": ["serverInfo": ["name": "verbinal-code"]]]))
        let initialized = try XCTUnwrapAsync(await app.inbox.next())
        XCTAssertEqual(initialized["method"] as? String, "notifications/initialized")
        let changed = try XCTUnwrapAsync(await rig.toAssistant.next { $0["method"] != nil })
        XCTAssertEqual(changed["method"] as? String, "notifications/tools/list_changed", "the assistant re-reads its tools")

        // From now on it relays — and a tools/list answer refreshes the cache for the next time the app is away.
        try await rig.assistant.send(rpc(6, "tools/list"))
        let asked = try XCTUnwrapAsync(await app.inbox.next())
        XCTAssertEqual(asked["id"] as? Int, 6)
        try await app.end.send(json(["jsonrpc": "2.0", "id": 6, "result": ["tools": [["name": "select_node"]]]]))
        _ = await rig.toAssistant.next { $0["id"] as? Int == 6 }
        XCTAssertEqual((rig.manifest.load().first as? [String: Any])?["name"] as? String, "select_node")
        await rig.end()
    }

    func testARequestTheAppWasHoldingWhenItQuitGetsAnAnswer() async throws {
        let rig = BridgeRig(manifest: try manifestCache(saving: []))
        let app = rig.appArrives()
        rig.start()
        _ = await app.inbox.next()                                               // the introduction
        try await rig.assistant.send(rpc(7, "tools/call", ["name": "reanalyze", "arguments": [:]]))
        let held = try XCTUnwrapAsync(await app.inbox.next())
        XCTAssertEqual(held["id"] as? Int, 7)
        await app.end.close()                                                    // the app quits mid-call
        let answer = try XCTUnwrapAsync(await rig.toAssistant.next { $0["id"] as? Int == 7 })
        let message = try XCTUnwrap((answer["error"] as? [String: Any])?["message"] as? String)
        XCTAssertTrue(message.contains("closed before answering tools/call"), message)
        await rig.end()
    }

    func testTheAppClosingABridgeEndsItWithTheReason() async throws {
        let rig = BridgeRig(manifest: try manifestCache(saving: []))
        let app = rig.appArrives()
        let running = rig.start()
        _ = await app.inbox.next()
        try await rig.assistant.send(rpc(9, "tools/call", ["name": "reanalyze", "arguments": [:]]))
        _ = await app.inbox.next()
        try await app.end.send(AgentSession.relayClose(reason: "The person closed this connection."))
        let answer = try XCTUnwrapAsync(await rig.toAssistant.next { $0["id"] as? Int == 9 })
        XCTAssertEqual((answer["error"] as? [String: Any])?["message"] as? String, "The person closed this connection.")
        let ended = await finishes(running, within: 3)
        XCTAssertTrue(ended, "the bridge's run ends — the process exits, so its client sees its server end")
    }

    // MARK: the app's side

    func testTheAppKnowsWhoIsConnectedAndCanCloseThem() async throws {
        let agents = AgentConnections()
        let server = MCPServer(tools: [], agents: agents)
        let (appEnd, bridgeEnd) = InMemoryTransport.pair()
        let inbox = Inbox(bridgeEnd)
        Task { await server.serve(on: appEnd) }

        try await bridgeEnd.send(AgentSession.relayIntroduction(secret: AgentSession.newRelaySecret(), identity: .current()))
        try await bridgeEnd.send(rpc(1, "initialize", ["protocolVersion": "2025-06-18", "clientInfo": ["name": "claude-ai", "version": "0.1.0"]]))
        let first = try XCTUnwrapAsync(await inbox.next())
        XCTAssertEqual(first["id"] as? Int, 1, "the introduction is a notification: it gets no reply")
        XCTAssertEqual(((first["result"] as? [String: Any])?["capabilities"] as? [String: Any]).flatMap { ($0["tools"] as? [String: Any])?["listChanged"] as? Bool }, true)
        try await bridgeEnd.send(rpc(2, "tools/call", ["name": "no_such_tool", "arguments": [:]]))
        _ = await inbox.next { $0["id"] as? Int == 2 }

        let c = try XCTUnwrap(agents.connections.first)
        XCTAssertEqual(agents.connections.count, 1)
        XCTAssertEqual(c.client, "claude-ai 0.1.0")
        XCTAssertEqual(c.protocolVersion, "2025-06-18")
        XCTAssertEqual(c.relay?.pid, getpid())
        XCTAssertEqual(c.relayFingerprint?.count, 64)
        XCTAssertEqual(c.calls, 1)
        XCTAssertEqual(c.lastTool, "no_such_tool")

        await agents.close(c.id, reason: "The person closed this connection.")
        let close = try XCTUnwrapAsync(await inbox.next())
        XCTAssertEqual(AgentSession.closeReason(close), "The person closed this connection.")
        XCTAssertTrue(agents.connections.isEmpty)
    }

    func testANotificationTheServerDoesNotKnowGetsNoReply() {
        let server = MCPServer(tools: [], agents: AgentConnections())
        XCTAssertNil(server.handle(note("notifications/cancelled")))
        XCTAssertNotNil(server.handle(rpc(4, "no/such/method")), "a request still gets -32601")
    }

    // MARK: helpers

    private func manifestCache(saving tools: [Any]) throws -> ResilientBridge.ManifestCache {
        let dir = try TempDirHelper.make()
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        let cache = ResilientBridge.ManifestCache(url: URL(fileURLWithPath: dir).appendingPathComponent("mcp-tools.json"))
        cache.save(tools)
        return cache
    }

    private func finishes(_ task: Task<Void, Never>, within seconds: Double) async -> Bool {
        let done = Flag()
        Task { await task.value; done.set() }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline { if done.isSet { return true }; try? await Task.sleep(nanoseconds: 20_000_000) }
        return false
    }
}

// MARK: - Rig

/// An assistant ↔ bridge ↔ (maybe) app, all in memory, with fast reconnects.
private final class BridgeRig: @unchecked Sendable {
    let assistant: InMemoryTransport
    let toAssistant: Inbox
    let manifest: ResilientBridge.ManifestCache
    private let bridgeClientEnd: InMemoryTransport
    private let slot = AppSlot()
    private(set) var bridge: ResilientBridge!

    init(manifest: ResilientBridge.ManifestCache) {
        (assistant, bridgeClientEnd) = InMemoryTransport.pair()
        toAssistant = Inbox(assistant)
        self.manifest = manifest
        let slot = self.slot
        var configuration = ResilientBridge.Configuration(serverVersion: "test", notRunningMessage: MCPStdioBridge.notRunningMessage,
                                                          instructions: AgentSession.instructions, identity: .current())
        configuration.reconnectInterval = .milliseconds(40)
        configuration.firstConnectGrace = .milliseconds(200)
        configuration.handshakeTimeout = .seconds(3)
        bridge = ResilientBridge(client: bridgeClientEnd, connect: { slot.take() }, manifest: manifest, configuration: configuration)
    }

    @discardableResult func start() -> Task<Void, Never> { let b = bridge!; return Task { await b.run() } }

    /// The app starts listening: the bridge's next look finds it.
    func appArrives() -> (end: InMemoryTransport, inbox: Inbox) {
        let (bridgeSide, appSide) = InMemoryTransport.pair()
        slot.put(bridgeSide)
        return (appSide, Inbox(appSide))
    }

    func end() async { await assistant.close() }
}

private final class AppSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var next: InMemoryTransport?
    private var keep: [InMemoryTransport] = []          // InMemoryTransport's peer is weak: keep handed-out ends alive
    func put(_ t: InMemoryTransport) { lock.withLock { next = t; keep.append(t) } }
    func take() -> (any MCPTransport)? { lock.withLock { defer { next = nil }; return next } }
}

/// Everything a transport receives, collected in the background; `next` waits (bounded) for the first that matches.
private final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [[String: Any]] = []
    init(_ transport: InMemoryTransport) {
        Task { [weak self] in
            do { for try await frame in transport.incoming {
                if let o = ResilientBridge.object(frame) { self?.lock.withLock { self?.frames.append(o) } }
            } } catch {}
        }
    }
    func next(timeout: TimeInterval = 3, where match: @escaping ([String: Any]) -> Bool = { _ in true }) async -> [String: Any]? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let hit: [String: Any]? = lock.withLock {
                guard let i = frames.firstIndex(where: match) else { return nil }
                return frames.remove(at: i)
            }
            if let hit { return hit }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock(); private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

private enum TempDirHelper {
    static func make() throws -> String {
        let dir = NSTemporaryDirectory() + "verbinal-agents-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }
}

private func rpc(_ id: Int, _ method: String, _ params: [String: Any] = [:]) -> Data {
    json(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
}
private func note(_ method: String) -> Data { json(["jsonrpc": "2.0", "method": method]) }
private func json(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }

/// `XCTUnwrap` for a value produced by an `await` (XCTUnwrap's autoclosure cannot hold one).
private func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}
