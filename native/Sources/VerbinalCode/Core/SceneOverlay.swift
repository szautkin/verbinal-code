import Foundation

/// The editable *logical overlay* layered on top of the (immutable, disk-derived) structure graph — the
/// half of the scene that the user / AI agents shape and that is persisted per-repo, **never touching the
/// filesystem**. This is the model behind grouping, onion layering, manual layout, LOD, and link
/// visibility (see `next_dev_info/3d-scene-graph-plan.md`).
///
/// Phase 2 populates **groups** only; layers / layout overrides / link visibility arrive with later phases
/// (the struct is versioned so they can be added without breaking persisted overlays).
struct SceneOverlay: Codable, Equatable {
    var groups: [BoardGroup] = []
    var version: Int = 1

    static let `default` = SceneOverlay()

    /// The concrete NodeIDs a group covers right now: its explicit members ∪ its rule's matches against the
    /// current graph. Rule-based membership is what lets a group survive file renames/additions and lets an
    /// agent define a group declaratively ("everything under src/domain", "all event functions").
    func effectiveMembers(of group: BoardGroup, in graph: CodeGraph) -> Set<String> {
        var ids = group.members
        if let rule = group.rule, !rule.isEmpty {
            let (matches, _) = graph.find(kind: rule.kind, query: rule.query, under: rule.under,
                                          importsModule: rule.importsModule, limit: 1_000_000)
            ids.formUnion(matches.map { $0.id })
        }
        return ids
    }
}

/// One logical grouping of board elements. Members are **explicit** (a pinned set of canonical NodeIDs)
/// and/or **rule-based** (a predicate resolved against the `CodeGraph`); a group may use either or both.
struct BoardGroup: Codable, Equatable, Identifiable {
    var id: String                 // canonical "group:<uuid>"
    var name: String
    var members: Set<String> = []  // explicit canonical NodeIDs
    var rule: GroupRule? = nil      // rule-based members (resolved live)
    var colorHex: String? = nil     // container / label tint
    var collapsed: Bool = false     // LOD — stored now, honored fully in Phase 4
    var dx: Float = 0               // rearrange offset in world XZ units — relocates the group's files
    var dz: Float = 0               // WITHOUT touching disk (Phase 3 "represent, don't move")
}

/// A declarative membership predicate — mirrors the `find_nodes` filters so "find" and "group" share one
/// vocabulary. All nil = matches nothing (an empty rule contributes no members).
struct GroupRule: Codable, Equatable {
    var kind: NodeKind? = nil
    var query: String? = nil          // case-insensitive substring on name/path
    var under: String? = nil          // repo-relative path prefix
    var importsModule: String? = nil  // files importing this module

    var isEmpty: Bool { kind == nil && query == nil && under == nil && importsModule == nil }
}
