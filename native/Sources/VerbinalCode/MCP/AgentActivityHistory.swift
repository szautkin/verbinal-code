import Foundation

/// One thing an assistant did that matters to the person, kept across relaunches: a change applied (at once, or by the
/// person from Pending), rejected, withdrawn, failed or undone. Only the compact summary Pending already shows — never a
/// body or payload (Verbinal's AgentActivityEntry; plan K4).
struct AgentActivityEntry: Codable, Equatable, Identifiable, Sendable {
    enum Outcome: String, Codable, Sendable {
        case applied, appliedByPerson, rejected, withdrawn, failed, undone

        var words: String {
            switch self {
            case .applied: "applied"
            case .appliedByPerson: "applied by you"
            case .rejected: "rejected by you"
            case .withdrawn: "withdrawn"
            case .failed: "failed"
            case .undone: "undone"
            }
        }
        var symbol: String {
            switch self {
            case .applied, .appliedByPerson: "checkmark.circle"
            case .rejected: "xmark.circle"
            case .withdrawn: "arrow.uturn.backward.circle"
            case .failed: "exclamationmark.triangle"
            case .undone: "arrow.uturn.backward"
            }
        }
    }

    var id = UUID()
    let at: Date
    let session: UUID
    let agent: String
    let tool: String
    let kind: ChangeKind?
    let summary: String
    let outcome: Outcome
    var proposal: UUID? = nil
}

/// The persistent feed behind Settings ▸ AI Agent ▸ Activity History — the newest first, 200 at most, with Clear
/// (Verbinal's AgentActivityStore). The session logs say everything; this says what the person would look for a week
/// later.
@MainActor
final class AgentActivityHistory: ObservableObject {
    static let shared = AgentActivityHistory(file: AppContainer.writableBase.appendingPathComponent("AgentSessions/activity.json"))

    let cap = 200
    @Published private(set) var entries: [AgentActivityEntry] = []
    private let file: URL?

    /// `file` nil keeps the feed in memory (tests).
    init(file: URL?) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let kept = try? Self.decoder.decode([AgentActivityEntry].self, from: data) {
            entries = kept
        }
    }

    func append(_ entry: AgentActivityEntry) {
        entries.insert(entry, at: 0)
        if entries.count > cap { entries.removeLast(entries.count - cap) }
        save()
    }

    func entry(forProposal id: UUID) -> AgentActivityEntry? { entries.first { $0.proposal == id } }

    func clear() {
        entries.removeAll()
        save()
    }

    private func save() {
        guard let file, let data = try? Self.encoder.encode(entries) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}
