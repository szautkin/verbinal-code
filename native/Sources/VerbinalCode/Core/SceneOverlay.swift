import Foundation
import simd

/// The editable *logical overlay* layered on top of the (immutable, disk-derived) structure graph — the
/// half of the scene that the user / AI agents shape and that is persisted per-repo, **never touching the
/// filesystem**. This is the model behind grouping, onion layering, manual layout, LOD, and link
/// visibility (see `next_dev_info/3d-scene-graph-plan.md`).
///
/// Phase 2 populates **groups** only; layers / layout overrides / link visibility arrive with later phases
/// (the struct is versioned so they can be added without breaking persisted overlays).
struct SceneOverlay: Codable, Equatable {
    var groups: [BoardGroup] = []
    /// Manual per-module plate nudges (module → world offset, x/z on the ground + y elevation), layered on
    /// top of the auto plate / galaxy layout so the user can reposition a plate. Authored & persisted.
    var plateOffsets: [String: SIMD3<Float>] = [:]
    /// Manual per-module plate rotation (module → a world-space unit quaternion in `.stored` form —
    /// `(ix,iy,iz,r)`, identity = (0,0,0,1)), layered on the auto layout so the user can tumble a plate on
    /// ALL THREE axes (yaw/pitch/roll), not just spin it about vertical. Authored & persisted. A quaternion
    /// (not Euler angles) so the live-drag delta composes into storage with no commit-pop. Legacy persisted
    /// overlays stored a single yaw `Float`; `init(from:)` migrates those to a yaw quaternion.
    var plateRotations: [String: SIMD4<Float>] = [:]
    /// Per-module foundation-shape override (module → rect / circle / octagon), layered on the global default
    /// `AppModel.plateShape` so one plate can differ from the rest. Authored & persisted.
    var plateShapes: [String: PlateShape] = [:]
    /// Directories the user chose to SKIP — their files are dropped from the 3D board, the code graph, and
    /// the clustering (so non-code dirs don't become islands). A path here excludes itself + everything under
    /// it; the raw `repo` (Files tree) is unaffected. Authored & persisted per-repo.
    var excludedDirs: Set<String> = []
    var version: Int = 1

    static let `default` = SceneOverlay()

    init() {}
    // Tolerant decode: a persisted overlay missing newer keys loads with defaults rather than failing
    // (which would silently reset the user's groups). The synthesized encoder is kept.
    enum CodingKeys: String, CodingKey { case groups, plateOffsets, plateRotations, plateShapes, excludedDirs, version }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groups = try c.decodeIfPresent([BoardGroup].self, forKey: .groups) ?? []
        plateOffsets = try c.decodeIfPresent([String: SIMD3<Float>].self, forKey: .plateOffsets) ?? [:]
        // Quaternion form (current) decodes as [String: SIMD4]; a legacy overlay stored [String: Float] yaw
        // radians — migrate each to a yaw quaternion so old plate spins survive the format change.
        if let q = try? c.decode([String: SIMD4<Float>].self, forKey: .plateRotations) {
            plateRotations = q
        } else if let legacyYaw = try? c.decode([String: Float].self, forKey: .plateRotations) {
            plateRotations = legacyYaw.mapValues { simd_quatf(angle: $0, axis: SIMD3<Float>(0, 1, 0)).stored }
        } else {
            plateRotations = [:]
        }
        plateShapes = try c.decodeIfPresent([String: PlateShape].self, forKey: .plateShapes) ?? [:]
        excludedDirs = try c.decodeIfPresent(Set<String>.self, forKey: .excludedDirs) ?? []
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(groups, forKey: .groups)
        try c.encode(plateOffsets, forKey: .plateOffsets)
        try c.encode(plateRotations, forKey: .plateRotations)
        try c.encode(plateShapes, forKey: .plateShapes)
        try c.encode(excludedDirs, forKey: .excludedDirs)
        try c.encode(version, forKey: .version)
    }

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
    var scatter: Float = 0          // spread-about-centroid factor: each member is pushed radially out
                                    // from the group's centre by scatter×(its base offset). 0 = packed.

    init(id: String, name: String, members: Set<String> = [], rule: GroupRule? = nil,
         colorHex: String? = nil, collapsed: Bool = false, dx: Float = 0, dz: Float = 0, scatter: Float = 0) {
        self.id = id; self.name = name; self.members = members; self.rule = rule
        self.colorHex = colorHex; self.collapsed = collapsed; self.dx = dx; self.dz = dz; self.scatter = scatter
    }
    // Tolerant decode so adding future fields (e.g. a `layer`) never invalidates persisted groups —
    // only `id`/`name` are required; everything else defaults if absent.
    enum CodingKeys: String, CodingKey { case id, name, members, rule, colorHex, collapsed, dx, dz, scatter }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        members = try c.decodeIfPresent(Set<String>.self, forKey: .members) ?? []
        rule = try c.decodeIfPresent(GroupRule.self, forKey: .rule)
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex)
        collapsed = try c.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false
        dx = try c.decodeIfPresent(Float.self, forKey: .dx) ?? 0
        dz = try c.decodeIfPresent(Float.self, forKey: .dz) ?? 0
        scatter = try c.decodeIfPresent(Float.self, forKey: .scatter) ?? 0
    }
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
