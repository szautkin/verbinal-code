import SwiftUI

/// A small robot beside what an assistant made — a note, a slab, a group, a mark, a style — with who made it, in which
/// session, when, with what and why on hover. Verbinal's AgentAttributionBadge, reading the project's made-by record
/// (L2). Nothing shows for the person's own work.
struct MadeByBadge: View {
    @ObservedObject var model: AppModel
    /// The entity key the made-by record uses: note:…, slab:…, group:…, spray:<path>, override:<id>, style:<category>.
    let key: String

    var body: some View {
        if let made = model.madeBy[key] {
            AgentIcon.image
                .imageScale(.small)
                .foregroundStyle(.secondary)
                .help(Self.text(made))
                .accessibilityLabel(Text("Made by \(made.agent)"))
        }
    }

    static func text(_ m: MadeBy, now: Date = Date()) -> String {
        let when = RelativeDateTimeFormatter().localizedString(for: m.at, relativeTo: now)
        return "Made by \(m.agent) — \(m.tool), \(when)\nWhy: \(m.why)\nSession \(m.session.uuidString.prefix(8)) (Settings ▸ AI Agent ▸ Session Logs)"
    }
}

/// Follow agent activity (Settings ▸ AI Agent ▸ Autonomy, Verbinal's): when an assistant's change makes something, the
/// window goes where it shows — the note's code selected, the Slabs or Legend tab, the group's members, the marked
/// file. Off by default: the window stays where the person left it.
@MainActor
final class AgentFollow: ObservableObject {
    static let shared = AgentFollow(defaults: AppDefaults.store)
    private let defaults: UserDefaults
    private static let key = "verbinal-code.agent.follow"

    @Published var isEnabled: Bool { didSet { defaults.set(isEnabled, forKey: Self.key) } }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        isEnabled = defaults.bool(forKey: Self.key)
    }

    /// Goes to the first of what a change made, when following.
    func follow(_ keys: [String], model: AppModel) {
        guard isEnabled, let key = keys.sorted().first else { return }
        let actions = AppActions(model: model)
        if key.hasPrefix("note:"), let note = model.notes.notes.first(where: { $0.id == key }) {
            _ = actions.selectNode(note.target)
            model.rightTab = .selection
        } else if key.hasPrefix("slab:") {
            model.rightTab = .slabs
        } else if model.overlay.groups.contains(where: { $0.id == key }) {
            _ = actions.selectGroup(key)
            model.rightTab = .selection
        } else if key.hasPrefix("spray:") {
            _ = actions.selectFile(String(key.dropFirst("spray:".count)))
        } else if key.hasPrefix("style:") || key.hasPrefix("override:") {
            model.rightTab = .legend
        } else {
            return
        }
        if !model.inspectorVisible { model.inspectorVisible = true }
    }
}
