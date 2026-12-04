import Combine
import XCTest
import TestSupport
@testable import VerbinalCode

/// A2 of dev_info/agent-transparency-plan.md: an assistant asks for a session, the person allows it (with
/// instructions) or declines, and until then nothing but `describe_app` works. Driven over in-memory pipes exactly as a
/// bridge drives the app.
@MainActor
final class SessionGateTests: XCTestCase {

    func testNothingButDescribeAppWorksBeforeASession() async throws {
        let rig = try await GateRig.make()
        let refused = try await rig.call(2, "echo")
        XCTAssertEqual(refused.isError, true)
        XCTAssertTrue(refused.text.hasPrefix("sessionRequired"), refused.text)
        XCTAssertTrue(refused.text.contains("start_session"), "it says how to begin")
        let described = try await rig.call(3, "describe_app")
        XCTAssertEqual(described.isError, false)
    }

    func testStartSessionAsksThePersonAndHandsOverTheirInstructions() async throws {
        let rig = try await GateRig.make()
        let answer = rig.startSession(4, ["agent": "Claude", "model": "opus", "purpose": "Tidy the layout."])
        let request = try await rig.asking()
        XCTAssertEqual(request.agent, "Claude")
        XCTAssertEqual(request.model, "opus")
        XCTAssertEqual(request.purpose, "Tidy the layout.")
        XCTAssertEqual(request.client, "claude-ai 0.1.0", "the client as its connection names it")
        rig.approvals.allow(request.id, instructions: "  Only read; ask before any change.  ")

        let allowed = try await answer.value
        XCTAssertEqual(allowed.isError, false)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(allowed.text.utf8)) as? [String: Any])
        XCTAssertEqual(body["instructions"] as? String, "Only read; ask before any change.", "word for word, trimmed")
        XCTAssertEqual(body["session"] as? String, request.id.uuidString)
        XCTAssertEqual(body["alreadyStarted"] as? Bool, false)
        XCTAssertEqual(body["sessionEndsAfterIdle"] as? String, "1 hour")
        let r1 = try await rig.call(5, "echo")
        XCTAssertEqual(r1.isError, false, "the session's tools now work")

        let again = try await rig.startSession(6, ["agent": "Claude"]).value
        XCTAssertTrue(again.text.contains("\"alreadyStarted\":true"), again.text)
        XCTAssertTrue(rig.approvals.asking.isEmpty, "a second start_session does not ask again")
    }

    func testDeclinedMeansNoTools() async throws {
        let rig = try await GateRig.make()
        let answer = rig.startSession(4, ["agent": "Claude"])
        rig.approvals.deny(try await rig.asking().id)
        let declined = try await answer.value
        XCTAssertEqual(declined.isError, true)
        XCTAssertTrue(declined.text.hasPrefix("sessionDeclined"), declined.text)
        let r2 = try await rig.call(5, "echo")
        XCTAssertTrue(r2.text.hasPrefix("sessionRequired"))
    }

    func testTheSameBridgeKeepsItsSessionWhenTheAppRestarts() async throws {
        let file = URL(fileURLWithPath: NSTemporaryDirectory() + "verbinal-sessions-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let secret = AgentSession.newRelaySecret()
        do {
            let rig = try await GateRig.make(file: file, secret: secret)
            let answer = rig.startSession(4, ["agent": "Claude"])
            rig.approvals.allow(try await rig.asking().id, instructions: "Go ahead.")
            _ = try await answer.value
        }
        // The app quits and starts again: a new server and a new read of the kept sessions; the bridge reconnects.
        let relaunched = try await GateRig.make(file: file, secret: secret)
        let r3 = try await relaunched.call(5, "echo")
        XCTAssertEqual(r3.isError, false, "allowed before the restart: not asked again")
        let other = try await GateRig.make(file: file, secret: AgentSession.newRelaySecret())
        let r4 = try await other.call(6, "echo")
        XCTAssertTrue(r4.text.hasPrefix("sessionRequired"), "another bridge is another assistant")
    }

    func testASessionEndsWhenIdleOrWhenThePersonEndsIt() async throws {
        let rig = try await GateRig.make()
        let answer = rig.startSession(4, ["agent": "Claude"])
        rig.approvals.allow(try await rig.asking().id, instructions: "")
        _ = try await answer.value
        rig.clock.now.addTimeInterval(61 * 60)
        let idle = try await rig.call(5, "echo")
        XCTAssertTrue(idle.text.contains("Your session ended after 1 hour without calls."), idle.text)

        let again = rig.startSession(6, ["agent": "Claude"])
        let asked = try await rig.asking()
        rig.approvals.allow(asked.id, instructions: "")
        _ = try await again.value
        rig.approvals.end(asked.id, why: .byPerson)
        let r5 = try await rig.call(7, "echo")
        XCTAssertTrue(r5.text.contains("The person ended your session."))
    }

    func testTurningAgentsOffEndsEverySessionAndAnswersWhoeverIsAsking() async throws {
        let rig = try await GateRig.make()
        let answer = rig.startSession(4, ["agent": "Claude"])
        _ = try await rig.asking()
        rig.approvals.endAll(why: .agentsTurnedOff)
        let r6 = try await answer.value.text.hasPrefix("sessionDeclined")
        XCTAssertTrue(r6, "a waiting request is answered, not left hanging")
        XCTAssertTrue(rig.approvals.asking.isEmpty)
    }

    func testARequestWithdrawnByItsConnectionLeavesTheWindow() async throws {
        let rig = try await GateRig.make()
        _ = rig.startSession(4, ["agent": "Claude"])
        _ = try await rig.asking()
        await rig.bridge.close()
        let deadline = Date().addingTimeInterval(3)
        while !rig.approvals.asking.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(rig.approvals.asking.isEmpty, "nobody is left to answer")
    }

    func testADevelopmentHarnessCanSkipTheWindowButSaysSo() async throws {
        let rig = try await GateRig.make(autoApprove: true)
        let started = try await rig.startSession(4, ["agent": "QA harness"]).value
        XCTAssertTrue(started.text.contains("without asking"), started.text)
        XCTAssertTrue(rig.approvals.asking.isEmpty)
        let r7 = try await rig.call(5, "echo")
        XCTAssertEqual(r7.isError, false)
        XCTAssertFalse(SessionApprovals.developmentAutoApprove, "never on unless VERBINAL_MCP_AUTOAPPROVE=1 in a dev binary")
    }

    func testStartSessionNeedsAnAgentName() async throws {
        let rig = try await GateRig.make()
        let reply = try await rig.raw(8, "tools/call", ["name": "start_session", "arguments": ["purpose": "x"]])
        XCTAssertNotNil(reply["error"], "missing `agent` is a -32602, not a window")
        XCTAssertTrue(rig.approvals.asking.isEmpty)
    }
}

// MARK: - Rig

private final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }

/// The model's authored work, as the agent layer sees it (AuthoredWork) — sprays are enough to watch it change.
@MainActor
private final class FakeWork: AuthoredWork {
    var state = AuthoredState(overlay: .default, legend: .default, notes: .default, sprays: [:]) { didSet { changed.send() } }
    let changed = PassthroughSubject<Void, Never>()
    var authoredChanged: AnyPublisher<Void, Never> { changed.eraseToAnyPublisher() }
    var authoredProject: String? = "/repo"
    var authoredState: AuthoredState { state }
    func restoreAuthored(_ s: AuthoredState) { state = s }
    var madeBy: [String: MadeBy] = [:]
    var historySteps: [String?] = []   // the authors of the steps the server recorded (C1)
    func recordHistoryStep(author: String?) { historySteps.append(author) }
    func forgetHistoryStep(after: AuthoredState) { _ = historySteps.popLast() }
}
private struct NoReply: Error { let id: Int }

/// A server with a session gate, reached through a bridge-shaped in-memory connection.
@MainActor
private final class GateRig {
    let clock = Clock()
    let approvals: SessionApprovals
    let agents = AgentConnections()
    let log: SessionLogStore
    let permissions = ChangePermissions(defaults: EphemeralDefaults.make("perms"))
    let work = FakeWork()
    let proposals = ProposalQueue()
    let activity = AgentActivityHistory(file: nil)
    let audit = AgentAudit()
    let events = AppEvents()
    let eventLog = AgentEventLog()
    let guide = AIGuideService(file: nil)
    let server: MCPServer
    let bridge: InMemoryTransport
    private let app: InMemoryTransport
    private let inbox: Inbox

    init(file: URL? = nil, secret: String = AgentSession.newRelaySecret(), autoApprove: Bool = false) throws {
        let clock = self.clock
        approvals = SessionApprovals(file: file, defaults: EphemeralDefaults.make("sessions"),
                                     autoApprove: autoApprove, now: { clock.now })
        let work = self.work
        let guide = self.guide
        let tools = [
            VerbinalTool(name: "start_session", description: "start", inputSchema: [
                "type": "object", "required": ["agent"],
                "properties": ["agent": ["type": "string"], "model": ["type": "string"], "purpose": ["type": "string"]]],
                invoke: { _ in "via a connection" }),
            VerbinalTool(name: "describe_app", description: "d", inputSchema: ["type": "object", "properties": [:]], invoke: { _ in "the app" }),
            VerbinalTool(name: "echo", description: "e", inputSchema: ["type": "object", "properties": [:]], invoke: { _ in "echo" }),
            VerbinalTool(name: "boom", description: "b", inputSchema: ["type": "object", "properties": [:]], invoke: { _ in ToolOutcome.fail("it broke") }),
            // Stand-ins for kinds of change: layout (allowed by default), overwriting code (asks), removing (asks).
            VerbinalTool(name: "rename_group", description: "r", inputSchema: ["type": "object", "required": ["group"],
                         "properties": ["group": ["type": "string"]]], invoke: { a in "renamed \(a["group"] ?? "")" }),
            VerbinalTool(name: "apply_edit", description: "a", inputSchema: ["type": "object", "required": ["path"],
                         "properties": ["path": ["type": "string"], "content": ["type": "string"]]], invoke: { a in "wrote \(a["path"] ?? "")" }),
            VerbinalTool(name: "set_spray", description: "s", inputSchema: ["type": "object", "required": ["path"],
                         "properties": ["path": ["type": "string"], "text": ["type": "string"]]],
                         invoke: { a in work.state.sprays[a["path"] as? String ?? ""] = SprayTag(text: a["text"] as? String ?? "tag", colorIndex: 1); return "sprayed" }),
            VerbinalTool(name: "clear_spray", description: "c", inputSchema: ["type": "object", "required": ["path"],
                         "properties": ["path": ["type": "string"]]],
                         invoke: { a in work.state.sprays[a["path"] as? String ?? ""] = nil; return "cleared" }),
            VerbinalTool(name: "undo_last_change", description: "u", inputSchema: ["type": "object", "properties": [:]], invoke: { _ in "via a connection" }),
            VerbinalTool(name: "list_ui_targets", description: "l", inputSchema: ["type": "object", "properties": ["kind": ["type": "string"]]],
                         invoke: { _ in ToolOutcome.fail("reads the screen: call it over an MCP connection") },
                         live: { a in
                             try? await Task.sleep(nanoseconds: 20_000_000)   // waits on the screen, as the real one does
                             return "screen read: \(a["kind"] as? String ?? "interactive")"
                         }),
            VerbinalTool(name: "set_tool_description", description: "Describe a tool.", inputSchema: ["type": "object", "required": ["tool", "description"],
                         "properties": ["tool": ["type": "string"], "description": ["type": "string"]]],
                         invoke: { a in
                             do { try guide.setOverride(tool: a["tool"] as? String ?? "", description: a["description"] as? String ?? ""); return "described" }
                             catch { return ToolOutcome.fail(error.localizedDescription) }
                         }),
            VerbinalTool(name: "list_events", description: "e", inputSchema: ["type": "object", "properties": ["since_token": ["type": "string"]]], invoke: { _ in "via a connection" }),
            VerbinalTool(name: "explain_log_entry", description: "x", inputSchema: ["type": "object", "required": ["token"], "properties": ["token": ["type": "integer"]]], invoke: { _ in "via a connection" }),
            VerbinalTool(name: "export_session_log", description: "x", inputSchema: ["type": "object", "properties": ["format": ["type": "string"]]], invoke: { _ in "via a connection" }),
            VerbinalTool(name: "delete_session_logs", description: "x", inputSchema: ["type": "object", "properties": ["sessions": ["type": "array"], "allClosed": ["type": "boolean"]]], invoke: { _ in "via a connection" }),
            VerbinalTool(name: "get_session_log", description: "x", inputSchema: ["type": "object", "properties": ["only": ["type": "string"], "who": ["type": "string"], "about": ["type": "string"], "text": ["type": "string"], "from": ["type": "string"], "to": ["type": "string"], "since": ["type": "integer"]]], invoke: { _ in "via a connection" }),
            VerbinalTool(name: "delete_group", description: "d", inputSchema: ["type": "object", "required": ["id"],
                         "properties": ["id": ["type": "string"]]], invoke: { a in "deleted \(a["id"] ?? "")" }),   // as the real tool: `id`
            VerbinalTool(name: "capture_scene", description: "c", inputSchema: ["type": "object", "properties": ["path": ["type": "string"]]],
                         invoke: { a in (a["path"] as? String).map { "pictured, saved \($0)" } ?? "pictured" }),
        ]
        let logDir = URL(fileURLWithPath: NSTemporaryDirectory() + "verbinal-session-logs-\(UUID().uuidString)")
        log = SessionLogStore(directory: logDir, now: { clock.now })
        server = MCPServer(tools: tools, agents: agents, approvals: approvals, log: log, permissions: permissions, proposals: proposals,
                           activity: activity, audit: audit, events: events, eventLog: eventLog, guide: guide)
        server.fileExists = { _ in true }          // apply_edit over an existing file: "Overwrite or delete code" (asks)
        server.work = work
        (app, bridge) = InMemoryTransport.pair()
        inbox = Inbox(bridge)
        let server = server, app = app
        Task { await server.serve(on: app) }
    }

    /// A rig whose bridge has introduced itself and shaken hands — in that order, as a real bridge does.
    static func make(file: URL? = nil, secret: String = AgentSession.newRelaySecret(), autoApprove: Bool = false) async throws -> GateRig {
        let rig = try GateRig(file: file, secret: secret, autoApprove: autoApprove)
        try await rig.bridge.send(AgentSession.relayIntroduction(secret: secret, identity: .current()))
        _ = try await rig.raw(1, "initialize", ["protocolVersion": "2025-06-18",
                                                "clientInfo": ["name": "claude-ai", "version": "0.1.0"]])
        return rig
    }

    func raw(_ id: Int, _ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        try await bridge.send(rpc(id, method, params))
        guard let reply = await inbox.next(where: { $0["id"] as? Int == id }) else { throw NoReply(id: id) }
        return reply
    }

    func call(_ id: Int, _ tool: String, _ args: [String: Any] = [:]) async throws -> (isError: Bool?, text: String) {
        let reply = try await raw(id, "tools/call", ["name": tool, "arguments": args])
        let result = try XCTUnwrap(reply["result"] as? [String: Any], "\(reply)")
        let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
        return (result["isError"] as? Bool, text)
    }

    func startSession(_ id: Int, _ args: [String: Any]) -> Task<(isError: Bool?, text: String), Error> {
        Task { try await self.call(id, "start_session", args) }
    }

    /// Whether a notification with this method reached the bridge (within a few seconds).
    func notification(_ method: String) async -> Bool {
        await inbox.next(where: { $0["method"] as? String == method && $0["id"] == nil }) != nil
    }

    /// The request the window would show, once it arrives.
    func asking() async throws -> SessionApprovals.Request {
        let deadline = Date().addingTimeInterval(3)
        while approvals.asking.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        return try XCTUnwrap(approvals.asking.first, "no one asked")
    }
}

/// A3: every session's log — kept by the app, read by the person (Settings ▸ AI Agent ▸ Session Logs) and by the
/// assistant itself (`get_session_log`).
@MainActor
final class SessionLogTests: XCTestCase {

    private func allowedRig() async throws -> (GateRig, UUID) {
        let rig = try await GateRig.make()
        let answer = rig.startSession(4, ["agent": "Claude", "model": "opus", "purpose": "Tidy the layout."])
        let asked = try await rig.asking()
        rig.approvals.allow(asked.id, instructions: "Only read.")
        _ = try await answer.value
        return (rig, asked.id)
    }

    func testASessionIsLoggedFromItsStartWithEveryCallAndHowItEnded() async throws {
        let (rig, session) = try await allowedRig()
        _ = try await rig.call(5, "echo")
        _ = try? await rig.raw(6, "tools/call", ["name": "no_such_tool", "arguments": [:]])
        rig.approvals.end(session, why: .byPerson)

        let (header, entries) = try XCTUnwrap(rig.log.read(session))
        XCTAssertEqual(header.agent, "Claude")
        XCTAssertEqual(header.instructions, "Only read.")
        XCTAssertEqual(header.client, "claude-ai 0.1.0")
        XCTAssertEqual(entries.map(\.kind), [.started, .call, .call, .ended])
        XCTAssertTrue(entries[0].line.contains("Only read."), "the instructions it was given are in the log")
        XCTAssertEqual(entries[1].tool, "echo")
        XCTAssertEqual(entries[1].outcome, "done")
        XCTAssertEqual(entries[2].outcome, "failed")
        XCTAssertTrue(entries[2].line.contains("Unknown tool"), entries[2].line)
        XCTAssertEqual(entries[3].line, "The person ended the session.")
        XCTAssertEqual(entries.map(\.token), [1, 2, 3, 4])
    }

    func testTheAssistantReadsItsOwnLogFilteredAndOnlyWhatIsNew() async throws {
        let (rig, _) = try await allowedRig()
        _ = try await rig.call(5, "echo")
        _ = try? await rig.raw(6, "tools/call", ["name": "no_such_tool", "arguments": [:]])

        let failures = try await rig.call(7, "get_session_log", ["only": "failures"])
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(failures.text.utf8)) as? [String: Any])
        let shown = try XCTUnwrap(body["entries"] as? [[String: Any]])
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(shown.first?["tool"] as? String, "no_such_tool")
        XCTAssertEqual(body["instructions"] as? String, "Only read.")
        let now = try XCTUnwrap(body["now"] as? Int)

        _ = try await rig.call(8, "echo")
        let fresh = try await rig.call(9, "get_session_log", ["since": now])
        let newer = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(fresh.text.utf8)) as? [String: Any])?["entries"] as? [[String: Any]])
        XCTAssertEqual(newer.compactMap { $0["tool"] as? String }, ["get_session_log", "echo"], "only what came after `now`")

        let listed = try await rig.call(10, "list_session_logs")
        let logs = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(listed.text.utf8)) as? [String: Any])?["logs"] as? [[String: Any]])
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(logs.first?["yours"] as? Bool, true)
        XCTAssertEqual(logs.first?["open"] as? Bool, true)
    }

    func testADeclinedSessionIsLoggedToo() async throws {
        let rig = try await GateRig.make()
        let answer = rig.startSession(4, ["agent": "Stranger"])
        let asked = try await rig.asking()
        rig.approvals.deny(asked.id)
        _ = try await answer.value
        let entries = try XCTUnwrap(rig.log.read(asked.id)?.entries)
        XCTAssertEqual(entries.map(\.kind), [.declined])
        XCTAssertTrue(entries[0].line.contains("Stranger"))
    }

    func testALongLogDropsItsOldestCallsFirstAndSaysSo() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory() + "verbinal-trim-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = SessionLogStore(directory: dir, maxLogBytes: 20_000)
        let session = UUID()
        store.open(SessionLogHeader(session: session, agent: "Claude", model: nil, purpose: nil, client: "c", mcpVersion: nil,
                                    instructions: "", allowedAt: Date(), app: "t", macOS: "t", opened: Date()))
        store.append(session, SessionLogEntry(token: 0, at: Date(), kind: .started, line: "started"))
        store.append(session, SessionLogEntry(token: 0, at: Date(), kind: .change, line: "a change that must survive", why: "because"))
        for i in 0..<400 { store.call(session, tool: "camera_orbit_\(i)", failed: nil, seconds: 0.01) }
        let entries = try XCTUnwrap(store.read(session)?.entries)
        let size = try XCTUnwrap(try FileManager.default.attributesOfItem(atPath: store.url(session).path)[.size] as? Int)
        XCTAssertLessThanOrEqual(size, 20_000)
        XCTAssertEqual(entries.first?.kind, .started, "the start stays")
        XCTAssertTrue(entries.contains { $0.kind == .change }, "changes outlive calls")
        XCTAssertTrue(entries.contains { $0.line.contains("older entries were dropped") })
        XCTAssertEqual(entries.map(\.token), entries.map(\.token).sorted(), "tokens keep their order")
    }

    func testRetentionNeverDeletesAnOpenSession() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory() + "verbinal-retain-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let store = SessionLogStore(directory: dir, now: { clock })
        let open = UUID(), closed = UUID()
        for id in [open, closed] {
            store.open(SessionLogHeader(session: id, agent: "a", model: nil, purpose: nil, client: "c", mcpVersion: nil,
                                        instructions: "", allowedAt: clock, app: "t", macOS: "t", opened: clock))
            store.app(id, "something")
        }
        clock.addTimeInterval(11 * 86_400)
        store.applyRetention(isOpen: { $0 == open })
        XCTAssertNotNil(store.read(open), "an open session's log stays, however old")
        XCTAssertNil(store.read(closed), "a closed one past 10 days goes")
        XCTAssertTrue(store.delete([open], isOpen: { $0 == open }).isEmpty, "and the person cannot delete an open one either")
    }
}

extension SessionLogTests {
    /// A4: an allowed call reaches Verbinal's "AI agent is working…" banner (when the person has it on).
    func testAnAllowedCallShowsOnTheBanner() async throws {
        let (rig, _) = try await allowedRig()
        _ = try await rig.call(5, "echo")
        guard AgentLiveActivity.shared.isEnabled else { throw XCTSkip("the activity snackbar is switched off here") }
        XCTAssertEqual(AgentLiveActivity.shared.banner?.latestTool, "echo")
        XCTAssertEqual(AgentLiveActivity.shared.banner?.origin, "claude-ai 0.1.0")
    }
}

/// B: what an assistant may change without asking, and Pending for the rest.
@MainActor
final class ChangeGateTests: XCTestCase {

    private func allowedRig(autoApprove: Bool = false) async throws -> (GateRig, UUID) {
        let rig = try await GateRig.make(autoApprove: autoApprove)
        let answer = rig.startSession(4, ["agent": "Claude"])
        var session: UUID
        if autoApprove {
            let body = try JSONSerialization.jsonObject(with: Data(try await answer.value.text.utf8)) as? [String: Any]
            session = try XCTUnwrap(UUID(uuidString: body?["session"] as? String ?? ""))
        } else {
            let asked = try await rig.asking()
            rig.approvals.allow(asked.id, instructions: "")
            _ = try await answer.value
            session = asked.id
        }
        return (rig, session)
    }

    private func pending(_ rig: GateRig) async throws -> ProposalQueue.Proposal {
        let deadline = Date().addingTimeInterval(3)
        while rig.proposals.pending.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        return try XCTUnwrap(rig.proposals.pending.first, "nothing waits in Pending")
    }

    func testAChangeNeedsAWhyAndAnAllowedKindAppliesAtOnceWithItLogged() async throws {
        let (rig, session) = try await allowedRig()
        let noWhy = try await rig.call(5, "rename_group", ["group": "g1"])
        XCTAssertTrue(noWhy.text.hasPrefix("whyRequired"), noWhy.text)
        let done = try await rig.call(6, "rename_group", ["group": "g1", "why": "Name it after its domain."])
        XCTAssertEqual(done.text, "renamed g1", "layout is allowed by default: it applies at once")
        let change = try XCTUnwrap(rig.log.read(session)?.entries.first { $0.kind == .change })
        XCTAssertEqual(change.why, "Name it after its domain.")
        XCTAssertTrue(change.line.contains("applied at once"), change.line)
        XCTAssertTrue(rig.proposals.pending.isEmpty)
    }

    func testAnAskMeChangeWaitsForThePersonAndAppliesWhenTheyDo() async throws {
        let (rig, session) = try await allowedRig()
        let call = Task { try await rig.call(5, "apply_edit", ["path": "a.swift", "content": String(repeating: "x", count: 500), "why": "Fix the typo."]) }
        let p = try await pending(rig)
        XCTAssertEqual(p.agent, "Claude")
        XCTAssertEqual(p.why, "Fix the typo.")
        XCTAssertTrue(p.summary.contains("path: a.swift") && p.summary.contains("‹500 characters›"), p.summary)
        rig.proposals.apply(p.id)
        let reply = try await call.value
        XCTAssertEqual(reply.text, "wrote a.swift", "the call answers with the tool's own reply once applied")
        let kinds = try XCTUnwrap(rig.log.read(session)?.entries.map(\.kind))
        XCTAssertTrue(kinds.contains(.decision) && kinds.contains(.change), "held, then applied by the person — both logged: \(kinds)")
    }

    func testARejectedChangeTellsTheAssistant() async throws {
        let (rig, _) = try await allowedRig()
        let call = Task { try await rig.call(5, "apply_edit", ["path": "a.swift", "why": "Refactor."]) }
        rig.proposals.reject(try await pending(rig).id)
        let reply = try await call.value
        XCTAssertEqual(reply.isError, true)
        XCTAssertTrue(reply.text.hasPrefix("rejected"), reply.text)
    }

    func testWhatRemovesAsksByDefaultSaysWhyAndAppliesOnceAllowed() async throws {
        let (rig, _) = try await allowedRig()
        let call = Task { try await rig.call(5, "delete_group", ["id": "g1", "why": "Unused."]) }
        let p = try await pending(rig)
        XCTAssertTrue(p.isDestructive)
        XCTAssertEqual(p.kind.heldBecause, "Remove notes, marks, groups, slabs and logs: Ask me", "Pending says why it waits")
        rig.proposals.apply(p.id)
        let deleted = try await call.value
        XCTAssertEqual(deleted.text, "deleted g1")
        rig.permissions.set(.removeNotesMarks, allowed: true)
        let again = try await rig.call(6, "delete_group", ["id": "g2", "why": "Unused too."])
        XCTAssertEqual(again.text, "deleted g2", "Verbinal: every kind is settable — Allowed applies at once")
        rig.permissions.set(.overwriteCode, allowed: true)
        let edit = try await rig.call(7, "apply_edit", ["path": "b.swift", "why": "Allowed now."])
        XCTAssertEqual(edit.text, "wrote b.swift")
    }

    func testANewFileAndAnAssistantsOwnWorkGoAheadByDefault() async throws {
        let (rig, _) = try await allowedRig()
        rig.server.fileExists = { _ in false }
        let created = try await rig.call(5, "apply_edit", ["path": "brand-new.swift", "why": "A new helper."])
        XCTAssertEqual(created.text, "wrote brand-new.swift", "New files in the repository: allowed by default")
        rig.server.madeByAssistant = { $0 == "group:g-mine" }
        let removed = try await rig.call(6, "delete_group", ["id": "g-mine", "why": "I made it by mistake."])
        XCTAssertFalse(removed.isError == true, "removing what an assistant made: allowed by default — \(removed.text)")
        XCTAssertTrue(rig.proposals.pending.isEmpty)
    }

    /// A picture saved into the repository writes a file there: it asks as a new file does, never as a read (the privacy
    /// policy: the app writes to your files only on a change your settings allow or you approve).
    func testACaptureSavedIntoTheRepositoryIsAChangeOfItsFiles() async throws {
        let (rig, _) = try await allowedRig()
        rig.server.fileExists = { _ in false }
        rig.permissions.set(.newFiles, allowed: false)
        let looked = try await rig.call(5, "capture_scene", [:])
        XCTAssertEqual(looked.text, "pictured", "a capture that saves nothing is a read")
        let unsaid = try await rig.call(6, "capture_scene", ["path": "board.png"])
        XCTAssertTrue(unsaid.text.hasPrefix("whyRequired"), unsaid.text)
        let call = Task { try await rig.call(7, "capture_scene", ["path": "board.png", "why": "A picture for the README."]) }
        let p = try await pending(rig)
        XCTAssertEqual(p.kind, .newFiles)
        rig.proposals.reject(p.id)
        let refused = try await call.value
        XCTAssertTrue(refused.text.hasPrefix("rejected"), "nothing written: \(refused.text)")
    }

    func testPastTheWaitItAnswersPendingAndTheAssistantCanFollowOrWithdrawIt() async throws {
        let (rig, session) = try await allowedRig()
        rig.server.proposalWait = .milliseconds(150)
        let reply = try await rig.call(5, "apply_edit", ["path": "a.swift", "why": "Later is fine."])
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(reply.text.utf8)) as? [String: Any])
        XCTAssertEqual(body["pending"] as? Bool, true)
        let id = try XCTUnwrap(body["proposal"] as? String)
        let got = try await rig.call(6, "get_proposal", ["proposal": id])
        XCTAssertTrue(got.text.contains("\"state\":\"pending\""), got.text)
        let gone = try await rig.call(7, "withdraw_proposal", ["proposal": id])
        XCTAssertTrue(gone.text.contains("\"state\":\"withdrawn\""), gone.text)
        XCTAssertTrue(rig.proposals.pending.isEmpty)
        XCTAssertTrue(try XCTUnwrap(rig.log.read(session)?.entries).contains { $0.line.hasPrefix("Withdrawn") })
    }

    func testEndingASessionWithdrawsWhatItWasWaitingOn() async throws {
        let (rig, session) = try await allowedRig()
        let call = Task { try await rig.call(5, "apply_edit", ["path": "a.swift", "why": "x"]) }
        _ = try await pending(rig)
        rig.approvals.end(session, why: .byPerson)
        let withdrawn = try await call.value
        XCTAssertTrue(withdrawn.text.hasPrefix("withdrawn"), withdrawn.text)
        XCTAssertTrue(rig.proposals.pending.isEmpty)
    }

    func testMalformedArgumentsFailBeforeReachingThePerson() async throws {
        let (rig, _) = try await allowedRig()
        let reply = try await rig.raw(5, "tools/call", ["name": "apply_edit", "arguments": ["why": "x"]])
        XCTAssertNotNil(reply["error"], "missing `path` is a -32602 now, not after Apply")
        XCTAssertTrue(rig.proposals.pending.isEmpty)
    }

    func testADevelopmentHarnessAppliesChangesWithoutAskingAndSaysSo() async throws {
        let (rig, session) = try await allowedRig(autoApprove: true)
        let reply = try await rig.call(5, "delete_group", ["id": "g1", "why": "QA."])
        XCTAssertEqual(reply.text, "deleted g1")
        let change = try XCTUnwrap(rig.log.read(session)?.entries.first { $0.kind == .change })
        XCTAssertTrue(change.line.contains("without asking"), change.line)
    }
}

extension SessionLogTests {
    /// describe_app over a connection says which build, your session and connection, and what you may change.
    func testDescribeAppTellsTheAssistantAboutItself() async throws {
        let (rig, session) = try await allowedRig()
        let text = try await rig.call(9, "describe_app").text
        XCTAssertTrue(text.contains("Your session: \(session.uuidString)"), text)
        XCTAssertTrue(text.contains("The person's instructions: Only read."), text)
        XCTAssertTrue(text.contains("Your connection: claude-ai 0.1.0"), text)
        XCTAssertTrue(text.contains("Edit code: waits for the person") && text.contains("New files in the repository: applies at once"), text)
    }
}

extension SessionLogTests {
    /// J1: a tool that fails is an error to the assistant AND a failed call in the session log.
    func testAFailingToolIsAnErrorAndAFailedCallInTheLog() async throws {
        let (rig, session) = try await allowedRig()
        let r = try await rig.call(9, "boom")
        XCTAssertEqual(r.isError, true)
        XCTAssertEqual(r.text, "it broke")
        let entry = try XCTUnwrap(rig.log.read(session)?.entries.last { $0.tool == "boom" })
        XCTAssertEqual(entry.outcome, "failed")
        XCTAssertTrue(entry.line.contains("it broke"), entry.line)
    }
}

/// L-b: who made it, removing an assistant's own work, undo, Pending across a relaunch, and the person never gated.
@MainActor
final class ProvenanceUndoTests: XCTestCase {
    private func allowedRig() async throws -> (GateRig, UUID) {
        let rig = try await GateRig.make()
        let answer = rig.startSession(4, ["agent": "Claude"])
        let asked = try await rig.asking()
        rig.approvals.allow(asked.id, instructions: "")
        _ = try await answer.value
        return (rig, asked.id)
    }

    func testWhatAnAssistantMakesIsStampedWithWhoMadeItAndWhy() async throws {
        let (rig, session) = try await allowedRig()
        _ = try await rig.call(5, "set_spray", ["path": "a.swift", "text": "TODO", "why": "Mark the hotspot."])
        let made = try XCTUnwrap(rig.work.madeBy["spray:a.swift"])
        XCTAssertEqual(made.session, session)
        XCTAssertEqual(made.agent, "Claude")
        XCTAssertEqual(made.tool, "set_spray")
        XCTAssertEqual(made.why, "Mark the hotspot.")
    }

    func testRemovingItsOwnWorkGoesAheadButRemovingThePersonsAsks() async throws {
        let (rig, _) = try await allowedRig()
        _ = try await rig.call(5, "set_spray", ["path": "a.swift", "why": "x"])
        let own = try await rig.call(6, "clear_spray", ["path": "a.swift", "why": "Mine, no longer needed."])
        XCTAssertEqual(own.text, "cleared", "Remove what an assistant made: allowed by default")
        XCTAssertNil(rig.work.madeBy["spray:a.swift"], "the record goes with the thing")
        rig.work.state.sprays["b.swift"] = SprayTag(text: "MINE", colorIndex: 2)   // the person's own spray
        let call = Task { try await rig.call(7, "clear_spray", ["path": "b.swift", "why": "Tidy."]) }
        let deadline = Date().addingTimeInterval(3)
        while rig.proposals.pending.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(rig.proposals.pending.first?.kind, .removeNotesMarks, "the person's: asks")
        rig.proposals.reject(try XCTUnwrap(rig.proposals.pending.first).id)
        _ = try await call.value
        XCTAssertNotNil(rig.work.state.sprays["b.swift"])
    }

    func testUndoTakesBackTheLastChangeExactly() async throws {
        let (rig, _) = try await allowedRig()
        let before = rig.work.state
        _ = try await rig.call(5, "set_spray", ["path": "a.swift", "why": "x"])
        let undone = try await rig.call(6, "undo_last_change", ["why": "Wrong file."])
        XCTAssertEqual(undone.isError, false, undone.text)
        XCTAssertEqual(rig.work.state, before)
        XCTAssertTrue(rig.work.madeBy.isEmpty)
        let again = try await rig.call(7, "undo_last_change", ["why": "And again."])
        XCTAssertTrue(again.text.hasPrefix("nothingToUndo"), again.text)
    }

    func testUndoNeverDiscardsThePersonsLaterWork() async throws {
        let (rig, _) = try await allowedRig()
        _ = try await rig.call(5, "set_spray", ["path": "a.swift", "why": "x"])
        rig.work.state.sprays["c.swift"] = SprayTag(text: "LATER", colorIndex: 3)   // the person, afterwards
        let refused = try await rig.call(6, "undo_last_change", ["why": "Oops."])
        XCTAssertTrue(refused.text.hasPrefix("changedSince"), refused.text)
        XCTAssertNotNil(rig.work.state.sprays["c.swift"], "the person's later work stays")
        XCTAssertNotNil(rig.work.state.sprays["a.swift"])
    }

    func testUndoSaysHowToUndoACodeEdit() async throws {
        let (rig, _) = try await allowedRig()
        rig.server.fileExists = { _ in false }
        _ = try await rig.call(5, "apply_edit", ["path": "new.swift", "why": "A helper."])
        let refused = try await rig.call(6, "undo_last_change", ["why": "Oops."])
        XCTAssertTrue(refused.text.hasPrefix("notUndoable") && refused.text.contains("git"), refused.text)
    }

    func testPendingSurvivesARelaunchAndAppliesThen() async throws {
        let file = URL(fileURLWithPath: NSTemporaryDirectory() + "verbinal-proposals-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let frame = Data(#"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"delete_group","arguments":{"id":"g1"}}}"#.utf8)
        let p = ProposalQueue.Proposal(id: UUID(), session: UUID(), agent: "Claude", client: "c", tool: "delete_group",
                                       kind: .removeNotesMarks, summary: "delete_group — id: g1", why: "Unused.", at: Date(), frame: frame)
        let first = ProposalQueue(file: file)
        _ = await first.propose(p, wait: .milliseconds(20)) { nil }
        let relaunched = ProposalQueue(file: file)
        XCTAssertEqual(relaunched.pending.map(\.id), [p.id], "still waiting after the relaunch")
        var replayed: Data?
        relaunched.performer = { replayed = $0.frame; return nil }
        relaunched.apply(p.id)
        XCTAssertEqual(replayed, frame, "Apply replays the kept call")
        XCTAssertEqual(ProposalQueue(file: file).recent.first?.state, .applied, "and the decision is kept too")
    }

    /// L5: only calls over MCP go through permissions — the same action in the app applies at once.
    func testThePersonsOwnActionsAreNeverGated() async throws {
        let rig = try await GateRig.make()
        let frame = Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"delete_group","arguments":{"id":"g1"}}}"#.utf8)
        let reply = try XCTUnwrap(rig.server.handle(frame))
        XCTAssertTrue(String(decoding: reply, as: UTF8.self).contains("deleted g1"))
        XCTAssertTrue(rig.proposals.pending.isEmpty)
    }
}

/// K-a: Verbinal's log model — who, links, codes, retry; decisions; explain / export / delete; filters.
@MainActor
final class LogModelTests: XCTestCase {
    private func allowedRig() async throws -> (GateRig, UUID) {
        let rig = try await GateRig.make()
        let answer = rig.startSession(4, ["agent": "Claude"])
        let asked = try await rig.asking()
        rig.approvals.allow(asked.id, instructions: "")
        _ = try await answer.value
        return (rig, asked.id)
    }
    private func held(_ rig: GateRig) async throws -> ProposalQueue.Proposal {
        let deadline = Date().addingTimeInterval(3)
        while rig.proposals.pending.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        return try XCTUnwrap(rig.proposals.pending.first)
    }
    private func body(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    func testAHeldChangeCarriesItsRuleAndLinksAndExplainFollowsThem() async throws {
        let (rig, session) = try await allowedRig()
        let call = Task { try await rig.call(5, "apply_edit", ["path": "a.swift", "why": "Fix it."]) }
        let p = try await held(rig)
        rig.proposals.apply(p.id)
        _ = try await call.value
        let entries = try XCTUnwrap(rig.log.read(session)?.entries)
        let hold = try XCTUnwrap(entries.first { $0.tag == "held:overwriteCode" })
        XCTAssertEqual(hold.kind, .decision)
        XCTAssertEqual(hold.proposal, p.id)
        XCTAssertEqual(hold.retry, "later")
        let applied = try XCTUnwrap(entries.first { $0.tag == "approved" })
        XCTAssertEqual(applied.proposal, p.id)
        let callEntry = try XCTUnwrap(entries.first { $0.kind == .call && $0.tool == "apply_edit" })
        XCTAssertEqual(callEntry.call, hold.call, "every entry the call caused carries its id")

        let explained = try body(try await rig.call(6, "explain_log_entry", ["token": hold.token]).text)
        XCTAssertTrue((explained["meaning"] as? String ?? "").contains("Ask me"))
        let effects = (explained["effects"] as? [[String: Any]] ?? []).compactMap { $0["tag"] as? String }
        XCTAssertTrue(effects.contains("approved"), "the held change leads to the person's apply: \(effects)")

        let decisions = try body(try await rig.call(7, "get_session_log", ["only": "decisions"]).text)["entries"] as? [[String: Any]] ?? []
        XCTAssertTrue(decisions.contains { $0["tag"] as? String == "held:overwriteCode" })
        XCTAssertFalse(decisions.contains { $0["kind"] as? String == "call" })
    }

    func testStopsAndRefusalsAreDecisionsWithARetryHint() async throws {
        let (rig, session) = try await allowedRig()
        _ = try await rig.call(5, "rename_group", ["group": "g1"])                     // no why
        _ = try? await rig.raw(6, "tools/call", ["name": "apply_edit", "arguments": ["why": "x"]])   // missing path
        rig.approvals.end(session, why: .byPerson)
        _ = try await rig.call(7, "echo")                                                // after the session ended
        let tags = try XCTUnwrap(rig.log.read(session)?.entries).compactMap { e in e.tag.map { ($0, e.retry ?? "") } }
        XCTAssertTrue(tags.contains { $0 == ("stopped:whyRequired", "now") }, "\(tags)")
        XCTAssertTrue(tags.contains { $0 == ("stopped:invalidParams", "no") }, "\(tags)")
        XCTAssertTrue(tags.contains { $0 == ("refused:sessionRequired", "afterStartSession") }, "\(tags)")
    }

    func testFiltersByWhoAboutAndText() async throws {
        let (rig, _) = try await allowedRig()
        let call = Task { try await rig.call(5, "apply_edit", ["path": "a.swift", "why": "Rename the ledger."]) }
        rig.proposals.reject(try await held(rig).id)
        _ = try await call.value
        _ = try await rig.call(6, "echo")
        func entries(_ args: [String: Any]) async throws -> [[String: Any]] {
            try body(try await rig.call(99, "get_session_log", args).text)["entries"] as? [[String: Any]] ?? []
        }
        let byPerson = try await entries(["who": "person"])
        XCTAssertTrue(byPerson.contains { $0["tag"] as? String == "rejected" }, "\(byPerson)")
        let aboutEcho = try await entries(["about": "echo"])
        XCTAssertTrue(!aboutEcho.isEmpty && aboutEcho.allSatisfy { $0["tool"] as? String == "echo" })
        let ledger = try await entries(["text": "ledger"])
        XCTAssertFalse(ledger.isEmpty, "the why is searched too")
    }

    func testExportWritesAFileAndDeletingLogsGoesThroughPermissionsAndNeverAnOpenOne() async throws {
        let (rig, session) = try await allowedRig()
        let exported = try body(try await rig.call(5, "export_session_log", ["format": "jsonl"]).text)
        let path = try XCTUnwrap(exported["path"] as? String)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }

        let closed = UUID()
        rig.log.open(SessionLogHeader(session: closed, agent: "Old", model: nil, purpose: nil, client: "c", mcpVersion: nil,
                                      instructions: "", allowedAt: Date(), app: "t", macOS: "t", opened: Date()))
        rig.permissions.set(.removeNotesMarks, allowed: true)
        let deleted = try await rig.call(6, "delete_session_logs", ["sessions": [closed.uuidString, session.uuidString], "why": "Old logs."])
        XCTAssertTrue(deleted.text.contains("deleted 1") && deleted.text.contains("kept 1"), deleted.text)
        XCTAssertNil(rig.log.read(closed))
        XCTAssertNotNil(rig.log.read(session), "an open session's log is never deleted")
    }
}

/// K-b: the person's changes, the app's own, other assistants', the app's events; Activity History; the audit stream.
@MainActor
final class ChangeLogTests: XCTestCase {
    private func allowedRig() async throws -> (GateRig, UUID) {
        let rig = try await GateRig.make()
        let answer = rig.startSession(4, ["agent": "Claude"])
        let asked = try await rig.asking()
        rig.approvals.allow(asked.id, instructions: "")
        _ = try await answer.value
        return (rig, asked.id)
    }
    private func entries(_ rig: GateRig, _ session: UUID) throws -> [SessionLogEntry] { try XCTUnwrap(rig.log.read(session)?.entries) }

    func testThePersonsChangeIsToldAsTheirsAndTheAssistantsIsNot() async throws {
        let (rig, session) = try await allowedRig()
        _ = try await rig.call(5, "set_spray", ["path": "a.swift", "why": "x"])
        rig.server.noticePersonChanges()
        XCTAssertFalse(try entries(rig, session).contains { $0.tag == "person" }, "the assistant's change is not the person's")

        rig.work.state.sprays["b.swift"] = SprayTag(text: "MINE", colorIndex: 2)
        rig.server.noticePersonChanges()
        let told = try XCTUnwrap(try entries(rig, session).last)
        XCTAssertEqual(told.kind, .change)
        XCTAssertEqual(told.who, .person)
        XCTAssertEqual(told.tag, "person")
        XCTAssertTrue(told.line.contains("marks") && told.line.contains("spray:b.swift"), told.line)
    }

    func testThePersonsChangeJustBeforeACallStaysTheirs() async throws {
        let (rig, session) = try await allowedRig()
        rig.work.state.sprays["b.swift"] = SprayTag(text: "MINE", colorIndex: 2)   // not yet noticed (the debounce)
        _ = try await rig.call(5, "set_spray", ["path": "a.swift", "why": "x"])
        XCTAssertNil(rig.work.madeBy["spray:b.swift"], "the person's spray is never stamped as the assistant's")
        XCTAssertNotNil(rig.work.madeBy["spray:a.swift"])
        XCTAssertTrue(try entries(rig, session).contains { $0.tag == "person" && $0.line.contains("spray:b.swift") })
    }

    func testThePersonRemovingWhatAnAssistantMadeTakesItsStampAway() async throws {
        let (rig, _) = try await allowedRig()
        _ = try await rig.call(5, "set_spray", ["path": "a.swift", "why": "x"])
        rig.work.state.sprays["a.swift"] = nil
        rig.server.noticePersonChanges()
        XCTAssertNil(rig.work.madeBy["spray:a.swift"], "a spray the person makes there later is theirs")
    }

    func testTheAppsOwnChangesAreNeverThePersonsAndItsEventsReachTheLog() async throws {
        let (rig, session) = try await allowedRig()
        rig.events.appChanges("The layout file changed on disk — adopted", tag: "overlayFileChanged") {
            rig.work.state.sprays["pulled.swift"] = SprayTag(text: "TEAM", colorIndex: 3)
        }
        rig.server.noticePersonChanges()
        rig.events.post("Opened repo: 3 files", tag: "repoOpened")
        let all = try entries(rig, session)
        XCTAssertFalse(all.contains { $0.tag == "person" }, "a pulled file is not the person's change")
        XCTAssertTrue(all.contains { $0.kind == .app && $0.tag == "overlayFileChanged" })
        XCTAssertTrue(all.contains { $0.kind == .app && $0.tag == "repoOpened" && $0.line == "Opened repo: 3 files" })
    }

    func testASwitchOfProjectIsNotAChange() async throws {
        let (rig, session) = try await allowedRig()
        rig.work.authoredProject = "/other"
        rig.work.state.notes = .default
        rig.work.state.sprays = ["x.swift": SprayTag(text: "OTHER", colorIndex: 1)]
        rig.server.noticePersonChanges()
        XCTAssertFalse(try entries(rig, session).contains { $0.tag == "person" })
    }

    func testAnotherAssistantsChangeIsToldToEachOpenSession() async throws {
        let (rig, first) = try await allowedRig()
        let (app2, bridge2) = InMemoryTransport.pair()
        let inbox2 = Inbox(bridge2)
        let server = rig.server
        Task { await server.serve(on: app2) }
        try await bridge2.send(AgentSession.relayIntroduction(secret: AgentSession.newRelaySecret(), identity: .current()))
        try await bridge2.send(rpc(1, "initialize", ["protocolVersion": "2025-06-18", "clientInfo": ["name": "codex", "version": "1"]]))
        _ = await inbox2.next(where: { $0["id"] as? Int == 1 })
        try await bridge2.send(rpc(2, "tools/call", ["name": "start_session", "arguments": ["agent": "Codex"]]))
        let asked = try await rig.asking()
        rig.approvals.allow(asked.id, instructions: "")
        _ = await inbox2.next(where: { $0["id"] as? Int == 2 })
        try await bridge2.send(rpc(3, "tools/call", ["name": "set_spray", "arguments": ["path": "c.swift", "why": "Codex marks it."]]))
        _ = await inbox2.next(where: { $0["id"] as? Int == 3 })
        let heard = try XCTUnwrap(try entries(rig, first).first { $0.who == .anotherAssistant })
        XCTAssertTrue(heard.line.hasPrefix("Codex: set_spray"), heard.line)
        XCTAssertEqual(heard.why, "Codex marks it.")
        XCTAssertFalse(try entries(rig, asked.id).contains { $0.who == .anotherAssistant }, "not told to itself")
    }

    func testActivityHistoryKeepsAppliedRejectedAndUndoneAcrossARelaunch() async throws {
        let (rig, _) = try await allowedRig()
        _ = try await rig.call(5, "set_spray", ["path": "a.swift", "why": "x"])
        _ = try await rig.call(6, "undo_last_change", ["why": "Oops."])
        let call = Task { try await rig.call(7, "apply_edit", ["path": "a.swift", "why": "Fix."]) }
        let deadline = Date().addingTimeInterval(3)
        while rig.proposals.pending.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        rig.proposals.reject(try XCTUnwrap(rig.proposals.pending.first).id)
        _ = try await call.value
        XCTAssertEqual(rig.activity.entries.map(\.outcome), [.rejected, .undone, .applied], "newest first")
        XCTAssertEqual(rig.activity.entries.first?.kind, .overwriteCode)

        let file = URL(fileURLWithPath: NSTemporaryDirectory() + "verbinal-activity-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let kept = AgentActivityHistory(file: file)
        for e in rig.activity.entries.reversed() { kept.append(e) }
        let relaunched = AgentActivityHistory(file: file).entries   // whole seconds on disk (ISO 8601)
        XCTAssertEqual(relaunched.map(\.id), rig.activity.entries.map(\.id), "kept across a relaunch")
        XCTAssertEqual(relaunched.map(\.outcome), rig.activity.entries.map(\.outcome))
        XCTAssertEqual(relaunched.map(\.summary), rig.activity.entries.map(\.summary))
        kept.clear()
        XCTAssertTrue(AgentActivityHistory(file: file).entries.isEmpty)
    }

    func testTheAuditStreamRecordsEveryCallButNeverItsArguments() async throws {
        let rig = try await GateRig.make()
        _ = try await rig.call(3, "echo")                                     // before a session: refused
        XCTAssertEqual(rig.audit.recent.first?.outcome, "refused")
        let answer = rig.startSession(4, ["agent": "Claude"])
        rig.approvals.allow(try await rig.asking().id, instructions: "")
        _ = try await answer.value
        _ = try await rig.call(5, "set_spray", ["path": "a.swift", "text": "SECRET-WORD", "why": "x"])
        let e = try XCTUnwrap(rig.audit.recent.first)
        XCTAssertEqual(e.tool, "set_spray")
        XCTAssertEqual(e.outcome, "done")
        XCTAssertEqual(e.toolClass, "change.notesMarks")
        XCTAssertEqual(e.hash.count, 64)
        XCTAssertFalse(e.line().contains("SECRET") || e.line().contains("a.swift"), e.line())
        XCTAssertTrue(e.line().contains("tool=set_spray") && e.line().contains("hash=\(e.hash.prefix(8))"))
        XCTAssertEqual(AuditEntry.hash(["a": 1, "b": 2]), AuditEntry.hash(["b": 2, "a": 1]), "canonical: key order does not matter")
    }

    func testTheBridgeTraceSaysMethodIdAndSizeNeverTheContent() {
        let line = ResilientBridge.traceLine("→", ["jsonrpc": "2.0", "id": 5, "method": "tools/call",
                                                   "params": ["name": "set_spray", "arguments": ["text": "SECRET"]]], bytes: 120, app: true)
        XCTAssertEqual(line, "→ tools/call id=5 120 bytes")
        XCTAssertEqual(ResilientBridge.traceLine("←", ["id": 5, "result": [:]], bytes: 40, app: true), "← result id=5 40 bytes")
    }
}

/// D: the pointer's tools wait on the screen (`live`), answered by `dispatch`; what needs no screen is checked here, the
/// rest by the ported UIHintPresenterTests on an unlocked screen.
@MainActor
final class UIPointerToolTests: XCTestCase {
    func testALiveToolIsAwaitedOverAConnectionAndSaysSoInProcess() async throws {
        let rig = try await GateRig.make()
        let answer = rig.startSession(4, ["agent": "Claude"])
        rig.approvals.allow(try await rig.asking().id, instructions: "")
        _ = try await answer.value
        let read = try await rig.call(5, "list_ui_targets", ["kind": "all"])
        XCTAssertEqual(read.isError, false)
        XCTAssertEqual(read.text, "screen read: all")
        let inProcess = try XCTUnwrap(rig.server.handle(rpc(6, "tools/call", ["name": "list_ui_targets", "arguments": [:]])))
        XCTAssertTrue(String(decoding: inProcess, as: UTF8.self).contains("call it over an MCP connection"))
        let dispatched = await rig.server.dispatch(rpc(7, "tools/call", ["name": "list_ui_targets", "arguments": [:]]))
        let viaDispatch = try XCTUnwrap(dispatched)
        XCTAssertTrue(String(decoding: viaDispatch, as: UTF8.self).contains("screen read: interactive"))
    }

    func testScreensAreNamedByWhereTheyAre() {
        AppModel.shared.rightTab = .legend
        XCTAssertEqual(UIPointerService.screenName(.main, parent: nil, title: "Verbinal Code"), "main.legend")
        XCTAssertEqual(UIPointerService.screenName(.sheet, parent: "main.legend", title: ""), "main.legend.sheet")
        XCTAssertEqual(UIPointerService.screenName(.other, parent: nil, title: "Session Logs"), "window.session-logs")
        XCTAssertEqual(UIPointerService.screenName(.other, parent: nil, title: ""), "window")
    }

    func testSettingsOpenAtASectionOrSayWhichExist() {
        let ui = UIPointerService.shared
        let bad = ui.openSettings(["section": "nope"])
        XCTAssertTrue(ToolOutcome.isFailure(bad) && bad.contains("mcpClients"), bad)
        let opened = ui.openSettings(["section": "agent"])
        XCTAssertFalse(ToolOutcome.isFailure(opened))
        XCTAssertEqual(SettingsWindowController.shared.currentSection, .agent)
        XCTAssertEqual(UIPointerService.screenName(.settings, parent: nil, title: "AI Agent"), "settings.agent")
        _ = ui.closeSettings()
        XCTAssertNil(SettingsWindowController.shared.currentSection, "closed: no Settings screen")
    }

    func testClearingWithNoHintsUpIsAnHonestZero() {
        XCTAssertEqual(UIPointerService.shared.clearHints([:]), #"{"cleared":0,"left":0}"#)
    }

    func testThePanelsAndWindowsOpenUIKnows() {
        XCTAssertEqual(UIPanel.named("Inspector"), .inspector)
        XCTAssertEqual(UIPanel.named("Show Inspector"), .inspector)
        XCTAssertEqual(UIPanel.named("panel.inspector"), .inspector)
        _ = UIPointerService.shared
        let names = UIPresentations.shared.openable.map(\.name)
        for window in ["Main Window", "Session Logs", "Pending Changes", "About Verbinal Code"] {
            XCTAssertTrue(names.contains(window), window)
        }
    }
}

/// D-b: what an assistant polls (list_events), the Go menu's areas, the clipboard.
@MainActor
final class EventsAndNavigationTests: XCTestCase {
    func testTheEventLogHandsOutRisingTokensAndSaysWhenOneHasExpired() {
        let log = AgentEventLog(cap: 3)
        for i in 1...5 { log.append("e\(i)") }
        XCTAssertEqual(log.currentToken, 5)
        XCTAssertEqual(log.since(0).events.map(\.kind), ["e3", "e4", "e5"])
        XCTAssertFalse(log.since(0).expired, "from the start: whatever is kept")
        XCTAssertEqual(log.since(3).events.map(\.kind), ["e4", "e5"])
        XCTAssertFalse(log.since(2).expired, "e3 follows 2: nothing missed")
        XCTAssertTrue(log.since(1).expired, "e2 dropped off the back")
        XCTAssertTrue(log.since(5).events.isEmpty)
    }

    func testAnAssistantPollsWhatItWaitsOn() async throws {
        let rig = try await GateRig.make()
        let answer = rig.startSession(4, ["agent": "Claude"])
        let session = try await rig.asking().id
        rig.approvals.allow(session, instructions: "")
        _ = try await answer.value
        _ = try await rig.call(5, "rename_group", ["group": "g1", "why": "x"])                // allowed: applied at once
        let call = Task { try await rig.call(6, "apply_edit", ["path": "a.swift", "why": "Fix."]) }
        let deadline = Date().addingTimeInterval(3)
        while rig.proposals.pending.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        let held = try XCTUnwrap(rig.proposals.pending.first)
        rig.proposals.reject(held.id)
        _ = try await call.value
        rig.events.post("Opened repo: 3 files", tag: "repoOpened")

        let polled = try await rig.call(7, "list_events")
        let first = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(polled.text.utf8)) as? [String: Any])
        let events = first["events"] as? [[String: Any]] ?? []
        XCTAssertEqual(events.compactMap { $0["kind"] as? String }, ["proposalApplied", "proposalArrived", "proposalRejected", "repoOpened"])
        XCTAssertEqual(events.first?["appliedBy"] as? String, "autoApply")
        XCTAssertEqual(events[1]["proposalID"] as? String, held.id.uuidString)
        XCTAssertEqual(events[2]["proposalID"] as? String, held.id.uuidString)
        let next = try XCTUnwrap(first["nextToken"] as? String)

        rig.approvals.end(session, why: .byPerson)
        let later = rig.eventLog.since(Int(next) ?? 0).events
        XCTAssertEqual(later.map(\.kind), ["sessionEnded"])
        XCTAssertEqual(later.first?.fields["why"], "byPerson")
    }

    func testNavigateGoesWhereTheGoMenuGoes() {
        let ui = UIPointerService.shared, m = AppModel.shared
        m.inspectorVisible = false
        XCTAssertFalse(ToolOutcome.isFailure(ui.navigate(["area": "Legend"])))
        XCTAssertEqual(m.rightTab, .legend)
        XCTAssertTrue(m.inspectorVisible, "the Inspector shows, as the Go menu does")
        XCTAssertFalse(ToolOutcome.isFailure(ui.navigate(["area": "slabs"])))
        XCTAssertEqual(m.rightTab, .slabs)
        XCTAssertFalse(ToolOutcome.isFailure(ui.navigate(["area": "home"])))
        let bad = ui.navigate(["area": "nowhere"])
        XCTAssertTrue(ToolOutcome.isFailure(bad) && bad.contains("history"), bad)
    }

    func testCopyPutsTextOnTheClipboard() throws {
        let board = NSPasteboard.general
        let kept = board.string(forType: .string)
        defer { board.clearContents(); if let kept { board.setString(kept, forType: .string) } }
        let out = UIPointerService.shared.copy(["text": "fn:Sources/App.swift#main"])
        XCTAssertFalse(ToolOutcome.isFailure(out))
        XCTAssertEqual(board.string(forType: .string), "fn:Sources/App.swift#main")
        XCTAssertTrue(out.contains(#""copied":true"#), out)
    }
}

/// I1: MCP versions as Verbinal speaks them — negotiated, the stateless one, the unsupported refused — in the app and
/// in the bridge while the app is closed.
@MainActor
final class ProtocolVersionTests: XCTestCase {
    func testInitializeNegotiatesALegacyVersion() async throws {
        let rig = try GateRig()
        for (asked, answered) in [("2025-06-18", "2025-06-18"), ("2024-11-05", "2024-11-05"), ("2099-01-01", "2025-11-25"),
                                  ("2026-07-28", "2025-11-25")] {
            let reply = try await rig.raw(Int.random(in: 100...100_000), "initialize", ["protocolVersion": asked, "clientInfo": ["name": "c", "version": "1"]])
            XCTAssertEqual((reply["result"] as? [String: Any])?["protocolVersion"] as? String, answered, asked)
        }
    }

    func testAModernRequestIsAnsweredStatelesslyInItsShape() async throws {
        let rig = try GateRig()
        try await rig.bridge.send(AgentSession.relayIntroduction(secret: AgentSession.newRelaySecret(), identity: .current()))
        let meta: [String: Any] = [MCPProtocol.Meta.protocolVersion: "2026-07-28",
                                   MCPProtocol.Meta.clientInfo: ["name": "modern-client", "version": "2.0"]]
        let discovered = try await rig.raw(1, "server/discover", ["_meta": meta])
        let discover = try XCTUnwrap(discovered["result"] as? [String: Any])
        XCTAssertEqual(discover["supportedVersions"] as? [String], MCPProtocol.supported)
        XCTAssertEqual(discover["resultType"] as? String, "complete")
        XCTAssertEqual(discover["ttlMs"] as? Int, MCPProtocol.listTTLMilliseconds)

        let listed = try await rig.raw(2, "tools/list", ["_meta": meta])
        let list = try XCTUnwrap(listed["result"] as? [String: Any])
        XCTAssertFalse((list["tools"] as? [Any] ?? []).isEmpty)
        XCTAssertEqual(list["cacheScope"] as? String, "private")
        XCTAssertNotNil((list["_meta"] as? [String: Any])?[MCPProtocol.Meta.serverInfo])
        let connection = try XCTUnwrap(rig.agents.connections.first)
        XCTAssertEqual(connection.client, "modern-client 2.0", "no initialize: the client is known from its _meta")
        XCTAssertEqual(connection.protocolVersion, "2026-07-28")
    }

    func testAVersionNotSpokenIsRefusedNamingThoseThatAre() async throws {
        let rig = try GateRig()
        let reply = try await rig.raw(3, "tools/list", ["_meta": [MCPProtocol.Meta.protocolVersion: "2030-01-01"]])
        let error = try XCTUnwrap(reply["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, MCPProtocol.unsupportedVersionCode)
        XCTAssertEqual((error["data"] as? [String: Any])?["supported"] as? [String], MCPProtocol.supported)
        XCTAssertEqual((error["data"] as? [String: Any])?["requested"] as? String, "2030-01-01")
    }

    func testTheBridgeNegotiatesTooWhileTheAppIsClosed() async throws {
        let (assistant, bridgeSide) = InMemoryTransport.pair()
        let inbox = Inbox(assistant)
        let manifest = ResilientBridge.ManifestCache(urls: [URL(fileURLWithPath: NSTemporaryDirectory() + "verbinal-manifest-\(UUID().uuidString).json")])
        var configuration = ResilientBridge.Configuration(serverVersion: "test", notRunningMessage: "Open Verbinal Code.",
                                                          instructions: nil, identity: .current())
        configuration.firstConnectGrace = .milliseconds(50)
        let bridge = ResilientBridge(client: bridgeSide, connect: { nil }, manifest: manifest, configuration: configuration)
        Task { await bridge.run() }
        try await assistant.send(rpc(1, "initialize", ["protocolVersion": "2031-01-01"]))
        let initialized = await inbox.next(where: { $0["id"] as? Int == 1 })
        XCTAssertEqual((initialized?["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-11-25")
        try await assistant.send(rpc(2, "server/discover", ["_meta": [MCPProtocol.Meta.protocolVersion: "2026-07-28"]]))
        let discovered = await inbox.next(where: { $0["id"] as? Int == 2 })
        XCTAssertEqual((discovered?["result"] as? [String: Any])?["supportedVersions"] as? [String], MCPProtocol.supported)
        try await assistant.send(rpc(3, "tools/list", ["_meta": [MCPProtocol.Meta.protocolVersion: "1999-01-01"]]))
        let refused = await inbox.next(where: { $0["id"] as? Int == 3 })
        XCTAssertEqual((refused?["error"] as? [String: Any])?["code"] as? Int, MCPProtocol.unsupportedVersionCode)
        await bridge.stop("test over")
    }
}

/// G: the person's AI Guide — what every assistant reads.
@MainActor
final class AIGuideTests: XCTestCase {
    func testGuidesAreNamedValidatedAndKept() throws {
        let file = URL(fileURLWithPath: NSTemporaryDirectory() + "verbinal-guide-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let guide = AIGuideService(file: file)
        guide.knownToolNames = ["create_slab"]
        var changes = 0
        guide.onChange = { changes += 1 }
        XCTAssertEqual(AIGuideService.slug("How we name Slabs!"), "how_we_name_slabs")
        let g = try guide.addGuide(name: "How we name slabs", description: "Slab naming.", body: "Name slabs after the layer: ui, domain, infra.")
        XCTAssertEqual(g.name, "how_we_name_slabs")
        XCTAssertThrowsError(try guide.addGuide(name: "create slab", description: "x", body: nil)) { XCTAssertEqual($0 as? AIGuideError, .nameCollidesWithTool) }
        XCTAssertThrowsError(try guide.addGuide(name: "how-we-name-slabs", description: "x", body: nil)) { XCTAssertEqual($0 as? AIGuideError, .nameTaken) }
        XCTAssertThrowsError(try guide.addGuide(name: "long", description: String(repeating: "x", count: 601), body: nil))
        XCTAssertThrowsError(try guide.setOverride(tool: "no_such_tool", description: "x"))
        try guide.setOverride(tool: "create_slab", description: "Make a slab — ours are named by layer.")
        XCTAssertEqual(changes, 2)
        let relaunched = AIGuideService(file: file)
        XCTAssertEqual(relaunched.guides.map(\.name), ["how_we_name_slabs"])
        XCTAssertEqual(relaunched.overrides["create_slab"], "Make a slab — ours are named by layer.")
        try guide.setOverride(tool: "create_slab", description: "  ")
        XCTAssertNil(guide.overrides["create_slab"], "empty restores the built-in description")
        XCTAssertTrue(guide.standingRules?.contains("`how_we_name_slabs` — Slab naming.") == true)
    }

    func testAssistantsReadTheGuideAndCanOnlyProposeToChangeIt() async throws {
        let rig = try await GateRig.make()
        try rig.guide.addGuide(name: "house rules", description: "Read before changing the layout.", body: "Never move files out of the core island.")
        try rig.guide.setOverride(tool: "echo", description: "Says it back — the person's words.")
        let answer = rig.startSession(4, ["agent": "Claude"])
        rig.approvals.allow(try await rig.asking().id, instructions: "")
        _ = try await answer.value

        let listed = try await rig.raw(5, "tools/list", [:])
        let tools = (listed["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        XCTAssertEqual(tools.first { $0["name"] as? String == "echo" }?["description"] as? String, "Says it back — the person's words.")
        XCTAssertTrue((tools.first { $0["name"] as? String == "house_rules" }?["description"] as? String ?? "").contains("Read before changing the layout."))
        let read = try await rig.call(6, "house_rules")
        XCTAssertEqual(read.isError, false)
        XCTAssertEqual(read.text, "Never move files out of the core island.")
        let described = try await rig.call(7, "describe_app")
        XCTAssertTrue(described.text.hasPrefix("## The person's standing rules — read these first"), String(described.text.prefix(80)))

        rig.permissions.set(.standingInstruction, allowed: true)   // never settable: it still waits
        let call = Task { try await rig.call(8, "set_tool_description", ["tool": "echo", "description": "Mine now.", "why": "Clearer."]) }
        let deadline = Date().addingTimeInterval(3)
        while rig.proposals.pending.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        let held = try XCTUnwrap(rig.proposals.pending.first)
        XCTAssertEqual(held.kind, .standingInstruction)
        XCTAssertEqual(rig.guide.overrides["echo"], "Says it back — the person's words.", "nothing changes until the person applies it")
        rig.proposals.apply(held.id)
        _ = try await call.value
        XCTAssertEqual(rig.guide.overrides["echo"], "Mine now.")
    }

    func testAChangeToTheGuideTellsConnectedAssistantsTheirListChanged() async throws {
        let rig = try await GateRig.make()
        try rig.guide.addGuide(name: "naming", description: "How we name things.", body: nil)
        let told = await rig.notification("notifications/tools/list_changed")
        XCTAssertTrue(told, "the bridge hears tools/list_changed")
    }
}
