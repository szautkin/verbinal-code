import Foundation

/// One line of a session log: when, what kind, the sentence the person reads, and what a reader filters on.
struct SessionLogEntry: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        /// The person allowed the session: who the assistant says it is, its purpose, the instructions it was given.
        case started
        /// The person declined a session.
        case declined
        /// One of this session's tool calls.
        case call
        /// A change the assistant made, with its `why` (plan B).
        case change
        /// A rule the app applied: a change applied at once, or held for the person (plan B).
        case decision
        /// The connection coming and going, the log trimmed.
        case app
        /// The session ended, and why.
        case ended
        /// A held change that did not apply: rejected or withdrawn (Verbinal's `proposal` kind).
        case proposal
        /// Work that is not a change: a long load, an analysis (the activity bar's tasks).
        case task
    }
    /// Who, as the session's reader sees it — Verbinal's: this assistant, another one, the person, the app.
    enum Who: String, Codable, Sendable { case assistant, anotherAssistant, person, app }

    /// Its place in the session; an assistant reads what is new with `since`.
    var token: Int
    let at: Date
    let kind: Kind
    /// The sentence the person's view shows and the text export writes.
    let line: String
    var who: Who?
    var tool: String?
    /// done, failed, declined, …
    var outcome: String?
    var seconds: Double?
    var why: String?
    /// Links (Verbinal's): the call this entry belongs to, and the proposal it concerns — explain_log_entry follows them.
    var call: UUID?
    var proposal: UUID?
    /// A code (Verbinal's): a decision's rule ("held:editCode", "allowed:layout", "refused:sessionRequired") or a
    /// failure's tag.
    var tag: String?
    /// Whether asking again can help: now · later · afterStartSession · no.
    var retry: String?

    var id: Int { token }
    var isFailure: Bool { outcome == "failed" }
}

/// A log's first line: who the session is with, on what terms.
struct SessionLogHeader: Codable, Equatable, Sendable {
    /// Bumped when an entry changes shape; a reader skips what it does not know.
    static let currentSchema = 1
    var schema = SessionLogHeader.currentSchema
    let session: UUID
    let agent: String
    let model: String?
    let purpose: String?
    let client: String
    let mcpVersion: String?
    let instructions: String
    let allowedAt: Date?
    var automatic = false
    let app: String
    let macOS: String
    let opened: Date
}

/// The session logs: one JSON Lines file per session — its header first, each entry appended as it happens — in the
/// app's own container (`AgentSessions/logs`). Reading, listing, exporting and deleting are here and nowhere else: the
/// server, the person's view and the assistant's tools all come through it. Ported from Verbinal's SessionLogStore +
/// SessionJournal (canfar-mac, plan 23 — MPL-2.0, same author); plan: dev_info/agent-transparency-plan.md, A3.
///
/// Kept 10 days and 10 MB in all (open sessions always stay); one log past 2 MB drops its oldest calls first —
/// changes and decisions last — and says how many went.
@MainActor
final class SessionLogStore: ObservableObject {
    static let shared = SessionLogStore(directory: AppContainer.writableBase.appendingPathComponent("AgentSessions/logs"))

    /// A log as the list shows it.
    struct Summary: Identifiable, Equatable {
        let id: UUID
        let header: SessionLogHeader
        let last: Date
        let calls: Int
        let changes: Int
        let failures: Int
        let bytes: Int
        /// How it ended; nil while open.
        let ended: String?
        let url: URL
    }

    /// Bumps on every change, so a view showing logs refreshes.
    @Published private(set) var revision = 0

    static let maxTotalBytes = 10_000_000
    static let keepDays = 10.0

    let directory: URL
    /// One log's limit before its oldest entries go (2 MB; smaller in tests).
    let maxLogBytes: Int
    private let now: () -> Date
    private var tokens: [UUID: Int] = [:]

    init(directory: URL, maxLogBytes: Int = 2_000_000, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.maxLogBytes = maxLogBytes
        self.now = now
    }

    func url(_ session: UUID) -> URL { directory.appendingPathComponent("\(session.uuidString).jsonl") }

    // MARK: - Writing

    /// Starts a session's log with its header (or continues one already there, after a restart).
    func open(_ header: SessionLogHeader) {
        let file = url(header.session)
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let line = Self.line(header) else { return }
        try? line.write(to: file, options: .atomic)
        tokens[header.session] = 0
        revision &+= 1
    }

    /// Appends `entry` (its token given here); returns it as kept. Nothing when the session has no log.
    @discardableResult
    func append(_ session: UUID, _ entry: SessionLogEntry) -> SessionLogEntry? {
        let file = url(session)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        var kept = entry
        kept.token = nextToken(session)
        guard let line = Self.line(kept), let handle = try? FileHandle(forWritingTo: file) else { return nil }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
        if let size = try? handle.offset(), size > maxLogBytes { try? handle.close(); trim(session) }
        revision &+= 1
        return kept
    }

    private func nextToken(_ session: UUID) -> Int {
        let next = (tokens[session] ?? read(session)?.entries.last?.token ?? 0) + 1
        tokens[session] = next
        return next
    }

    /// Past 2 MB: drop the oldest calls, then app entries — changes, decisions, the start and the end last — until
    /// three quarters of the limit, and say how many went.
    private func trim(_ session: UUID) {
        guard let (header, entries) = read(session) else { return }
        var kept = entries
        var dropped = 0
        func size() -> Int { kept.reduce(0) { $0 + (Self.line($1)?.count ?? 0) } }
        for kind in [SessionLogEntry.Kind.call, .app] {
            while size() > maxLogBytes * 3 / 4, let i = kept.firstIndex(where: { $0.kind == kind }) {
                kept.remove(at: i); dropped += 1
            }
        }
        let note = SessionLogEntry(token: (kept.last?.token ?? 0) + 1, at: now(), kind: .app,
                                   line: "\(dropped) older entries were dropped to keep this log under \(ByteCountFormatter.string(fromByteCount: Int64(maxLogBytes), countStyle: .file)).", who: .app)
        kept.append(note)
        tokens[session] = note.token
        write(header, kept, to: url(session))
    }

    private func write(_ header: SessionLogHeader, _ entries: [SessionLogEntry], to file: URL) {
        var data = Self.line(header) ?? Data()
        for e in entries { data.append(Self.line(e) ?? Data()) }
        try? data.write(to: file, options: .atomic)
    }

    // MARK: - Reading

    /// A session's header and entries; nil when there is no log. A line it cannot read is skipped (a newer shape).
    func read(_ session: UUID) -> (header: SessionLogHeader, entries: [SessionLogEntry])? {
        guard let data = try? Data(contentsOf: url(session)) else { return nil }
        let lines = data.split(separator: UInt8(ascii: "\n"))
        guard let first = lines.first, let header = try? Self.decoder.decode(SessionLogHeader.self, from: Data(first)) else { return nil }
        let entries = lines.dropFirst().compactMap { try? Self.decoder.decode(SessionLogEntry.self, from: Data($0)) }
        return (header, entries)
    }

    /// Every log kept, newest first.
    func list() -> [Summary] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { $0.pathExtension == "jsonl" }.compactMap { file -> Summary? in
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), let (header, entries) = read(id) else { return nil }
            let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return Summary(id: id, header: header, last: entries.last?.at ?? header.opened,
                           calls: entries.filter { $0.kind == .call }.count,
                           changes: entries.filter { $0.kind == .change }.count,
                           failures: entries.filter(\.isFailure).count, bytes: bytes,
                           ended: entries.last(where: { $0.kind == .ended || $0.kind == .declined })?.line, url: file)
        }.sorted { $0.last > $1.last }
    }

    // MARK: - Export and delete

    enum ExportFormat { case text, jsonLines }

    /// A session's log as the person exports it: sentences with their times, or the file itself.
    func export(_ session: UUID, as format: ExportFormat) -> Data? {
        switch format {
        case .jsonLines: return try? Data(contentsOf: url(session))
        case .text:
            guard let (h, entries) = read(session) else { return nil }
            let time = DateFormatter(); time.dateFormat = "yyyy-MM-dd HH:mm:ss"
            var text = "Verbinal Code session log — \(h.agent)\(h.model.map { " · \($0)" } ?? "") via \(h.client)\n"
            if let p = h.purpose { text += "Purpose: \(p)\n" }
            text += "Instructions: \(h.instructions.isEmpty ? "(none)" : h.instructions)\n"
            text += "Session \(h.session.uuidString) · Verbinal Code \(h.app) · macOS \(h.macOS)\n\n"
            for e in entries { text += "\(time.string(from: e.at))  \(e.line)\n" }
            return Data(text.utf8)
        }
    }

    /// Deletes these logs — never an open session's (`isOpen`); returns the ones deleted.
    @discardableResult
    func delete(_ sessions: [UUID], isOpen: (UUID) -> Bool) -> [UUID] {
        let gone = sessions.filter { !isOpen($0) && (try? FileManager.default.removeItem(at: url($0))) != nil }
        for id in gone { tokens[id] = nil }
        if !gone.isEmpty { revision &+= 1 }
        return gone
    }

    /// The retention rule: closed logs older than 10 days go; then the oldest closed ones until 10 MB in all.
    func applyRetention(isOpen: (UUID) -> Bool) {
        let logs = list()
        let horizon = now().addingTimeInterval(-Self.keepDays * 86_400)
        var gone = Set(delete(logs.filter { $0.last < horizon }.map(\.id), isOpen: isOpen))
        var total = logs.filter { !gone.contains($0.id) }.reduce(0) { $0 + $1.bytes }
        for log in logs.reversed() where total > Self.maxTotalBytes && !gone.contains(log.id) && !isOpen(log.id) {
            if !delete([log.id], isOpen: isOpen).isEmpty { gone.insert(log.id); total -= log.bytes }
        }
    }

    // MARK: - JSON

    private static func line<T: Encodable>(_ value: T) -> Data? {
        guard var data = try? encoder.encode(value) else { return nil }
        data.append(UInt8(ascii: "\n"))
        return data
    }
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return e
    }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}

/// What the app writes to a session's log, in the sentences the person reads.
@MainActor
extension SessionLogStore {
    func started(_ approval: SessionApprovals.Approval) {
        let r = approval.request
        let info = ProcessInfo.processInfo.operatingSystemVersion
        open(SessionLogHeader(session: r.id, agent: r.agent, model: r.model, purpose: r.purpose, client: r.client,
                              mcpVersion: r.mcpVersion, instructions: approval.instructions, allowedAt: approval.allowedAt,
                              automatic: approval.automatic, app: AppInfo.current.display,
                              macOS: "\(info.majorVersion).\(info.minorVersion).\(info.patchVersion)", opened: approval.allowedAt))
        let how = approval.automatic ? "Allowed without asking (a development build run with VERBINAL_MCP_AUTOAPPROVE)" : "Allowed by the person"
        let instructions = approval.instructions.isEmpty ? "no instructions." : "these instructions: \(approval.instructions)"
        let purpose = r.purpose.map { " Purpose: \($0)" + ($0.hasSuffix(".") ? "" : ".") } ?? ""
        append(r.id, SessionLogEntry(token: 0, at: approval.allowedAt, kind: .started,
                                     line: "\(r.agent)\(r.model.map { " (\($0))" } ?? "") started a session via \(r.client).\(purpose) \(how), with \(instructions)",
                                     who: .person))
    }

    func declined(_ r: SessionApprovals.Request) {
        let info = ProcessInfo.processInfo.operatingSystemVersion
        open(SessionLogHeader(session: r.id, agent: r.agent, model: r.model, purpose: r.purpose, client: r.client,
                              mcpVersion: r.mcpVersion, instructions: "", allowedAt: nil, app: AppInfo.current.display,
                              macOS: "\(info.majorVersion).\(info.minorVersion).\(info.patchVersion)", opened: now()))
        append(r.id, SessionLogEntry(token: 0, at: now(), kind: .declined,
                                     line: "The person declined \(r.agent)'s session (\(r.client)).", who: .person, outcome: "declined"))
    }

    func ended(_ session: UUID, why: SessionApprovals.Ending, at: Date, idleMinutes: Int) {
        let line: String = switch why {
        case .idle: "The session ended after \(SessionApprovals.idleText(idleMinutes)) without calls."
        case .byPerson: "The person ended the session."
        case .agentsTurnedOff: "The person turned off AI agents, which ended the session."
        case .closedByPerson: "The person closed the assistant's connection, which ended the session."
        }
        append(session, SessionLogEntry(token: 0, at: at, kind: .ended, line: line, who: why == .idle ? .app : .person))
    }

    func call(_ session: UUID, tool: String, failed: String?, seconds: Double, call: UUID? = nil, retry: String? = nil) {
        let time = seconds < 1 ? String(format: "%.0f ms", seconds * 1000) : String(format: "%.1f s", seconds)
        let line = failed.map { "\(tool) — failed in \(time): \(String($0.prefix(200)))" } ?? "\(tool) — done in \(time)"
        append(session, SessionLogEntry(token: 0, at: now(), kind: .call, line: line, who: .assistant, tool: tool,
                                        outcome: failed == nil ? "done" : "failed", seconds: seconds, call: call,
                                        tag: failed.flatMap(Self.failureTag), retry: retry))
    }

    /// A change, with its why and how it came to apply — the assistant's, or the person's applying it from Pending.
    func change(_ session: UUID, tool: String, summary: String, why: String, how: String, failed: String?,
                call: UUID? = nil, proposal: UUID? = nil, tag: String? = nil, who: SessionLogEntry.Who = .assistant) {
        let line = failed.map { "\(summary) — \(how), but it failed: \(String($0.prefix(200)))" } ?? "\(summary) — \(how)"
        append(session, SessionLogEntry(token: 0, at: now(), kind: .change, line: line, who: who, tool: tool,
                                        outcome: failed == nil ? "done" : "failed", why: why, call: call, proposal: proposal, tag: tag))
    }

    /// A rule the app applied (held, refused, stopped), with its code.
    func decision(_ session: UUID, _ line: String, why: String? = nil, call: UUID? = nil, proposal: UUID? = nil,
                  tag: String? = nil, retry: String? = nil) {
        append(session, SessionLogEntry(token: 0, at: now(), kind: .decision, line: line, who: .app, why: why,
                                        call: call, proposal: proposal, tag: tag, retry: retry))
    }

    /// A held change that did not apply — the person rejected it, or the assistant withdrew it.
    func proposalEnded(_ session: UUID, _ line: String, why: String?, proposal: UUID, tag: String, who: SessionLogEntry.Who) {
        append(session, SessionLogEntry(token: 0, at: now(), kind: .proposal, line: line, who: who, outcome: tag, why: why,
                                        proposal: proposal, tag: tag, retry: tag == "rejected" ? "no" : nil))
    }

    /// A failure's tag: the first word of the tool's error when it is one ("sessionRequired", "rejected"), else "failed".
    nonisolated static func failureTag(_ message: String) -> String {
        let first = message.split(whereSeparator: { $0 == " " || $0 == "—" || $0 == ":" }).first.map(String.init) ?? ""
        return first.range(of: #"^[a-z]+[A-Za-z]*$"#, options: .regularExpression) != nil && first.count > 3 ? first : "failed"
    }

    func app(_ session: UUID, _ line: String, tag: String? = nil, who: SessionLogEntry.Who = .app) {
        append(session, SessionLogEntry(token: 0, at: now(), kind: .app, line: line, who: who, tag: tag))
    }

    /// A change to the authored work made outside any assistant's call — the person's (K2): told to each open session,
    /// never counted as the assistant's.
    func personChanged(_ session: UUID, _ line: String) {
        append(session, SessionLogEntry(token: 0, at: now(), kind: .change, line: line, who: .person, outcome: "done", tag: "person"))
    }
}
