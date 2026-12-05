import Combine
import Foundation

/// One MCP tool: a name + description + JSON-Schema, and a main-actor invoke. Most tools return a text
/// result via `invoke`; tools that produce non-text output (e.g. `capture_scene` → a PNG) set `rich`,
/// which returns raw MCP content blocks + an error flag and takes precedence over `invoke`.
struct VerbinalTool {
    let name: String
    let description: String
    let inputSchema: [String: Any]
    let invoke: @MainActor ([String: Any]) -> String
    var rich: (@MainActor ([String: Any]) -> (content: [[String: Any]], isError: Bool))? = nil
    /// A tool that waits on the screen (the UI pointer: reading the windows, scrolling something into view): answered
    /// by `dispatch`, awaited. Its `invoke` is what `handle` says without waiting.
    var live: (@MainActor ([String: Any]) async -> String)? = nil
    /// An image tool that waits a moment first (capture_view lets the floating cards redraw flat — X-1): awaited by
    /// `dispatch`; `rich` is what `handle` does without waiting.
    var liveRich: (@MainActor ([String: Any]) async -> (content: [[String: Any]], isError: Bool))? = nil
    /// Which area of the app it belongs to (`VerbinalTools.areas`) — the tool map list_apps / describe_app show.
    var area = ""
}

/// Discovery contract between the running GUI app and the `VerbinalCode mcp` bridge subprocess: on
/// listener-open the app writes its current unix-socket path into a well-known sidecar file; the bridge
/// (this same binary, launched by the MCP client with `mcp`) reads it and `connect()`s there. The path
/// indirection hands out a fresh socket per launch (a stale socket from a crashed run can't confuse a
/// new one) and lets the helper probe without baking in `Bundle.main` paths.
///
/// **Sandbox (App Store):** a sandboxed build gets a private CONTAINER, and the bridge — launched by
/// Claude Desktop — runs in its OWN container at a different path, so neither could see the other under
/// Application Support. The shared **App Group** container is the one location both reach, so the sidecar
/// + socket live there. macOS App Group IDs are team-ID-prefixed and must be declared in the
/// `com.apple.security.application-groups` entitlement of the signed `.app` (see VerbinalCode.entitlements).
///
/// **Non-sandboxed dev build (`swift run`)** has no App Group entitlement, so `groupContainerDirectory()`
/// returns nil and we fall back to `~/Library/Application Support/VerbinalCode` — both processes are
/// unsandboxed there, so the real path is shared. The same code is correct in both worlds.
enum MCPSidecar {
    /// Bundle id of the signed `.app` (the com.codebg.Verbinal.apps.* family); `XcodeProjectTests` pin it to
    /// the Xcode target's PRODUCT_BUNDLE_IDENTIFIER.
    static let appBundleID = "com.codebg.Verbinal.apps.code"

    /// App Group shared between the GUI app and the `mcp` bridge subprocess — both are the SAME signed
    /// binary, so one entitlements file covers both. The identifier itself lives in `AppContainer` (the
    /// single source shared with the MetaRepo store); this alias keeps the call sites here readable.
    static let appGroupID = AppContainer.appGroupID

    static let fileName = "mcp.sock-path"

    /// Shared App Group container, or nil when the process isn't entitled for it (unsandboxed dev builds,
    /// unit tests) — callers fall back to the legacy per-bundle paths.
    static func groupContainerDirectory() -> URL? {
        AppContainer.groupContainer()
    }

    /// Writable directories to HOST the socket + sidecar, most-preferred first. The app TRIES these in
    /// order until `bind()` succeeds: an unentitled build (e.g. an adhoc-signed dev `.app` launched via
    /// `containermanagerd`) can get a non-nil but UNWRITABLE App Group path, so the fallbacks are
    /// essential. App Group leads (the only path a sandboxed app + its sandboxed bridge share); then
    /// `~/Library/Application Support/VerbinalCode`, which a non-sandboxed app + bridge both resolve to
    /// the same real path; then temp as a last resort.
    static func hostCandidates() -> [URL] {
        if let own = AppDefaults.developmentMCPDirectory() { return [own] }   // a harness run keeps to its own folder
        var dirs: [URL] = []
        if let group = groupContainerDirectory() { dirs.append(group) }
        if let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            dirs.append(base.appendingPathComponent("VerbinalCode", isDirectory: true))
        }
        dirs.append(FileManager.default.temporaryDirectory.appendingPathComponent("VerbinalCode", isDirectory: true))
        return dirs
    }

    /// Directories the bridge probes for the sidecar (first hit wins): the host candidates above + the
    /// legacy sandboxed-container path. Symmetric with `hostCandidates()` so the bridge finds the sidecar
    /// in whichever host dir the app's bind succeeded.
    static func candidateDirectories() -> [URL] {
        if let own = AppDefaults.developmentMCPDirectory() { return [own] }   // its bridge looks only there
        var paths = hostCandidates()
        let home = FileManager.default.homeDirectoryForCurrentUser
        paths.append(home.appendingPathComponent(
            "Library/Containers/\(appBundleID)/Data/Library/Application Support/VerbinalCode", isDirectory: true))
        return paths
    }

    /// A PID-stamped socket path inside `dir`, or nil if it wouldn't fit `sockaddr_un.sun_path`. The length
    /// budget is `MCPSocketPath` — the SAME limit `bind()` enforces in `withUnixAddr` — so this guard can't
    /// drift from the real constraint (it previously used a stricter, hand-picked `100`).
    static func socketPath(in dir: URL) -> String? {
        let p = dir.appendingPathComponent("mcp-\(getpid()).sock").path
        return MCPSocketPath.fits(p) ? p : nil
    }

    /// Best-effort suggested path (first host candidate that fits). Kept for diagnostics/tests; the
    /// server actually iterates `hostCandidates()` and binds the first that works. The fallback (only
    /// reached if no candidate — including temp — fits) uses the SAME temp dir + naming as the candidates,
    /// not a divergent hard-coded `/tmp`, so a returned path is consistent with what `start()` would bind.
    static func suggestedSocketPath() -> String {
        for dir in hostCandidates() { if let p = socketPath(in: dir) { return p } }
        return FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(getpid()).sock").path
    }

    /// Atomically write the socket path (single line + newline) into `dir` for the bridge to read.
    /// Returns whether the write landed — an App Group container can exist yet refuse an unentitled
    /// process (macOS's group-container protection), so a write there can fail outright.
    @discardableResult
    static func write(socketPath: String, inDir dir: URL) -> Bool {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try Data((socketPath + "\n").utf8).write(to: dir.appendingPathComponent(fileName), options: .atomic)
            return true
        } catch { return false }
    }
    /// Convenience: write into the first host candidate that ACCEPTS the write (same-process flows / tests).
    /// Falls through exactly like the server's bind loop — taking `.first` blindly wrote into a protected
    /// App Group container, failed silently, and left `read()` with nothing to find.
    static func write(socketPath: String) {
        for dir in hostCandidates() where write(socketPath: socketPath, inDir: dir) { return }
    }

    /// Read the socket path the running app last wrote, probing `directories` in order (tests pass an
    /// explicit list so a real app's sidecar can't shadow them).
    static func read(directories: [URL] = candidateDirectories()) -> String? {
        for dir in directories {
            let url = dir.appendingPathComponent(fileName)
            if let data = try? Data(contentsOf: url), let s = String(data: data, encoding: .utf8) {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t }
            }
        }
        return nil
    }

    /// Remove the sidecar from every candidate dir (best-effort).
    static func clear() {
        for dir in candidateDirectories() {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(fileName))
        }
    }
}

/// Runtime identity of THIS server process — surfaced in `initialize` (serverInfo) and `get_current_view`
/// so an MCP client (or a QA agent) can tell WHICH instance + build it actually reached. Every recurring
/// "MCP hangs" report has traced to a stale/wedged or DUPLICATE instance owning the App-Group sidecar (two
/// dev builds racing — e.g. an Xcode Debug run alongside a `swift run -c release` one). Without this, "which
/// instance did I reach, and is it fresh?" is unanswerable from the client side, so a stale-instance hang
/// masquerades as a tool defect. `pid` = identity (constant across one instance's calls; a change mid-session
/// means the client hopped instances); `build` = the executable path (debug / release / .app); `buildStamp`
/// = its mtime (the freshness signal the §0.1 STALE_BUILD check compares against the MCP-source mtime).
enum MCPServerIdentity {
    private static let stampFormatter = ISO8601DateFormatter()
    static func dict() -> [String: Any] {
        let path = Bundle.main.executablePath ?? CommandLine.arguments.first ?? "?"
        return ["pid": Int(getpid()), "build": path, "buildStamp": buildStamp(executable: path)]
    }
    /// A packaged app is identified by its version; only a bare dev binary (`swift run`) by its mtime — the
    /// freshness signal QA compares. Reading the executable's timestamp in the SHIPPED app would be a file-
    /// timestamp access outside the reasons its privacy manifest declares (container / user-granted files).
    static func buildStamp(executable path: String) -> String {
        let info = Bundle.main.infoDictionary
        if Bundle.main.bundleURL.pathExtension == "app",
           let v = info?["CFBundleShortVersionString"] as? String, let b = info?["CFBundleVersion"] as? String {
            return "\(v) (\(b))"
        }
        let mtime = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
        return mtime.map { stampFormatter.string(from: $0) } ?? "?"
    }
}

/// Minimal MCP JSON-RPC dispatcher: initialize / tools/list / tools/call → the verbinal tools.
///
/// `handle` (and therefore each tool `invoke`) runs on the main actor so tools can mutate the UI safely —
/// but `serve`'s socket read/send loop is `nonisolated` (runs off the main actor). This separation is
/// load-bearing: a scene-mutating tool (e.g. apply_onion_layout) bumps `sceneVersion`, which triggers a
/// full board re-render ON THE MAIN ACTOR; if the serve loop also lived on the main actor, that re-render
/// would starve the response send and the client would time out (the "layout hangs the MCP server" bug).
/// With serve off-main, the response is delivered as soon as `invoke` returns — the re-render runs
/// independently and never blocks the reply.
@MainActor
final class MCPServer {
    private let tools: [VerbinalTool]
    private let byName: [String: VerbinalTool]
    /// Who is connected — the registry Settings ▸ AI Agent and the toolbar show. `nonisolated` so the off-main
    /// serve loop can reach it (it is main-actor isolated itself, so every touch hops there).
    nonisolated let agents: AgentConnections
    /// Who may call: the person's answers to `start_session` (A2).
    nonisolated let approvals: SessionApprovals
    /// Every session's log (A3): what happened, who did it, and why.
    nonisolated let log: SessionLogStore
    /// What the person lets an assistant change without asking, and the changes waiting for them (B).
    nonisolated let permissions: ChangePermissions
    nonisolated let proposals: ProposalQueue
    /// What assistants did that the person would look for later (K4), the audit stream (K5), and the app's events (K6).
    let activity: AgentActivityHistory
    let audit: AgentAudit
    let events: AppEvents
    /// What `list_events` answers: what an assistant may be waiting on.
    let eventLog: AgentEventLog
    /// The person's AI Guide: their guides (read-only tools), their descriptions of these tools, their standing rules.
    let guide: AIGuideService
    /// How long a change waiting for the person holds the assistant's call before answering `pending`.
    var proposalWait: Duration = .seconds(120)
    /// What `ToolClass.resolve` asks about a call: whether a repo-relative path names a file that exists (writing it is
    /// "Overwrite or delete code", else "New files"), and whether an entity key names something an assistant made.
    var fileExists: (String) -> Bool = { path in
        guard let root = AppModel.shared.repo?.root, let url = AppActions.confinedURL(root: root, path: path) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }
    var madeByAssistant: (String) -> Bool = { _ in false }
    /// The person's authored work (the model): snapshot before / after each applied change — what it made, and the
    /// way back (`undo_last_change`). Nil → changes still apply, untracked.
    var work: AuthoredWork? {
        didSet {
            madeByAssistant = { [weak work] key in work?.madeBy[key] != nil }
            absorbWork()
            // A drag sends many changes: the person's are told once it settles.
            watchingWork = work?.authoredChanged.debounce(for: .milliseconds(400), scheduler: DispatchQueue.main)
                .sink { [weak self] in MainActor.assumeIsolated { self?.noticePersonChanges() } }
        }
    }
    /// Told what an assistant's change made (its entity keys) — Follow agent activity goes there (H).
    var follower: (([String]) -> Void)?
    /// Each session's applied changes, newest last — what `undo_last_change` takes back (in memory; the last 20).
    private var undoSteps: [UUID: [UndoStep]] = [:]
    /// The work as last accounted for — after the assistant's last call, the app's last load, or the person's last
    /// change already told. What differs from it, outside any call, is the person's (K2).
    private var seen: (project: String?, state: AuthoredState)?
    private var watchingWork: AnyCancellable?

    /// The class of this call — the static table, refined by what the call touches.
    func resolvedClass(_ name: String, _ args: [String: Any]) -> ToolClass? {
        if name == "apply_changes" {   // C4: one change made of several — it applies at once only if EVERY kind in it would
            let kinds = ((args["steps"] as? [[String: Any]]) ?? []).compactMap { s -> ChangeKind? in
                guard let t = s["tool"] as? String, t != "apply_changes",
                      case .change(let k)? = resolvedClass(t, s["args"] as? [String: Any] ?? [:]) else { return nil }
                return k
            }
            return .change(kinds.first { !permissions.allows($0) } ?? kinds.first ?? .layout)
        }
        return ToolClass.resolve(name, args, fileExists: fileExists, madeByAssistant: madeByAssistant)
            ?? (guide.guide(named: name) != nil ? .read : nil)   // the person's guides answer, and change nothing
    }
    init(tools: [VerbinalTool], agents: AgentConnections? = nil, approvals: SessionApprovals? = nil, log: SessionLogStore? = nil,
         permissions: ChangePermissions? = nil, proposals: ProposalQueue? = nil, activity: AgentActivityHistory? = nil,
         audit: AgentAudit? = nil, events: AppEvents? = nil, eventLog: AgentEventLog? = nil, guide: AIGuideService? = nil) {
        self.tools = tools; self.agents = agents ?? .shared; self.approvals = approvals ?? .shared; self.log = log ?? .shared
        self.permissions = permissions ?? .shared; self.proposals = proposals ?? .shared
        self.activity = activity ?? .shared; self.audit = audit ?? .shared; self.events = events ?? .shared
        self.eventLog = eventLog ?? .shared
        self.guide = guide ?? .shared
        self.guide.knownToolNames = Set(tools.map(\.name))
        let polled = self.eventLog
        self.byName = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let sessions = self.approvals, logs = self.log
        self.agents.onClosedByPerson = { [weak sessions] in sessions?.end($0, why: .closedByPerson) }
        sessions.onStarted = { [weak logs] in logs?.started($0) }
        sessions.onDeclined = { [weak logs] in logs?.declined($0) }
        let queue = self.proposals
        sessions.onEnded = { [weak logs, weak sessions, weak queue, weak polled] id, why, at in
            polled?.append("sessionEnded", ["session": id.uuidString, "why": why.rawValue], at: at)
            logs?.ended(id, why: why, at: at, idleMinutes: sessions?.idleMinutes ?? SessionApprovals.defaultIdleMinutes)
            queue?.withdrawAll(of: id)                       // what it was still waiting on goes with it
        }
        queue.performer = { [weak self] p in
            guard let frame = p.frame else { return nil }
            return self?.applyTracked(frame, tool: p.tool, kind: p.kind, session: p.session, agent: p.agent, why: p.why, summary: p.summary)
        }
        queue.onProposed = { _ in }   // the server logs the hold itself, with the call it came from
        let history = self.activity
        queue.onDecided = { [weak logs, weak history, weak polled] p in
            let failed = p.result?.hasPrefix("failed") == true
            let event: String? = switch p.state {
            case .applied: failed ? "proposalFailed" : "proposalApplied"
            case .rejected: "proposalRejected"
            case .withdrawn: "proposalWithdrawn"
            case .pending: nil
            }
            if let event {
                var fields = ["proposalID": p.id.uuidString, "proposalKind": p.kind.rawValue, "tool": p.tool, "session": p.session.uuidString]
                if p.state == .applied { fields["appliedBy"] = "person" }
                polled?.append(event, fields)
            }
            let outcome: AgentActivityEntry.Outcome? = switch p.state {
            case .applied: failed ? .failed : .appliedByPerson
            case .rejected: .rejected
            case .withdrawn: .withdrawn
            case .pending: nil
            }
            if let outcome {
                history?.append(AgentActivityEntry(at: p.decidedAt ?? Date(), session: p.session, agent: p.agent, tool: p.tool,
                                                   kind: p.kind, summary: p.summary, outcome: outcome, proposal: p.id))
            }
            switch p.state {
            case .applied: logs?.change(p.session, tool: p.tool, summary: p.summary, why: p.why, how: "applied by the person",
                                        failed: p.result?.hasPrefix("failed") == true ? p.result : nil, proposal: p.id, tag: "approved")
            case .rejected: logs?.proposalEnded(p.session, "The person rejected: \(p.summary)", why: p.why, proposal: p.id, tag: "rejected", who: .person)
            case .withdrawn: logs?.proposalEnded(p.session, "Withdrawn before the person answered: \(p.summary)", why: p.why, proposal: p.id, tag: "withdrawn", who: .assistant)
            case .pending: break
            }
        }
        self.events.listen(self)
        // The guide changed: every connected assistant is told its tool list did (MCP's tools/list_changed).
        let connections = self.agents
        self.guide.onChange = {
            let frame = Data(#"{"jsonrpc":"2.0","method":"notifications/tools/list_changed"}"#.utf8)
            Task { await connections.broadcast(frame) }
        }
    }

    /// General description handed to the MCP client at `initialize` (clients surface it to the model as
    /// server instructions) — the protocol-level overview of what Verbinal Code is and how to drive it.
    static let instructions = """
    Verbinal Code is a native macOS app whose 3D repository view is called CodeWorld: it renders a git \
    repo as a live 3D map where files, functions, and packages are shaped, colored 3D glyphs — SHAPE = a \
    function's recovered architectural role, HUE = its module's paradigm — alongside a right panel with \
    Files / Code / Legend / Selection / History tabs. Each opened repo is a persistent MetaRepo "project". \
    These tools drive that live app — manage projects (list_projects / open_project); query the repo, the \
    canonical code graph, and the current view; orbit / pan / zoom / frame the camera; select and open \
    files and functions; classify a function's construct and pin its shape (classify_node / set_construct), \
    read per-module paradigms and tint by them (list_paradigms / set_paradigm_hue); reshape the layout \
    (set_plates / set_galaxy, set_plate_shape, move_plate / reset_plates, apply_onion_layout); find and highlight dependency cycles (find_cycles / \
    highlight_cycles); attach persistent note-comments to code nodes (add_note / list_notes); customize the \
    shape legend, promote directories, and paint graffiti tags; browse commit history (list_commits / \
    highlight_commit / view_repo_at_commit); show an info banner; and capture CodeWorld to a PNG. Call \
    describe_app for a categorized tour. Camera/scene/layout changes apply on the next rendered frame. \
    A change (layout, notes and marks, code edits, projects) takes a `why`: it applies at once when the person \
    allows its kind, otherwise it waits for them in Pending; anything that removes or resets always waits.
    """

    /// `nonisolated` so the socket read/send runs OFF the main actor; only `handle` (and the tool invoke
    /// inside it) hops onto the main actor. A tool-triggered re-render therefore can't block the reply.
    ///
    /// A clean EOF finishes `incoming` without throwing, so the loop just ends and we close silently — a
    /// peer that simply hung up is not an error. But a framing/overflow/I-O fault finishes the stream by
    /// THROWING (`MCPTransportError.framing` on a malformed Content-Length header or buffer overflow,
    /// `.io` on a read fault), which lands here looking identical to a disconnect unless we inspect it. We
    /// log those to stderr (the same channel the rest of the lifecycle uses) so a protocol bug is
    /// debuggable instead of silently dropping the connection.
    nonisolated func serve(on transport: MCPTransport) async {
        let connection = await agents.opened(transport)
        defer {
            Task { @MainActor [agents, approvals, log] in
                if let session = agents.connection(connection)?.session {
                    approvals.abandon(session)                                   // stopped waiting
                    if approvals.approval(for: session) != nil { log.app(session, "The assistant's connection closed.") }
                }
                agents.closed(connection)
            }
        }
        do {
            for try await frame in transport.incoming {
                if Self.waitsForThePerson(frame) {
                    // Answered when the person decides — meanwhile the connection keeps reading, so a bridge that hangs
                    // up while asking is noticed and its request leaves the window.
                    Task { if let resp = await route(frame, from: connection) { try? await transport.send(resp) } }
                } else if let resp = await route(frame, from: connection) {
                    try? await transport.send(resp)
                }
            }
        }
        catch let error as MCPTransportError {
            switch error {
            case .closed: break                                     // peer hung up while we were mid-stream
            case .framing, .io:
                FileHandle.standardError.write(Data("[mcp] connection dropped — \(error.localizedDescription)\n".utf8))
            }
        }
        catch { FileHandle.standardError.write(Data("[mcp] connection dropped — \(error.localizedDescription)\n".utf8)) }
        await transport.close()
    }

    /// One frame from a connection. What the connection says about itself (the bridge's introduction, the client's
    /// `initialize`, each call) goes to the registry; a call needs an allowed session — `start_session` asks the person
    /// for one — and the request itself goes to `handle`.
    func route(_ frame: Data, from connection: UUID) async -> Data? {
        guard let obj = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any],
              let method = obj["method"] as? String else { return handle(frame) }
        let params = obj["params"] as? [String: Any]
        // I1: a modern request declares its version in `_meta`. One not spoken is refused, naming those that are; the
        // first one opens a stateless client (no `initialize`); its answer has the modern shape.
        let declared = MCPProtocol.declaredVersion(params)
        if let declared, !MCPProtocol.supported.contains(declared) {
            return obj["id"] == nil ? nil : MCPProtocol.unsupported(id: obj["id"], requested: declared)
        }
        if let declared, method != "server/discover", agents.connection(connection)?.protocolVersion == nil {
            agents.initialized(connection, params: ["protocolVersion": declared, "clientInfo": MCPProtocol.declaredClient(params) ?? [:]])
        }
        let reply = await routed(obj, method: method, params: params, frame: frame, from: connection)
        guard declared != nil || method == "server/discover" else { return reply }
        return reply.map { MCPProtocol.modernized($0, method: method) }
    }

    private func routed(_ obj: [String: Any], method: String, params: [String: Any]?, frame: Data,
                        from connection: UUID) async -> Data? {
        switch method {
        case AgentSession.relayNotification:
            agents.introduced(connection, params: params)
            if agents.connection(connection)?.session == nil {   // a bridge's earlier session continues after a restart
                let session = approvals.session(forRelay: agents.connection(connection)?.relayFingerprint)
                agents.assignSession(connection, session)
                if approvals.approval(for: session) != nil, let r = agents.connection(connection)?.relay {
                    log.app(session, "The assistant reconnected (bridge pid \(r.pid), launched by \(r.parentName ?? "pid \(r.parentPID)")) — its session continues.")
                }
            }
            return nil
        case "initialize":
            agents.initialized(connection, params: params)
        case "tools/call":
            let name = params?["name"] as? String ?? ""
            agents.called(connection, tool: name)
            let session = session(of: connection)
            if name == "start_session" {
                return await startSession(obj["id"], params?["arguments"] as? [String: Any] ?? [:], connection: connection, session: session)
            }
            var active = false
            switch approvals.state(of: session) {
            case .active:
                approvals.touch(session); active = true
                AgentLiveActivity.shared.record(origin: agents.connection(connection)?.title ?? "an assistant", tool: name)
                AgentSounds.shared.agentCalled()
            case .none(let why):
                if !AgentSession.openBeforeSession.contains(name) {
                    // Lands only in a session that had a log (ended, not never-started): the refusal is a decision.
                    log.decision(session, "Refused \(name): \(why)", tag: "refused:sessionRequired", retry: "afterStartSession")
                    record(name, params, connection: connection, session: nil, outcome: "refused", since: Date())
                    return toolError(obj["id"], "sessionRequired — \(why) \(AgentSession.instructions)")
                }
            }
            let begun = Date()
            let callID = UUID()   // every entry this call causes carries it — explain_log_entry follows it
            let response: Data?
            if active, byName[name] != nil,
               case .change(let kind)? = resolvedClass(name, params?["arguments"] as? [String: Any] ?? [:]) {
                response = await change(name, kind, obj, connection: connection, session: session, call: callID)
            } else if name == "describe_app" {
                response = describeApp(obj["id"], params?["arguments"] as? [String: Any] ?? [:], connection: connection, session: session, frame: frame)
            } else if AgentSession.connectionTools.contains(name) {
                response = sessionLogTool(name, obj["id"], params?["arguments"] as? [String: Any] ?? [:], session: session)
            } else if active {
                // A view call can touch the authored work too (plate shapes, bases): the assistant's, not the person's.
                noticePersonChanges()
                let agent = approvals.approval(for: session)?.request.agent ?? agents.connection(connection)?.title
                response = await events.duringAssistantCall(agent: agent) { await dispatch(frame) }
                absorbWork()
            } else {
                response = await dispatch(frame)
            }
            let pending = response.flatMap { String(data: $0, encoding: .utf8) }?.contains(#"\"pending\":true"#) == true
            if active {
                log.call(session, tool: name, failed: Self.failure(in: response), seconds: Date().timeIntervalSince(begun),
                         call: callID, retry: pending ? "later" : nil)
            }
            record(name, params, connection: connection, session: active ? session : nil,
                   outcome: pending ? "held" : Self.failure(in: response) == nil ? "done" : "failed", since: begun, call: callID)
            return response
        default: break
        }
        return handle(frame)
    }

    /// A change: it needs a `why`. Allowed (the person's setting for its kind) → applied now and logged with the why;
    /// otherwise held in Pending, the call waiting a while for the person's Apply / Reject.
    private func change(_ name: String, _ kind: ChangeKind, _ obj: [String: Any], connection: UUID, session: UUID, call: UUID) async -> Data? {
        let id = obj["id"]
        var params = obj["params"] as? [String: Any] ?? [:]
        var args = params["arguments"] as? [String: Any] ?? [:]
        let why = (args.removeValue(forKey: "why") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !why.isEmpty else {
            log.decision(session, "Stopped \(name): a change needs a why", call: call, tag: "stopped:whyRequired", retry: "now")
            return toolError(id, "whyRequired — this is a change (\(kind.title)): say in `why`, in one sentence, why you make it. The person sees it, and your session's log keeps it.")
        }
        params["arguments"] = args
        var stripped = obj
        stripped["params"] = params
        guard let frame = try? JSONSerialization.data(withJSONObject: stripped) else { return errorReply(id, -32603, "internal error") }
        // Malformed arguments fail now, not after the person pressed Apply.
        if let tool = byName[name] {
            let problem = Self.missingRequired(args, schema: tool.inputSchema).map { "missing required `\($0)`" }
                ?? Self.invalidArgument(args, schema: tool.inputSchema)
            if let problem {
                log.decision(session, "Stopped \(name) before Pending: \(problem)", call: call, tag: "stopped:invalidParams", retry: "no")
                return errorReply(id, -32602, "Invalid params for \(name): \(problem)")
            }
        }
        let summary = ProposalQueue.summary(name, args)
        let clip = String(why.prefix(300))
        let c = agents.connection(connection)
        let agentName = approvals.approval(for: session)?.request.agent ?? c?.title ?? "An assistant"
        let apply = { [weak self] () -> Data? in
            self?.applyTracked(frame, tool: name, kind: kind, session: session, agent: agentName, why: clip, summary: summary)
        }
        if approvals.autoApproves || permissions.allows(kind) {
            let reply = apply()
            let how = approvals.autoApproves ? "applied without asking (a development build run with VERBINAL_MCP_AUTOAPPROVE)"
                                             : "applied at once — the person allows “\(kind.title)”"
            let failed = Self.failure(in: reply)
            log.change(session, tool: name, summary: summary, why: clip, how: how, failed: failed, call: call,
                       tag: approvals.autoApproves ? "allowed:development" : "allowed:\(kind.rawValue)")
            activity.append(AgentActivityEntry(at: Date(), session: session, agent: agentName, tool: name, kind: kind, summary: summary,
                                               outcome: failed != nil ? .failed : name == "undo_last_change" ? .undone : .applied))
            eventLog.append(failed != nil ? "proposalFailed" : "proposalApplied",
                            ["tool": name, "proposalKind": kind.rawValue, "session": session.uuidString, "appliedBy": "autoApply"])
            return reply
        }
        let proposal = ProposalQueue.Proposal(id: UUID(), session: session, agent: agentName, client: c?.client ?? "an unnamed client",
                                              tool: name, kind: kind, summary: summary, why: clip, at: Date(), frame: frame)
        log.decision(session, "Held for the person — \(kind.heldBecause): \(summary)", why: clip, call: call, proposal: proposal.id,
                     tag: "held:\(kind.rawValue)", retry: "later")
        eventLog.append("proposalArrived", ["proposalID": proposal.id.uuidString, "proposalKind": kind.rawValue, "tool": name,
                                            "session": session.uuidString, "originKind": "assistant"])
        switch await proposals.propose(proposal, wait: proposalWait, perform: apply) {
        case .applied(let reply):
            return reply ?? toolError(id, "The person applied it, but it gave no answer.")
        case .rejected:
            return toolError(id, "rejected — the person rejected this change (\(summary)). Ask them in the conversation before trying it another way.")
        case .withdrawn:
            return toolError(id, "withdrawn — this change was withdrawn before the person answered.")
        case .stillPending:
            let out: [String: Any] = ["pending": true, "proposal": proposal.id.uuidString, "kind": kind.title, "heldBecause": kind.heldBecause,
                                      "note": "It waits in Pending for the person, who has not answered yet. get_proposal follows it; withdraw_proposal takes it back. It applies when they press Apply."]
            let text = (try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return reply(id, ["content": [["type": "text", "text": text]], "isError": false])
        }
    }

    /// Applies a change and keeps its trace: what it made (stamped with who made it) and the step back. Every
    /// assistant change goes through here — at once, or later from Pending (also after a relaunch).
    func applyTracked(_ frame: Data, tool: String, kind: ChangeKind, session: UUID, agent: String, why: String, summary: String) -> Data? {
        if tool == "delete_session_logs" { return deleteLogs(frame, session: session) }
        noticePersonChanges()   // what the person changed before this call is theirs, not this change's
        defer { absorbWork() }
        if tool == "undo_last_change" { return undoLast(frame, session: session) }
        let before = work?.authoredState, madeByBefore = work?.madeBy ?? [:]
        let reply = events.duringAssistantCall(agent: agent) { handle(frame) }
        guard Self.failure(in: reply) == nil else { return reply }
        for other in approvals.active where other.session != session {   // each open session hears it (K2)
            log.change(other.session, tool: tool, summary: "\(agent): \(summary)", why: why, how: "by another assistant",
                       failed: nil, tag: "anotherAssistant", who: .anotherAssistant)
        }
        let after = work?.authoredState
        let authored = before != nil && before != after
        if authored { work?.recordHistoryStep(author: agent) }   // one call, one step of the board's history (C1)
        if authored, let before, let after, let work {
            let made = MadeBy(session: session, agent: agent, at: Date(), tool: tool, why: why)
            let madeNow = after.entityKeys.subtracting(before.entityKeys)
            for key in madeNow { work.madeBy[key] = made }
            if !madeNow.isEmpty { follower?(Array(madeNow)) }
            for key in before.entityKeys.subtracting(after.entityKeys) where work.madeBy[key] != nil { work.madeBy[key] = nil }
        }
        let outside: String? = switch kind {
        case .editCode, .overwriteCode, .newFiles: "edited code — undo it in the editor or with git"
        case .projects, .stopWork: "opened, switched or closed the project — reopen it"
        case .settings: "changed a setting — set it back in Settings"
        default: authored ? nil : "changed nothing undo can restore"
        }
        var steps = undoSteps[session, default: []]
        steps.append(UndoStep(tool: tool, summary: summary, before: authored ? before : nil, after: authored ? after : nil,
                              madeByBefore: madeByBefore, notUndoable: outside))
        undoSteps[session] = Array(steps.suffix(20))
        return reply
    }

    /// K5: the audit stream's entry for a routed call — never its arguments, only their hash.
    private func record(_ tool: String, _ params: [String: Any]?, connection: UUID, session: UUID?, outcome: String, since: Date,
                        call: UUID = UUID()) {
        let args = params?["arguments"] as? [String: Any] ?? [:]
        audit.record(AuditEntry(call: call, at: Date(), session: session, origin: agents.connection(connection)?.title ?? "unknown",
                                tool: tool, toolClass: resolvedClass(tool, args)?.code ?? "unknown", outcome: outcome,
                                ms: Int(Date().timeIntervalSince(since) * 1000), hash: AuditEntry.hash(args)))
    }

    /// K2: what changed in the authored work since it was last accounted for, outside any assistant's call and any
    /// load — the person's change. Told to each open session; what the person removed is no longer an assistant's.
    func noticePersonChanges() {
        guard let work, !events.assistantIsActing else { return }
        let now = work.authoredState, project = work.authoredProject
        defer { seen = (project, now) }
        guard let seen, seen.project == project, seen.state != now else { return }
        for key in seen.state.entityKeys.subtracting(now.entityKeys) where work.madeBy[key] != nil { work.madeBy[key] = nil }
        let line = "You " + AuthoredState.describe(from: seen.state, to: now)
        for s in approvals.active { log.personChanged(s.session, line) }
    }

    /// The work as it is now is accounted for (an assistant's call, or the app's own load).
    private func absorbWork() { seen = work.map { ($0.authoredProject, $0.authoredState) } }

    /// One log entry as the assistant reads it — with its links and codes.
    static func entryJSON(_ e: SessionLogEntry, _ iso: ISO8601DateFormatter) -> [String: Any] {
        var o: [String: Any] = ["token": e.token, "at": iso.string(from: e.at), "kind": e.kind.rawValue, "line": e.line]
        if let w = e.who { o["who"] = w.rawValue }
        if let t = e.tool { o["tool"] = t }
        if let x = e.outcome { o["outcome"] = x }
        if let w = e.why { o["why"] = w }
        if let c = e.call { o["call"] = c.uuidString }
        if let p = e.proposal { o["proposal"] = p.uuidString }
        if let t = e.tag { o["tag"] = t }
        if let r = e.retry { o["retry"] = r }
        return o
    }

    /// What a decision's rule or a failure's tag means, in a sentence.
    static func meaning(of tag: String) -> String {
        let parts = tag.split(separator: ":", maxSplits: 1).map(String.init)
        let kind = parts.count > 1 ? ChangeKind(rawValue: parts[1])?.title ?? parts[1] : ""
        switch parts.first ?? "" {
        case "allowed": return parts.count > 1 && parts[1] == "development"
            ? "Applied without asking: a development build run with VERBINAL_MCP_AUTOAPPROVE."
            : "Applied at once: the person allows “\(kind)” without asking."
        case "held": return "Waited in Pending: the person set “\(kind)” to Ask me (or it always asks)."
        case "approved": return "The person applied it from Pending."
        case "rejected": return "The person rejected it in Pending; asking again the same way will not help."
        case "withdrawn": return "Taken back before the person answered."
        case "refused": return "Refused: there was no allowed session — call start_session."
        case "stopped": return parts.count > 1 && parts[1] == "whyRequired"
            ? "Stopped: a change needs a `why` — call again with one." : "Stopped before reaching the person: its arguments were invalid."
        default: return "The call failed: \(tag)."
        }
    }

    /// `delete_session_logs` — the person's record, removed only through permissions; never an open session's.
    private func deleteLogs(_ frame: Data, session: UUID) -> Data? {
        let obj = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any]
        let args = (obj?["params"] as? [String: Any])?["arguments"] as? [String: Any] ?? [:]
        let isOpen: (UUID) -> Bool = { [approvals] in approvals.approval(for: $0) != nil }
        let asked: [UUID] = (args["allClosed"] as? Bool == true) ? log.list().map(\.id)
            : ((args["sessions"] as? [Any]) ?? []).compactMap { ($0 as? String).flatMap(UUID.init(uuidString:)) }
        guard !asked.isEmpty else { return toolError(obj?["id"], "nothingToDelete — pass `sessions` (ids from list_session_logs) or `allClosed: true`.") }
        let gone = log.delete(asked, isOpen: isOpen)
        let kept = asked.filter { !gone.contains($0) && isOpen($0) }
        let text = "deleted \(gone.count) session log(s)" + (kept.isEmpty ? "" : "; kept \(kept.count) of open sessions (never deleted)")
        return reply(obj?["id"], ["content": [["type": "text", "text": text]], "isError": false])
    }

    /// `undo_last_change`: the session's last applied change, taken back — only if nothing changed since (the person's
    /// later work is never discarded), and never the person's own change.
    private func undoLast(_ frame: Data, session: UUID) -> Data? {
        let id = ((try? JSONSerialization.jsonObject(with: frame)) as? [String: Any])?["id"]
        guard var steps = undoSteps[session], let step = steps.last else {
            return toolError(id, "nothingToUndo — no change of yours to undo in this session.")
        }
        if let reason = step.notUndoable {
            return toolError(id, "notUndoable — your last change (\(step.tool)) \(reason); nothing was undone.")
        }
        guard let work, let before = step.before, let after = step.after, work.authoredState == after else {
            return toolError(id, "changedSince — the work changed after your last change (\(step.tool)), by the person or another change, so undoing it would discard that. Ask the person.")
        }
        work.restoreAuthored(before)
        work.forgetHistoryStep(after: after)
        work.madeBy = step.madeByBefore
        steps.removeLast()
        undoSteps[session] = steps
        return reply(id, ["content": [["type": "text", "text": "undid \(step.summary)"]], "isError": false])
    }

    /// describe_app over a connection: the overview (or one area), then this build, the caller's session and
    /// connection, and what it may change without asking — Verbinal's describe_app `connection` / `sessionEndsAfterIdle`.
    private func describeApp(_ id: Any?, _ args: [String: Any], connection: UUID, session: UUID, frame: Data) -> Data? {
        guard args["app"] == nil, let base = handle(frame),
              let obj = (try? JSONSerialization.jsonObject(with: base)) as? [String: Any],
              let result = obj["result"] as? [String: Any], result["isError"] as? Bool != true,
              let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String else { return handle(frame) }
        let version = AppInfo.current
        let others = OtherCopies.now().map { "Other copies running here: " + $0.map { "pid \($0.pid)\($0.since.map { " since " + $0 } ?? "") (\($0.path))" }.joined(separator: "; ") + " — a bridge may reach one of them instead of this one." }
        var lines = ["", "This Verbinal Code: \(version.display)\(version.commit.map { ", built from commit \($0)" } ?? "") — \(tools.count) tools in \(VerbinalTools.areas.count) areas (list_apps)."]
        if let approval = approvals.approval(for: session) {
            lines.append("Your session: \(session.uuidString), allowed \(ISO8601DateFormatter().string(from: approval.allowedAt)); it ends after \(SessionApprovals.idleText(approvals.idleMinutes)) without calls. The person's instructions: \(approval.instructions.isEmpty ? "(none)" : approval.instructions)")
        } else {
            lines.append("Your session: none yet — call start_session. A session ends after \(SessionApprovals.idleText(approvals.idleMinutes)) without calls.")
        }
        if let c = agents.connection(connection) {
            var you = "Your connection: \(c.client ?? "an unnamed client")\(c.protocolVersion.map { ", MCP \($0)" } ?? ""), \(c.calls) calls"
            if let r = c.relay { you += "; bridge pid \(r.pid), launched by \(r.parentName ?? "pid \(r.parentPID)"), from Verbinal Code \(r.version)" }
            lines.append(you + ".")
        }
        let kinds = ChangeKind.allCases.filter(\.isSettable).map { "\($0.title): \(permissions.allows($0) ? "applies at once" : "waits for the person")" }
        lines.append("Changes (each takes a `why`) — " + kinds.joined(separator: "; ") + "; what every assistant is told always waits.")
        if let others { lines.append(others) }
        let rules = guide.standingRules.map { $0 + "\n\n" } ?? ""   // the person's standing rules come first
        return reply(id, ["content": [["type": "text", "text": rules + text + "\n" + lines.joined(separator: "\n")]], "isError": false])
    }

    /// list_apps, search_tools, man — and describe_app with `app`. Nil for every other tool.
    private func toolMap(_ name: String, _ args: [String: Any]) -> (text: String, isError: Bool)? {
        func json(_ o: Any) -> String {
            (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }
        func firstLine(_ t: VerbinalTool) -> String { String(t.description.split(separator: "\n").first ?? "").prefix(200).description }
        switch name {
        case "list_apps":
            return (json(["areas": VerbinalTools.areas.map { a in
                ["app": a.key, "title": a.title, "covers": a.summary, "tools": tools.filter { $0.area == a.key }.count] as [String: Any]
            }]), false)
        case "describe_app":
            guard let key = args["app"] as? String else { return nil }
            guard let area = VerbinalTools.areas.first(where: { $0.key == key }) else {
                return ("unknownApp — no area “\(key)”; list_apps lists them: \(VerbinalTools.areas.map(\.key).joined(separator: ", ")).", true)
            }
            let inArea = tools.filter { $0.area == key }.map { t -> [String: Any] in
                ["tool": t.name, "does": firstLine(t), "class": ToolClass.of(t.name)?.title ?? "?"]
            }
            return (json(["app": key, "title": area.title, "covers": area.summary, "tools": inArea]), false)
        case "search_tools":
            let words = (args["query"] as? String ?? "").lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            guard !words.isEmpty else { return ("emptyQuery — say what you want to do, in a few words.", true) }
            // Ranked by how many of the words a tool matches (its name counts double), best first — so "fly camera
            // node" still finds reveal_node, whose description says "flies".
            let scored = tools.compactMap { t -> (VerbinalTool, Int)? in
                let name = t.name.replacingOccurrences(of: "_", with: " ").lowercased(), text = t.description.lowercased()
                let stems = words.map { $0.count > 4 ? String($0.prefix($0.count - 1)) : String($0) }
                let score = stems.reduce(0) { $0 + (name.contains($1) ? 2 : 0) + (text.contains($1) ? 1 : 0) }
                return score > 0 ? (t, score) : nil
            }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.name < $1.0.name }
            return (json(["matches": scored.prefix(15).map { ["tool": $0.0.name, "app": $0.0.area, "does": firstLine($0.0), "score": $0.1] },
                          "of": scored.count]), false)
        case "man":
            guard let t = byName[args["tool"] as? String ?? ""] else {
                return ("unknownTool — no tool named “\(args["tool"] as? String ?? "")”; search_tools finds one by what it does.", true)
            }
            let toolClass = ToolClass.of(t.name)
            let now: String = switch toolClass {
            case .change(let kind)?:
                permissions.allows(kind) ? "applies at once (the person allows “\(kind.title)”)" : "waits for the person in Pending (\(kind.heldBecause))"
            default: "applies at once"
            }
            let listed = Self.listing(t)
            return (json(["tool": t.name, "app": t.area, "class": toolClass?.title ?? "?", "now": now,
                          "description": listed["description"] ?? "", "inputSchema": listed["inputSchema"] ?? [:]]), false)
        default:
            return nil
        }
    }

    /// What went wrong in a reply, for the session log: a protocol error's message, or a tool error's text.
    static func failure(in response: Data?) -> String? {
        guard let response, let obj = (try? JSONSerialization.jsonObject(with: response)) as? [String: Any] else { return nil }
        if let error = obj["error"] as? [String: Any] { return error["message"] as? String ?? "error" }
        guard let result = obj["result"] as? [String: Any], result["isError"] as? Bool == true else { return nil }
        return (result["content"] as? [[String: Any]])?.first?["text"] as? String ?? "error"
    }

    /// `get_session_log` (the caller's own) and `list_session_logs`.
    private func sessionLogTool(_ name: String, _ id: Any?, _ args: [String: Any], session: UUID) -> Data? {
        if let schema = byName[name]?.inputSchema, let problem = Self.invalidArgument(args, schema: schema) {
            return errorReply(id, -32602, "Invalid params for \(name): \(problem)")
        }
        let iso = ISO8601DateFormatter()
        var out: [String: Any]
        func proposalJSON(_ p: ProposalQueue.Proposal) -> [String: Any] {
            var o: [String: Any] = ["proposal": p.id.uuidString, "tool": p.tool, "kind": p.kind.title, "heldBecause": p.kind.heldBecause, "summary": p.summary,
                                    "why": p.why, "state": p.state.rawValue, "at": iso.string(from: p.at), "yours": p.session == session]
            if let d = p.decidedAt { o["decidedAt"] = iso.string(from: d) }
            if let r = p.result { o["result"] = r }
            return o
        }
        switch name {
        case "list_proposals":
            out = ["pending": proposals.pending.filter { $0.session == session }.map(proposalJSON),
                   "recent": proposals.recent.filter { $0.session == session }.prefix(20).map(proposalJSON)]
        case "get_proposal", "withdraw_proposal":
            guard let raw = args["proposal"] as? String, let pid = UUID(uuidString: raw),
                  let p = proposals.proposal(pid), p.session == session else {
                return toolError(id, "noProposal — no proposal of yours with that id (list_proposals lists them).")
            }
            if name == "withdraw_proposal" {
                guard proposals.withdraw(pid, by: session) else {
                    return toolError(id, "notPending — it is \(p.state.rawValue) already; nothing to withdraw.")
                }
                out = proposalJSON(proposals.proposal(pid) ?? p)
            } else {
                out = proposalJSON(p)
            }
        case "get_session_log":
            guard let (header, entries) = log.read(session) else { return toolError(id, "noLog — this session has no log yet.") }
            let since = (args["since"] as? NSNumber)?.intValue ?? Int(args["since"] as? String ?? "") ?? 0
            let filter = SessionLogFilter(only: args["only"] as? String, who: args["who"] as? String, about: args["about"] as? String,
                                          text: args["text"] as? String,
                                          from: (args["from"] as? String).flatMap(iso.date(from:)), to: (args["to"] as? String).flatMap(iso.date(from:)))
            let shown = entries.filter { $0.token > since && filter.keeps($0) }
            out = ["session": session.uuidString, "agent": header.agent, "instructions": header.instructions,
                   "now": entries.last?.token ?? 0, "shown": min(shown.count, 500), "of": shown.count,
                   "entries": shown.suffix(500).map { Self.entryJSON($0, iso) }]
        case "list_events":
            let since = Int(args["since_token"] as? String ?? "") ?? (args["since_token"] as? NSNumber)?.intValue ?? 0
            let (events, expired) = eventLog.since(since)
            out = ["events": events.map { e -> [String: Any] in
                       var o: [String: Any] = ["token": String(e.token), "occurredAtISO": iso.string(from: e.at), "kind": e.kind]
                       for (k, v) in e.fields { o[k] = v }
                       return o
                   },
                   "nextToken": String(eventLog.currentToken), "expired": expired]
        case "explain_log_entry":
            guard let (_, entries) = log.read(session) else { return toolError(id, "noLog — this session has no log yet.") }
            let token = (args["token"] as? NSNumber)?.intValue ?? Int(args["token"] as? String ?? "") ?? -1
            guard let entry = entries.first(where: { $0.token == token }) else {
                return toolError(id, "noEntry — no entry \(token) in your session's log (get_session_log lists them).")
            }
            let related = entries.filter { e in
                e.token != token && ((entry.call != nil && e.call == entry.call) || (entry.proposal != nil && e.proposal == entry.proposal))
            }
            var o = Self.entryJSON(entry, iso)
            if let tag = entry.tag { o["meaning"] = Self.meaning(of: tag) }
            o["causes"] = related.filter { $0.token < token }.map { Self.entryJSON($0, iso) }
            o["effects"] = related.filter { $0.token > token }.map { Self.entryJSON($0, iso) }
            out = o
        case "export_session_log":
            let format = (args["format"] as? String) == "jsonl" ? SessionLogStore.ExportFormat.jsonLines : .text
            guard let data = log.export(session, as: format) else { return toolError(id, "noLog — this session has no log yet.") }
            let dir = AppContainer.writableBase.appendingPathComponent("Exports", isDirectory: true)
            let file = dir.appendingPathComponent("session-\(session.uuidString.prefix(8)).\(format == .text ? "txt" : "jsonl")")
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
            } catch { return toolError(id, "exportFailed — \(error.localizedDescription)") }
            out = ["path": file.path, "bytes": data.count, "format": format == .text ? "text" : "jsonl"]
        default:   // list_session_logs
            out = ["logs": log.list().prefix(100).map { s -> [String: Any] in
                var o: [String: Any] = ["session": s.id.uuidString, "agent": s.header.agent, "client": s.header.client,
                                        "opened": iso.string(from: s.header.opened), "last": iso.string(from: s.last),
                                        "calls": s.calls, "changes": s.changes, "failures": s.failures,
                                        "open": approvals.approval(for: s.id) != nil, "yours": s.id == session]
                if let p = s.header.purpose { o["purpose"] = p }
                if let e = s.ended { o["ended"] = e }
                return o
            }]
        }
        let text = (try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return reply(id, ["content": [["type": "text", "text": text]], "isError": false])
    }

    /// A call that waits for the person (`start_session`).
    nonisolated static func waitsForThePerson(_ frame: Data) -> Bool {
        guard let obj = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any],
              obj["method"] as? String == "tools/call",
              let name = (obj["params"] as? [String: Any])?["name"] as? String else { return false }
        return name == "start_session" || ToolClass.of(name)?.proposesChange == true   // a change may wait in Pending
    }

    /// The connection's session — assigned at its bridge's introduction, or now for a client without a bridge.
    private func session(of connection: UUID) -> UUID {
        if let s = agents.connection(connection)?.session { return s }
        let s = UUID()
        agents.assignSession(connection, s)
        return s
    }

    /// `start_session`: the person allows the session — with instructions — or declines; the call waits for them.
    private func startSession(_ id: Any?, _ args: [String: Any], connection: UUID, session: UUID) async -> Data? {
        if let schema = byName["start_session"]?.inputSchema {
            if let missing = Self.missingRequired(args, schema: schema) {
                return errorReply(id, -32602, "Invalid params for start_session: missing required `\(missing)`")
            }
            if let problem = Self.invalidArgument(args, schema: schema) {
                return errorReply(id, -32602, "Invalid params for start_session: \(problem)")
            }
        }
        func clip(_ value: Any?, _ max: Int) -> String? {
            guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return String(text.prefix(max))
        }
        let c = agents.connection(connection)
        let request = SessionApprovals.Request(
            id: session, client: c?.client ?? "an unnamed client", mcpVersion: c?.protocolVersion,
            agent: clip(args["agent"], 80) ?? "an unnamed assistant", model: clip(args["model"], 80),
            purpose: clip(args["purpose"], 300), askedAt: Date())
        let already = approvals.approval(for: session) != nil
        switch await approvals.ask(request, relay: c?.relayFingerprint) {
        case .allowed(let approval):
            var out: [String: Any] = [
                "session": session.uuidString, "alreadyStarted": already, "instructions": approval.instructions,
                "allowedAt": ISO8601DateFormatter().string(from: approval.allowedAt),
                "sessionEndsAfterIdle": SessionApprovals.idleText(approvals.idleMinutes),
                "log": "get_session_log reads every entry of this session."]
            if already {
                out["note"] = "Your session was already started and allowed: there is no need to call start_session again. When Verbinal Code restarts, your session continues while your client keeps the same `mcp` process."
            } else if approval.automatic {
                out["note"] = "Allowed without asking: a development build run with VERBINAL_MCP_AUTOAPPROVE=1."
            }
            let text = (try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return reply(id, ["content": [["type": "text", "text": text]], "isError": false])
        case .declined:
            return toolError(id, "sessionDeclined — the person declined this session. Ask them in the conversation before trying again.")
        case .abandoned:
            return toolError(id, "sessionRequired — the request was withdrawn before the person answered. \(AgentSession.instructions)")
        }
    }

    /// A tool-level failure the assistant reads (not a protocol error).
    private func toolError(_ id: Any?, _ text: String) -> Data? {
        reply(id, ["content": [["type": "text", "text": text]], "isError": true])
    }

    /// Pure request→response (testable). Returns nil for notifications.
    func handle(_ frame: Data) -> Data? {
        guard let obj = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any] else { return nil }
        let id = obj["id"]
        guard let method = obj["method"] as? String else {
            // A JSON object carrying an id but no string `method` is an invalid request — reply -32600 so the
            // client fails fast instead of hanging. A bare object with no id is treated as a notification.
            return id == nil ? nil : errorReply(id, -32600, "Invalid Request: missing 'method'")
        }
        let params = obj["params"] as? [String: Any] ?? [:]
        switch method {
        case "server/discover":   // the modern stand-in for the handshake
            return reply(id, MCPProtocol.discover(instructions: AgentSession.instructions + "\n\n" + Self.instructions))
        case "initialize":
            var serverInfo: [String: Any] = ["name": "verbinal-code", "version": "0.1"]
            serverInfo.merge(MCPServerIdentity.dict()) { a, _ in a }   // + pid / build / buildStamp (instance identity)
            return reply(id, ["protocolVersion": MCPProtocol.negotiated(params["protocolVersion"] as? String),
                              "serverInfo": serverInfo,
                              "instructions": AgentSession.instructions + "\n\n" + (guide.standingRules.map { $0 + "\n\n" } ?? "") + Self.instructions,
                              "capabilities": ["tools": ["listChanged": true]]])   // the bridge reports a change after the app restarts
        case "notifications/initialized", "initialized": return nil
        case "ping": return reply(id, [:])
        case "tools/list":   // as the person describes them (the AI Guide), and their guides as tools of their own
            return reply(id, ["tools": tools.map { Self.listing($0, description: guide.overrides[$0.name]) } + guide.guides.map(Self.listing)])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            guard let tool = byName[name] else {
                if let g = guide.guide(named: name) {   // the person's guide: its standing instructions
                    return reply(id, ["content": [["type": "text", "text": g.callPayload]], "isError": false])
                }
                return errorReply(id, -32602, "Unknown tool: \(name)")
            }

            let args = params["arguments"] as? [String: Any] ?? [:]
            if let missing = Self.missingRequired(args, schema: tool.inputSchema) {
                return errorReply(id, -32602, "Invalid params for \(name): missing required `\(missing)`")
            }
            if let problem = Self.invalidArgument(args, schema: tool.inputSchema) {
                return errorReply(id, -32602, "Invalid params for \(name): \(problem)")
            }
            if let mapped = toolMap(name, args) {          // the tool map: answered from the tools themselves
                return reply(id, ["content": [["type": "text", "text": mapped.text]], "isError": mapped.isError])
            }
            if let rich = tool.rich {                       // image/binary tools (e.g. capture_scene)
                let r = rich(args)
                return reply(id, ["content": r.content, "isError": r.isError])
            }
            // A tool that could not do what was asked says so with `fail(_:)` (ToolOutcome): an error the assistant reads.
            let text = tool.invoke(args)
            return reply(id, ["content": [["type": "text", "text": ToolOutcome.message(text)]], "isError": ToolOutcome.isFailure(text)])
        default: return id == nil ? nil : errorReply(id, -32601, "Method not found: \(method)")   // a notification gets no reply
        }
    }

    /// `handle`, for a call that may wait on the screen: a live tool (the UI pointer) is awaited; anything else is
    /// `handle` itself.
    func dispatch(_ frame: Data) async -> Data? {
        guard let obj = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any], obj["method"] as? String == "tools/call",
              let params = obj["params"] as? [String: Any], let tool = byName[params["name"] as? String ?? ""],
              tool.live != nil || tool.liveRich != nil
        else { return handle(frame) }
        let args = params["arguments"] as? [String: Any] ?? [:]
        if Self.missingRequired(args, schema: tool.inputSchema) != nil || Self.invalidArgument(args, schema: tool.inputSchema) != nil {
            return handle(frame)   // its own words for a bad call
        }
        if let liveRich = tool.liveRich {
            let r = await liveRich(args)
            return reply(obj["id"], ["content": r.content, "isError": r.isError])
        }
        guard let live = tool.live else { return handle(frame) }
        let text = await live(args)
        return reply(obj["id"], ["content": [["type": "text", "text": ToolOutcome.message(text)]], "isError": ToolOutcome.isFailure(text)])
    }

    /// A tool as `tools/list` shows it. A change also takes `why` (required) and says what happens to it.
    /// One of the person's guides, as tools/list shows it: a read-only tool answering their instructions.
    static func listing(_ g: AIGuideEntry) -> [String: Any] {
        ["name": g.name, "description": "[The person's guide — read-only; call it for their instructions] " + g.description,
         "inputSchema": ["type": "object", "properties": [String: Any]()]]
    }

    static func listing(_ tool: VerbinalTool, description override: String? = nil) -> [String: Any] {
        let description = override ?? tool.description
        guard let toolClass = ToolClass.of(tool.name), toolClass.proposesChange else {
            return ["name": tool.name, "description": description, "inputSchema": tool.inputSchema]
        }
        var schema = tool.inputSchema
        var props = schema["properties"] as? [String: Any] ?? [:]
        props["why"] = ["type": "string", "description": "why you make this change, in one sentence — the person sees it, and your session's log keeps it"]
        schema["properties"] = props
        schema["required"] = ((schema["required"] as? [String]) ?? []) + ["why"]
        let kind = toolClass.kind ?? .layout
        let rule = kind.isSettable
            ? " [A change — \(kind.title)\(kind.isDestructive ? ", which removes, replaces or stops" : ""): applies at once if the person allows this kind, otherwise waits for them in Pending. Needs `why`.]"
            : " [A change — \(kind.title): always waits for the person. Needs `why`.]"
        return ["name": tool.name, "description": description + rule, "inputSchema": schema]
    }

    private func reply(_ id: Any?, _ result: [String: Any]) -> Data? {
        var o: [String: Any] = ["jsonrpc": "2.0", "result": result]; o["id"] = id ?? NSNull()
        return try? JSONSerialization.data(withJSONObject: o)
    }
    private func errorReply(_ id: Any?, _ code: Int, _ msg: String) -> Data? {
        var o: [String: Any] = ["jsonrpc": "2.0", "error": ["code": code, "message": msg]]; o["id"] = id ?? NSNull()
        return try? JSONSerialization.data(withJSONObject: o)
    }

    /// First declared-`required` param that the call omits (→ -32602), or nil. A param is required when the
    /// tool's invoke closure has NO meaningful `??` default for it (an empty-string sentinel like
    /// `a["node"] as? String ?? ""` still counts as required — the empty value is a failure, not a default);
    /// `VerbinalTools` lists these via `obj(_:required:)`. An explicit null counts as omitted, mirroring
    /// `invalidArgument` and the tools' own coercion, so a `{"x": null}` can't sneak past as "present".
    /// Tools with a meaningful default (e.g. `?? 200`, `?? "function"`, `?? true`) declare no `required` and
    /// keep working when the arg is omitted — this never over-restricts them.
    static func missingRequired(_ args: [String: Any], schema: [String: Any]) -> String? {
        guard let required = schema["required"] as? [String] else { return nil }
        for key in required where (args[key] == nil || args[key] is NSNull) { return key }
        return nil
    }

    /// Validates each PRESENT argument against the schema, returning a message for the first problem
    /// (→ -32602) or nil. Two checks:
    ///   • UNKNOWN KEY → rejected, naming the valid params. A misnamed arg on an all-optional tool used
    ///     to be silently DROPPED — `camera_orbit {"azimuthDeg": 15}` returned "ok" and did nothing, so
    ///     the calling agent believed it had acted. With 122 tools, silent no-ops poison agent loops;
    ///     failing loudly here fixes every tool at once.
    ///   • TYPE mismatch → rejected, as lenient as the tools' own coercion (a numeric string counts as a
    ///     number; an explicit null is treated as absent), so a correct call is never rejected.
    /// Missing required args are enforced separately by `missingRequired`.
    static func invalidArgument(_ args: [String: Any], schema: [String: Any]) -> String? {
        let props = schema["properties"] as? [String: Any] ?? [:]
        for (key, value) in args.sorted(by: { $0.key < $1.key }) {
            guard let spec = props[key] as? [String: Any] else {
                let valid = props.keys.sorted().joined(separator: ", ")
                return valid.isEmpty ? "unknown argument `\(key)` — this tool takes no arguments"
                                     : "unknown argument `\(key)` — valid: \(valid)"
            }
            if value is NSNull { continue }                                  // explicit null == omitted
            // A type, or a list of them ("a string or an array of strings" — QA3-07): a list used to skip the check.
            let types = (spec["type"] as? String).map { [$0] } ?? (spec["type"] as? [String]) ?? []
            guard !types.isEmpty else { continue }
            let expects = types.count == 1 ? types[0] : types.dropLast().joined(separator: ", ") + " or " + types.last!
            guard types.contains(where: { argTypeMatches(value, $0) }) else { return "`\(key)` expects \(expects)" }
            // An array's items, when the schema says what they are.
            if let items = value as? [Any], let itemType = (spec["items"] as? [String: Any])?["type"] as? String,
               let bad = items.firstIndex(where: { !($0 is NSNull) && !argTypeMatches($0, itemType) }) {
                return "`\(key)[\(bad)]` expects \(itemType)"
            }
        }
        return nil
    }
    private static func argTypeMatches(_ v: Any, _ type: String) -> Bool {
        switch type {
        case "string":            return v is String
        case "number", "integer":
            if v is Int || v is Double { return true }                       // JSON number
            if let s = v as? String { return Double(s) != nil }              // tools accept numeric strings
            return false
        case "boolean":           return v is Bool
        case "array":             return v is [Any]
        case "object":            return v is [String: Any]
        default:                  return true                                // unknown schema type: don't block
        }
    }
}

/// Owns the unix-socket server + sidecar; serves each connection concurrently. Started from AppDelegate.
@MainActor
final class MCPServerService {
    private var server: SocketServer?
    private var loopTask: Task<Void, Never>?
    private let mcpServer: MCPServer
    private var hostDir: URL?                       // the dir we bound the socket + sidecar in
    private(set) var isRunning = false
    private(set) var socketPath: String?
    private(set) var lastError: String?

    /// The bridge's trace (`VERBINAL_MCP_TRACE=1`) goes to the client's log, beside its `[mcp]` lines.
    nonisolated static let traceToStandardError: @Sendable (String) -> Void = { line in
        FileHandle.standardError.write(Data("[mcp trace] \(line)\n".utf8))
    }

    init(tools: [VerbinalTool]) { mcpServer = MCPServer(tools: tools) }
    /// The model whose authored work assistant changes are tracked against (made-by stamps, undo).
    func attach(work: AuthoredWork) { mcpServer.work = work }
    /// Where Follow agent activity goes when an assistant's change makes something.
    func attach(follower: @escaping ([String]) -> Void) { mcpServer.follower = follower }

    /// Bind the socket in the first writable host dir (App Group container → Application Support → temp).
    /// An unentitled build can get a non-nil but unwritable App Group path, so we must try the next dir
    /// rather than give up — and we surface the collected errors instead of failing silently.
    func start() {
        guard !isRunning else { return }
        // Sockets left by runs that ended without cleaning up (a crash, a kill) — only those whose process is gone.
        for stale in MCPDiagnostics.leftoverSockets(current: nil) { try? FileManager.default.removeItem(atPath: stale) }
        var errors: [String] = []
        for dir in MCPSidecar.hostCandidates() {
            do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
            catch { errors.append("\(dir.lastPathComponent): mkdir — \(error.localizedDescription)"); continue }
            guard let path = MCPSidecar.socketPath(in: dir) else { errors.append("\(dir.lastPathComponent): path too long"); continue }
            let server = SocketServer(socketPath: path)
            do { try server.start() }
            catch { errors.append("\(dir.lastPathComponent): \(error.localizedDescription)"); continue }

            MCPSidecar.write(socketPath: path, inDir: dir)   // advertise in the dir that worked
            self.server = server; self.socketPath = path; self.hostDir = dir
            self.isRunning = true; self.lastError = nil
            let s = mcpServer
            loopTask = Task {
                for await transport in server.connections {
                    Task { await s.serve(on: transport) }   // concurrent: clients hold idle connections
                }
            }
            FileHandle.standardError.write(Data("[mcp] listening at \(path)\n".utf8))
            return
        }
        isRunning = false; socketPath = nil
        lastError = "couldn't bind a socket — tried: \(errors.joined(separator: "; "))"
        FileHandle.standardError.write(Data("[mcp] server start failed — \(lastError ?? "")\n".utf8))
    }
    func stop() {
        // Every connected assistant's bridge is told why and ends — no silent reconnect after the person turned agents off.
        let agents = mcpServer.agents
        mcpServer.approvals.endAll(why: .agentsTurnedOff)
        Task { await agents.closeAll(reason: "The person turned off AI agents in Verbinal Code.") }
        loopTask?.cancel(); loopTask = nil
        server?.stop(); server = nil
        if let dir = hostDir { try? FileManager.default.removeItem(at: dir.appendingPathComponent(MCPSidecar.fileName)) }
        else { MCPSidecar.clear() }
        hostDir = nil; isRunning = false; socketPath = nil
    }

    /// Loopback self-test: dial our own socket and round-trip `initialize`.
    func selfTest() async -> String {
        guard let path = socketPath else { return "Server is not running." }
        let client = SocketTransport.client(socketPath: path)
        do {
            try await client.start()
            let req = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                                                  "params": ["protocolVersion": "2024-11-05"]])
            try await client.send(req)
            for try await frame in client.incoming {
                await client.close()
                if let o = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any],
                   let r = o["result"] as? [String: Any], let info = r["serverInfo"] as? [String: Any] {
                    return "OK — reached \(info["name"] ?? "?")"
                }
                return "Unexpected reply."
            }
            return "No reply."
        } catch { return "Failed: \(error.localizedDescription)" }
    }
}

/// The `VerbinalCode mcp` entry: splice the client's stdio (ndjson) to the running app's socket
/// (Content-Length). Never returns.
enum MCPStdioBridge {
    static func runAndExit() -> Never {
        let sema = DispatchSemaphore(value: 0)
        Task { await run(); sema.signal() }
        sema.wait()
        exit(0)
    }

    /// What an assistant reads while the app can't be reached: what to open, and that nothing needs reconnecting.
    static let notRunningMessage = "Verbinal Code is not running, or its AI-agent connection is off. Ask the person to open Verbinal Code and turn on Settings ▸ AI Agent ▸ Allow external AI agents. This connection resumes by itself — there is no need to reconnect."

    /// Where the tool list the app gave last is kept: the socket's host places, in the same order.
    static var manifestURLs: [URL] { MCPSidecar.hostCandidates().map { $0.appendingPathComponent("mcp-tools.json") } }

    private static func run() async {
        let stdio = StdioTransport()
        let identity = RelayIdentity.current()
        let configuration = ResilientBridge.Configuration(
            serverVersion: identity.version, notRunningMessage: notRunningMessage,
            instructions: AgentSession.instructions, identity: identity)
        var warned = false
        let bridge = ResilientBridge(
            client: stdio,
            connect: { await connectOnce() },
            manifest: .init(urls: manifestURLs), configuration: configuration,
            log: { line in
                FileHandle.standardError.write(Data("[mcp] \(line)\n".utf8))
            },
            trace: ProcessInfo.processInfo.environment["VERBINAL_MCP_TRACE"] == "1" ? MCPServerService.traceToStandardError : nil)
        // The app may be mid-launch; the bridge looks again by itself. Say once, in the client's log, what to open.
        Task {
            try? await Task.sleep(for: .seconds(4))
            if !warned, MCPSidecar.read() == nil { warned = true; FileHandle.standardError.write(Data(noServerHint().utf8)) }
        }
        await bridge.run()
    }

    /// One attempt to reach the running app's socket; nil when it isn't there (not running, agents off, stale socket).
    private static func connectOnce() async -> SocketTransport? {
        guard let path = MCPSidecar.read() else { return nil }
        let socket = SocketTransport.client(socketPath: path)
        return (try? await socket.start()) != nil ? socket : nil
    }

    /// Actionable stderr hint (surfaces in the MCP client's logs) for the common failure: this bridge
    /// only relays to the *running* Verbinal Code app with MCP enabled — it isn't a standalone server.
    private static func noServerHint() -> String {
        let probed = MCPSidecar.candidateDirectories()
            .map { "  - " + $0.appendingPathComponent(MCPSidecar.fileName).path }
            .joined(separator: "\n")
        return """
        [mcp] No running Verbinal Code MCP server found. This bridge relays to the Verbinal Code app — it \
        must be running with MCP turned on:
          1. Launch Verbinal Code.
          2. Settings (⌘,) → enable “Allow external AI agents”  (or launch it with VERBINAL_MCP=1).
        Then reconnect this server in your MCP client. Looked for the socket sidecar in:
        \(probed)

        """
    }
}

/// K6: the app's events go to every open session's log; a load or an adopted file is the app's change, not the person's.
extension MCPServer: AppEventListener {
    func appEvent(_ event: AppEvents.Event) {
        for s in approvals.active { log.app(s.session, event.line, tag: event.tag, who: event.who) }
        eventLog.append(event.tag, ["line": event.line, "who": event.who.rawValue])
    }
    func workWillChangeByApp() { noticePersonChanges() }
    func workDidChangeByApp() { absorbWork() }
}

/// get_session_log's filters (Verbinal's `only`, `who`, `about`, `text`, `from`, `to`) — one place the person's view and
/// the assistant's tool both use.
struct SessionLogFilter {
    var only: String? = nil
    var who: String? = nil
    var about: String? = nil
    var text: String? = nil
    var from: Date? = nil
    var to: Date? = nil

    func keeps(_ e: SessionLogEntry) -> Bool {
        switch only ?? "all" {
        case "changes": guard e.kind == .change else { return false }
        case "decisions": guard e.kind == .decision || e.kind == .proposal else { return false }
        case "failures": guard e.isFailure else { return false }
        case "calls": guard e.kind == .call else { return false }
        default: break
        }
        if let who, e.who?.rawValue != who { return false }
        if let about, e.tool != about { return false }
        if let text, !text.isEmpty, !e.line.localizedCaseInsensitiveContains(text), !(e.why ?? "").localizedCaseInsensitiveContains(text) { return false }
        if let from, e.at < from { return false }
        if let to, e.at > to { return false }
        return true
    }
}
