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

    /// Every entity in it, by the key the made-by record uses: note:…, group:…, slab:…, spray:<path>,
    /// override:<id>, style:<category>.
    var entityKeys: Set<String> {
        var keys = Set(notes.notes.map(\.id))
        keys.formUnion(overlay.groups.map(\.id))
        keys.formUnion(overlay.slabs.map(\.id))
        keys.formUnion(sprays.keys.map { "spray:\($0)" })
        keys.formUnion(legend.instanceOverrides.keys.map { "override:\($0)" })
        keys.formUnion(legend.categories.keys.map { "style:\($0.rawValue)" })
        return keys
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
}

extension AppModel: AuthoredWork {
    var authoredState: AuthoredState { AuthoredState(overlay: overlay, legend: legend, notes: notes, sprays: sprays) }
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
