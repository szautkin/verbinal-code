import Foundation
import os

/// The person's say over assistant sessions: an assistant asks with `start_session`, the person allows it — with
/// instructions for the session — or declines, and until then the assistant's tools do not work. The one owner of
/// who is allowed, and on what terms. Ported from Verbinal (canfar-mac, Verbinal/AgentSession/Services/
/// SessionApprovals.swift — MPL-2.0, same author); plan: dev_info/agent-transparency-plan.md, A2.
///
/// A session is its bridge's: the bridge an assistant launched keeps its session across Verbinal Code's restarts
/// (its secret's fingerprint is the key), so the person is not asked again for an assistant they allowed. An allowed
/// session ends after the idle time the person sets, when they end it or close its connection, or when they turn
/// external AI agents off; the same assistant can then ask again.
@MainActor
final class SessionApprovals: ObservableObject {
    static let shared = SessionApprovals(file: SessionApprovals.productionFile,
                                         autoApprove: SessionApprovals.developmentAutoApprove)

    /// An assistant asking to start a session.
    struct Request: Identifiable, Equatable, Codable, Sendable {
        /// The session.
        let id: UUID
        /// As the connection names the client: "claude-ai 0.1.0".
        let client: String
        let mcpVersion: String?
        /// As the assistant presents itself — its own words, unchecked.
        let agent: String
        let model: String?
        let purpose: String?
        let askedAt: Date
    }

    /// A session the person allowed.
    struct Approval: Equatable, Codable, Sendable {
        let request: Request
        /// The person's instructions for the session, word for word.
        let instructions: String
        let allowedAt: Date
        /// True when no person was asked: a development build's harness (`VERBINAL_MCP_AUTOAPPROVE`).
        var automatic = false
    }

    enum Decision: Equatable, Sendable {
        case allowed(Approval)
        case declined
        /// The assistant stopped waiting (its connection closed) before the person answered.
        case abandoned
    }

    /// Why an allowed session ended.
    enum Ending: String, Codable, Sendable {
        case idle, byPerson, agentsTurnedOff, closedByPerson

        /// What the assistant is told on its next call.
        func sentence(idleMinutes: Int) -> String {
            switch self {
            case .idle: "Your session ended after \(SessionApprovals.idleText(idleMinutes)) without calls."
            case .byPerson: "The person ended your session."
            case .agentsTurnedOff: "The person turned off AI agents in Verbinal Code, which ended your session."
            case .closedByPerson: "The person closed your connection, which ended your session."
            }
        }
    }

    /// A bridge's session, kept across launches.
    struct Kept: Codable, Equatable, Sendable {
        let session: UUID
        /// The bridge's fingerprint (`AgentSession.relayFingerprint`), never its secret.
        var relay: String?
        var approval: Approval?
        var lastUsed: Date
        var ended: Ending?
        var endedAt: Date?
    }

    /// Where a session stands for a call.
    enum State: Equatable {
        case active(Approval)
        /// No session: never asked, declined, or ended — with what to tell the assistant.
        case none(why: String)
    }

    /// Asking now, oldest first: the window shows the first.
    @Published private(set) var asking: [Request] = []
    /// Kept sessions, newest first — the allowed ones are what **End Session** lists.
    @Published private(set) var kept: [UUID: Kept] = [:]
    /// Told when a session is allowed, declined, or ends: the session log writes it (A3).
    var onStarted: ((Approval) -> Void)?
    var onDeclined: ((Request) -> Void)?
    var onEnded: ((_ session: UUID, _ why: Ending, _ at: Date) -> Void)?

    private var waiting: [UUID: CheckedContinuation<Decision, Never>] = [:]
    private let file: URL?
    private let defaults: UserDefaults
    private let autoApprove: Bool
    private let now: () -> Date
    private static let logger = Logger(subsystem: "com.codebg.Verbinal.apps.code", category: "sessions")

    /// A development harness's session: changes apply without asking too (and the log says so).
    var autoApproves: Bool { autoApprove }

    /// Where the app keeps them: beside the session logs, in the app's own container.
    static var productionFile: URL {
        AppContainer.writableBase.appendingPathComponent("AgentSessions/sessions.json")
    }

    /// A development harness (`swift run` binary, never the packaged app) may skip the window with
    /// `VERBINAL_MCP_AUTOAPPROVE=1`; each such session says so in its log.
    static var developmentAutoApprove: Bool {
        Bundle.main.bundleURL.pathExtension != "app"
            && ProcessInfo.processInfo.environment["VERBINAL_MCP_AUTOAPPROVE"] == "1"
    }

    /// `file` nil keeps sessions in memory only, as tests do.
    init(file: URL?, defaults: UserDefaults = AppDefaults.store, autoApprove: Bool = false, now: @escaping () -> Date = Date.init) {
        self.file = file; self.defaults = defaults; self.autoApprove = autoApprove; self.now = now
        let minutes = defaults.integer(forKey: Self.idleKey)
        idleMinutes = Self.idleChoices.contains(minutes) ? minutes : Self.defaultIdleMinutes
        load()
    }

    // MARK: - Instructions

    static let maxWords = 250
    static let builtInInstructions = "Work in Verbinal Code through its tools. Before you change code, a project's layout, notes or marks, say in our conversation what you are about to do; give each change a short `why`. Do not open, close or switch projects unless I ask. If a tool fails, tell me what failed instead of working around it."
    private static let instructionsKey = "verbinal-code.agent.sessionInstructions"

    /// The person's default instructions, as set in Settings ▸ AI Agent; the window starts from them.
    var defaultInstructions: String {
        get { defaults.string(forKey: Self.instructionsKey) ?? Self.builtInInstructions }
        set {
            let text = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || text == Self.builtInInstructions { defaults.removeObject(forKey: Self.instructionsKey) }
            else { defaults.set(text, forKey: Self.instructionsKey) }
            objectWillChange.send()
        }
    }

    static func words(_ text: String) -> Int { text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count }

    // MARK: - The idle time

    static let idleChoices = [15, 60, 240, 720, 1440]
    static let defaultIdleMinutes = 60
    private static let idleKey = "verbinal-code.agent.sessionIdleMinutes"

    /// An allowed session ends after this many minutes without a call. The person's.
    @Published var idleMinutes: Int {
        didSet {
            guard idleMinutes != oldValue else { return }
            if idleMinutes == Self.defaultIdleMinutes { defaults.removeObject(forKey: Self.idleKey) }
            else { defaults.set(idleMinutes, forKey: Self.idleKey) }
        }
    }

    /// "1 hour": as an assistant is told it.
    nonisolated static func idleText(_ minutes: Int) -> String {
        switch minutes {
        case let m where m % 1440 == 0: m == 1440 ? "1 day" : "\(m / 1440) days"
        case let m where m % 60 == 0: m == 60 ? "1 hour" : "\(m / 60) hours"
        default: "\(minutes) minutes"
        }
    }

    // MARK: - Sessions

    /// The session of a bridge: the one it had before (a restart, a reconnection), or a new one.
    func session(forRelay fingerprint: String?) -> UUID {
        if let fingerprint, let k = kept.values.filter({ $0.relay == fingerprint }).max(by: { $0.lastUsed < $1.lastUsed }) {
            return k.session
        }
        return UUID()
    }

    /// Where `session` stands now; an allowed one past its idle time ends here.
    func state(of session: UUID) -> State {
        guard var k = kept[session] else { return .none(why: "You have no session.") }
        if let ended = k.ended { return .none(why: ended.sentence(idleMinutes: idleMinutes)) }
        guard let approval = k.approval else { return .none(why: "You have no session.") }
        if now().timeIntervalSince(k.lastUsed) > Double(idleMinutes) * 60 {
            k.ended = .idle; k.endedAt = now(); kept[session] = k; save()
            onEnded?(session, .idle, k.endedAt!)
            return .none(why: Ending.idle.sentence(idleMinutes: idleMinutes))
        }
        return .active(approval)
    }

    func approval(for session: UUID) -> Approval? {
        if case .active(let a) = state(of: session) { return a }
        return nil
    }

    /// A call of the session: it is in use now.
    func touch(_ session: UUID) {
        guard var k = kept[session], k.ended == nil else { return }
        k.lastUsed = now(); kept[session] = k
        saveSoon()
    }

    /// Asks the person — or answers at once for a session already allowed. Waits for the answer.
    func ask(_ request: Request, relay: String?) async -> Decision {
        if let approval = approval(for: request.id) { touch(request.id); return .allowed(approval) }
        if autoApprove {
            let approval = Approval(request: request, instructions: defaultInstructions, allowedAt: now(), automatic: true)
            allow(approval, relay: relay)
            return .allowed(approval)
        }
        waiting.removeValue(forKey: request.id)?.resume(returning: .abandoned)   // a second ask replaces the first
        asking.removeAll { $0.id == request.id }
        asking.append(request)
        pendingRelay[request.id] = relay
        Self.logger.notice("session requested by \(request.agent, privacy: .public) via \(request.client, privacy: .public)")
        return await withCheckedContinuation { waiting[request.id] = $0 }
    }
    private var pendingRelay: [UUID: String?] = [:]

    /// The person allows the request, with these instructions.
    func allow(_ id: UUID, instructions: String) {
        guard let request = asking.first(where: { $0.id == id }) else { return }
        let text = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let approval = Approval(request: request, instructions: text, allowedAt: now())
        asking.removeAll { $0.id == id }
        allow(approval, relay: pendingRelay.removeValue(forKey: id) ?? nil)
        waiting.removeValue(forKey: id)?.resume(returning: .allowed(approval))
    }

    private func allow(_ approval: Approval, relay: String?) {
        let id = approval.request.id
        kept[id] = Kept(session: id, relay: relay, approval: approval, lastUsed: now(), ended: nil, endedAt: nil)
        save()
        onStarted?(approval)
    }

    /// The person declines the request.
    func deny(_ id: UUID) {
        guard let request = asking.first(where: { $0.id == id }) else { return }
        asking.removeAll { $0.id == id }
        pendingRelay[id] = nil
        onDeclined?(request)
        waiting.removeValue(forKey: id)?.resume(returning: .declined)
    }

    /// The assistant stopped waiting: its connection closed.
    func abandon(_ session: UUID) {
        guard asking.contains(where: { $0.id == session }) else { return }
        asking.removeAll { $0.id == session }
        pendingRelay[session] = nil
        waiting.removeValue(forKey: session)?.resume(returning: .abandoned)
    }

    /// Ends an allowed session (End Session, Close, agents off). The assistant learns why on its next call.
    func end(_ session: UUID, why: Ending) {
        guard var k = kept[session], k.approval != nil, k.ended == nil else { return }
        k.ended = why; k.endedAt = now(); kept[session] = k
        save()
        onEnded?(session, why, k.endedAt!)
    }

    func endAll(why: Ending) {
        for id in active.map(\.session) { end(id, why: why) }
        for request in asking { deny(request.id) }
    }

    /// The allowed sessions, newest first.
    var active: [Kept] {
        kept.values.filter { $0.approval != nil && $0.ended == nil }.sorted { $0.lastUsed > $1.lastUsed }
    }

    // MARK: - Keeping

    private func load() {
        guard let file, let data = try? Data(contentsOf: file),
              let list = try? Self.decoder.decode([Kept].self, from: data) else { return }
        kept = Dictionary(list.map { ($0.session, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private var saveScheduled = false
    /// Calls touch many times a second; the file is rewritten at most once a second for them.
    private func saveSoon() {
        guard file != nil, !saveScheduled else { return }
        saveScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            self?.saveScheduled = false
            self?.save(wait: false)
        }
    }

    /// The kept sessions, written to disk. The list is taken here, on the main actor; encoding it and writing the file
    /// happen on `writer` — a session in use is saved once a second, and that JSON encode and atomic write ran on the
    /// main thread for as long as an assistant worked the app (seen in an orbit profile, 2026-12-09). One serial queue
    /// for every write keeps them in order: an older list can never land after a newer one. A change of state (a session
    /// allowed, ended) waits for its write; a touch doesn't.
    private func save(wait: Bool = true) {
        guard let file else { return }
        // Ended sessions are kept a week (so a log can name how its session ended); the rest stay.
        let horizon = now().addingTimeInterval(-7 * 86_400)
        let list = kept.values.filter { $0.ended == nil || ($0.endedAt ?? .distantPast) > horizon }
            .sorted { $0.lastUsed > $1.lastUsed }
        let write: @Sendable () -> Void = {
            let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? e.encode(list) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        if wait { Self.writer.sync(execute: write) } else { Self.writer.async(execute: write) }
    }
    private static let writer = DispatchQueue(label: "verbinal.session-approvals.writer", qos: .utility)

    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}
