import Combine
import Foundation

/// Who made something an assistant made: its session, its name, when, with what tool, and why. Kept per project (the
/// `madeBy` shard), keyed by entity — what "Remove what an assistant made" and the robot badges read. Verbinal's
/// agent attribution (AgentAttributionBadge's stamped fields); plan: dev_info/verbinal-tools-parity-plan.md, L2.
struct MadeBy: Codable, Equatable, Sendable {
    let session: UUID
    let agent: String
    let at: Date
    let tool: String
    let why: String
}

/// The person's authored work an assistant's change can touch: the overlay (layout, groups, slabs, pins…), the legend,
/// notes and sprays. Taken before and after each change, it tells what the change made (provenance) and lets the
/// assistant take its own change back (undo) — without the model knowing about assistants.
struct AuthoredState: Equatable {
    var overlay: SceneOverlay
    var legend: BoardLegend
    var notes: NoteBook
    var sprays: [String: SprayTag]
    var blueprint: BlueprintGraph? = nil

    /// Every entity in it, by the key the made-by record uses: note:…, group:…, slab:…, spray:<path>,
    /// override:<id>, style:<category>.
    var entityKeys: Set<String> {
        var keys = Set(notes.notes.map(\.id))
        keys.formUnion(overlay.groups.map(\.id))
        keys.formUnion(overlay.slabs.map(\.id))
        keys.formUnion(sprays.keys.map { "spray:\($0)" })
        keys.formUnion(legend.instanceOverrides.keys.map { "override:\($0)" })
        keys.formUnion(legend.categories.keys.map { "style:\($0.rawValue)" })
        keys.formUnion((blueprint?.nodes ?? []).map { "bp:\($0.id)" })
        return keys
    }

    /// What changed from `a` to `b`, in a sentence for the log: the areas, then what was added and removed.
    static func describe(from a: AuthoredState, to b: AuthoredState) -> String {
        var areas: [String] = []
        if a.overlay != b.overlay { areas.append("the layout") }
        if a.notes != b.notes { areas.append("notes") }
        if a.sprays != b.sprays { areas.append("marks") }
        if a.legend != b.legend { areas.append("the legend") }
        if a.blueprint != b.blueprint { areas.append("the blueprint") }
        func list(_ keys: Set<String>) -> String {
            let sorted = keys.sorted()
            return sorted.prefix(3).joined(separator: ", ") + (sorted.count > 3 ? " (+\(sorted.count - 3) more)" : "")
        }
        let added = b.entityKeys.subtracting(a.entityKeys), removed = a.entityKeys.subtracting(b.entityKeys)
        var line = "changed " + (areas.isEmpty ? "nothing" : ListFormatter.localizedString(byJoining: areas))
        if !added.isEmpty { line += " — added \(list(added))" }
        if !removed.isEmpty { line += (added.isEmpty ? " — " : "; ") + "removed \(list(removed))" }
        return line
    }

    /// An entity key from a tool's id argument: ids that already carry their prefix ("group:…") are kept as they are.
    static func key(_ prefix: String, _ id: String) -> String {
        id.hasPrefix(prefix + ":") ? id : "\(prefix):\(id)"
    }
}

/// What the agent layer needs from the model, and no more — so the server is tested without a whole AppModel.
@MainActor
protocol AuthoredWork: AnyObject {
    var authoredState: AuthoredState { get }
    func restoreAuthored(_ state: AuthoredState)
    var madeBy: [String: MadeBy] { get set }
    /// The call just applied is one step of the board's history, by `author` (C1).
    func recordHistoryStep(author: String?)
    /// An assistant took its own last change back: it leaves the board's history too.
    func forgetHistoryStep(after: AuthoredState)
    /// Fires when the work changes, by anyone (the server tells the person's changes apart: K2).
    var authoredChanged: AnyPublisher<Void, Never> { get }
    /// Which project the work belongs to: a switch is not a change.
    var authoredProject: String? { get }
}

extension AppModel: AuthoredWork {
    var authoredState: AuthoredState { AuthoredState(overlay: overlay, legend: legend, notes: notes, sprays: sprays, blueprint: blueprint) }
    var authoredChanged: AnyPublisher<Void, Never> {
        Publishers.Merge5($overlay.map { _ in () }, $legend.map { _ in () }, $notes.map { _ in () }, $sprays.map { _ in () },
                          $blueprint.map { _ in () })
            .eraseToAnyPublisher()
    }
    var authoredProject: String? { repo?.root }
    func recordHistoryStep(author: String?) { flushHistory(author: author) }
    func forgetHistoryStep(after: AuthoredState) {
        boardHistory.forget(after: after)
        historyBaseline = authoredState
    }
}

/// One applied change an assistant can take back: the work before and after it, and the made-by record before it.
struct UndoStep {
    let tool: String
    let summary: String
    let before: AuthoredState?
    let after: AuthoredState?
    let madeByBefore: [String: MadeBy]
    /// Why it can't be undone here (code, projects, settings live outside the authored work), or nil.
    let notUndoable: String?
}
