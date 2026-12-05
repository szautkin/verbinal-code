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
    /// User-defined **slabs** — zones that place files on their own island by a filter rule and/or by hand,
    /// overriding the auto "base" clustering for the files they claim (unmatched files keep their auto-base).
    /// Order matters: a file lands on the FIRST enabled slab (by `order`) that claims it. Authored & persisted.
    var slabs: [Slab] = []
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
    /// Top-level directories the user chose to SHOW even though the built-in default skip-list
    /// (`AppModel.isDefaultSkipName` — dot-dirs + vendored/build/cache dirs) would hide them. The override that
    /// keeps the defaults un-imposing: un-skip `.github` here and it becomes an island again. Authored & persisted.
    var includedDirs: Set<String> = []
    /// RTS "move file to island" pins: a file PATH (no `file:` prefix) → the BASE key it was dragged onto,
    /// overriding its auto-cluster. (Dragging a file onto a custom SLAB instead records it in that slab's
    /// `members`; the two are kept mutually exclusive.) Applied in `AppModel.effectivePartition`. Authored & persisted.
    var basePins: [String: String] = [:]
    /// Per-BASE island tint overrides (`base:` key → #RRGGBB) — a DEFAULT island can be coloured like a
    /// user slab (whose tint lives on the `Slab` itself). Authored & persisted.
    var baseColors: [String: String] = [:]
    /// Per-BASE island NAME overrides (`base:` key → display name) — renames a DEFAULT island (panel, card,
    /// badges, and sprayed big on its floor) the way a slab's own name works. Authored & persisted.
    var baseNames: [String: String] = [:]
    /// Island floor CAPTIONS (any island key → text) — a smaller second line sprayed UNDER the island's
    /// name on its floor. Authored & persisted.
    var baseCaptions: [String: String] = [:]
    /// Free words on any island (`domain`, `port`, `stage-2`…) — what dependency rules select by (C3/C7). Authored &
    /// persisted; written only when some island has tags.
    var islandTags: [String: [String]] = [:]
    /// Islands the person or an assistant took off the board (C5) — laid out still, not drawn. Written when any.
    var hiddenIslands: Set<String> = []
    /// "Show slabs only" (C5): every island no slab claims is off the board — now and after a re-cluster.
    var slabsOnly = false
    /// The architecture's dependency rules (C7) — declared, never built in. Written when any.
    var dependencyRules = DependencyRuleSet()
    var version: Int = 1

    /// The overlay schema version THIS build fully understands and writes. Bump it whenever a new
    /// persisted key is added. The committable-copy writer refuses to overwrite an on-disk overlay whose
    /// `version` exceeds this — so an OLDER build can't re-commit a lossy file (unknown keys dropped on
    /// decode) over a newer teammate's `.verbinal-code/overlay.json` and silently lose their fields.
    static let schemaVersion = 2

    /// The version a layout is WRITTEN with: 2 only when it uses something a version-1 build would drop (a placed
    /// slab, tags…) — so such a build refuses to re-commit it — and 1 otherwise, so a layout file that uses none of
    /// it keeps its bytes.
    var writtenVersion: Int { (slabs.contains(where: \.placed) || !islandTags.isEmpty || !hiddenIslands.isEmpty || slabsOnly || !dependencyRules.isEmpty) ? 2 : 1 }

    static let `default` = SceneOverlay()

    init() {}
    // Tolerant decode: a persisted overlay missing newer keys loads with defaults rather than failing
    // (which would silently reset the user's groups). The synthesized encoder is kept.
    enum CodingKeys: String, CodingKey { case groups, slabs, plateOffsets, plateRotations, plateShapes, excludedDirs, includedDirs, basePins, baseColors, baseNames, baseCaptions, islandTags, hiddenIslands, slabsOnly, dependencyRules, version }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groups = try c.decodeIfPresent([BoardGroup].self, forKey: .groups) ?? []
        slabs = try c.decodeIfPresent([Slab].self, forKey: .slabs) ?? []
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
        includedDirs = try c.decodeIfPresent(Set<String>.self, forKey: .includedDirs) ?? []
        basePins = try c.decodeIfPresent([String: String].self, forKey: .basePins) ?? [:]
        baseColors = try c.decodeIfPresent([String: String].self, forKey: .baseColors) ?? [:]
        baseNames = try c.decodeIfPresent([String: String].self, forKey: .baseNames) ?? [:]
        baseCaptions = try c.decodeIfPresent([String: String].self, forKey: .baseCaptions) ?? [:]
        islandTags = try c.decodeIfPresent([String: [String]].self, forKey: .islandTags) ?? [:]
        hiddenIslands = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenIslands) ?? []
        slabsOnly = try c.decodeIfPresent(Bool.self, forKey: .slabsOnly) ?? false
        dependencyRules = try c.decodeIfPresent(DependencyRuleSet.self, forKey: .dependencyRules) ?? DependencyRuleSet()
        // Clamp to THIS build's schema: if we load a NEWER file (dropping keys we can't decode) we must
        // NOT re-encode it still labeled with the newer version — that version-laundering defeated the
        // schema-newer write guard, so the older build would happily clobber the newer overlay.
        version = min(try c.decodeIfPresent(Int.self, forKey: .version) ?? 1, Self.schemaVersion)
    }
    // Sets encode as SORTED arrays (and `.sortedKeys` orders the dictionaries) so the encoded overlay is
    // byte-deterministic — required for the committable in-repo copy, where a spurious set-order shuffle
    // would show up as a git diff on every save.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(groups, forKey: .groups)
        try c.encode(slabs, forKey: .slabs)
        try c.encode(plateOffsets, forKey: .plateOffsets)
        try c.encode(plateRotations, forKey: .plateRotations)
        try c.encode(plateShapes, forKey: .plateShapes)
        try c.encode(excludedDirs.sorted(), forKey: .excludedDirs)
        try c.encode(includedDirs.sorted(), forKey: .includedDirs)
        try c.encode(basePins, forKey: .basePins)
        try c.encode(baseColors, forKey: .baseColors)
        try c.encode(baseNames, forKey: .baseNames)
        try c.encode(baseCaptions, forKey: .baseCaptions)
        if !islandTags.isEmpty { try c.encode(islandTags.mapValues { $0.sorted() }, forKey: .islandTags) }
        if !hiddenIslands.isEmpty { try c.encode(hiddenIslands.sorted(), forKey: .hiddenIslands) }
        if slabsOnly { try c.encode(true, forKey: .slabsOnly) }
        if !dependencyRules.isEmpty { try c.encode(dependencyRules, forKey: .dependencyRules) }
        try c.encode(writtenVersion, forKey: .version)
    }

    /// The concrete NodeIDs a group covers right now: its explicit members ∪ its rule's matches against the
    /// current graph. Rule-based membership is what lets a group survive file renames/additions and lets an
    /// agent define a group declaratively ("everything under src/domain", "all event functions").
    func effectiveMembers(of group: BoardGroup, in graph: CodeGraph) -> Set<String> {
        var ids = group.members
        if let rule = group.rule, !rule.isEmpty {
            let (matches, _) = graph.find(kind: rule.kind, query: rule.query, folders: rule.folders,
                                          importsModule: rule.importsModule, limit: 1_000_000)
            ids.formUnion(matches.map { $0.id })
        }
        return ids
    }

    /// The FILE paths a slab claims right now: its manually-added `members` ∪ its rule's matched files, minus
    /// `excluded`. Only `file:` nodes count (a slab is a placement of files). Returns repo-relative paths.
    func slabFiles(of slab: Slab, in graph: CodeGraph) -> Set<String> {
        var ids = slab.members
        if let rule = slab.rule, !rule.isEmpty {
            let (matches, _) = graph.find(kind: rule.kind, query: rule.query, folders: rule.folders,
                                          importsModule: rule.importsModule, limit: 1_000_000)
            ids.formUnion(matches.map { $0.id })
        }
        ids.subtract(slab.excluded)
        // keep only file nodes → their repo-relative paths
        return Set(ids.filter { $0.hasPrefix("file:") }.map { String($0.dropFirst("file:".count)) })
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
    // Sorted member ids → byte-deterministic encoding (see SceneOverlay.encode).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(members.sorted(), forKey: .members)
        try c.encodeIfPresent(rule, forKey: .rule)
        try c.encodeIfPresent(colorHex, forKey: .colorHex)
        try c.encode(collapsed, forKey: .collapsed)
        try c.encode(dx, forKey: .dx)
        try c.encode(dz, forKey: .dz)
        try c.encode(scatter, forKey: .scatter)
    }
}

/// A declarative membership predicate — mirrors the `find_nodes` filters so "find" and "group" share one
/// vocabulary. All nil = matches nothing (an empty rule contributes no members).
struct GroupRule: Codable, Equatable {
    var kind: NodeKind? = nil
    var query: String? = nil          // case-insensitive substring on name/path
    /// Repo-relative path prefixes: a node matches when it is under ANY of them (QA3-07 — one slab for closely related
    /// folders, e.g. Scene and Render). Saved as the plain string it always was when there is one, so no existing
    /// file changes; as a list only when there are several.
    var folders: [String] = []
    var importsModule: String? = nil  // files importing this module

    init(kind: NodeKind? = nil, query: String? = nil, under: String? = nil, importsModule: String? = nil) {
        self.init(kind: kind, query: query, folders: under.map { [$0] } ?? [], importsModule: importsModule)
    }
    init(kind: NodeKind? = nil, query: String? = nil, folders: [String], importsModule: String? = nil) {
        self.kind = kind; self.query = query; self.importsModule = importsModule
        var seen = Set<String>()
        self.folders = folders.filter { !$0.isEmpty && seen.insert($0).inserted }   // each once, in the order given
    }

    /// The folder, when there is exactly one (nil for none or several).
    var under: String? { folders.count == 1 ? folders[0] : nil }

    var isEmpty: Bool { kind == nil && query == nil && folders.isEmpty && importsModule == nil }

    private enum CodingKeys: String, CodingKey { case kind, query, under, importsModule }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let under = try c.decodeIfPresent(FolderList.self, forKey: .under)
        self.init(kind: try c.decodeIfPresent(NodeKind.self, forKey: .kind), query: try c.decodeIfPresent(String.self, forKey: .query),
                  folders: under?.values ?? [], importsModule: try c.decodeIfPresent(String.self, forKey: .importsModule))
    }
    func encode(to encoder: Encoder) throws {   // the synthesized order and omissions, so a one-folder rule is byte-identical
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(query, forKey: .query)
        if !folders.isEmpty { try c.encode(FolderList(folders), forKey: .under) }
        try c.encodeIfPresent(importsModule, forKey: .importsModule)
    }
}

/// One folder or several, as JSON writes them: `"src/a"` or `["src/a", "src/b"]` (QA3-07). One is written as the plain
/// string, so a file with a single folder reads and writes exactly as before.
struct FolderList: Codable, Equatable, Sendable {
    var values: [String]
    init(_ values: [String]) { self.values = values }
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let one = try? c.decode(String.self) { values = [one] } else { values = try c.decode([String].self) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if values.count == 1 { try c.encode(values[0]) } else { try c.encode(values) }
    }
}

/// A user-defined **slab**: a zone that places matching files on their own archipelago island. Files are
/// claimed by a `rule` (the same `GroupRule` vocabulary) and/or by hand (`members`); `excluded` kicks a file
/// off. The slab id doubles as its **plate key**, so the existing per-plate position (`plateOffsets[id]`),
/// shape (`plateShapes[id]`), and `move_plate`/`set_plate_shape` tools work on it unchanged. Persisted in the
/// overlay; never touches disk.
struct Slab: Codable, Equatable, Identifiable {
    var id: String                  // canonical "slab:<uuid>" — also the plate key
    var name: String
    var rule: GroupRule? = nil      // filter-based claim (kind/query/under/imports)
    var members: Set<String> = []   // files moved onto this slab by hand (canonical "file:…" ids)
    var excluded: Set<String> = []  // files removed by hand (a rule match the user kicked off)
    var colorHex: String? = nil     // slab tint (#RRGGBB); nil → a stable hashed colour
    var order: Int = 0              // priority: a file lands on the FIRST enabled slab (ascending) that claims it
    var enabled: Bool = true
    // Free-zone GEOMETRY (RTS-style) — the slab's own footprint, independent of its content / any folder.
    // The island renders here regardless of how many files it claims (so an empty slab is still visible),
    // and its files pack INSIDE this footprint. nil center = unplaced (placed at viewport centre on creation);
    // nil radius = the default zone size.
    var centerX: Float? = nil       // world-X of the zone centre
    var centerZ: Float? = nil       // world-Z of the zone centre
    var radius: Float? = nil        // zone radius (octagon/disc); files pack within it
    /// Positioned on purpose — by a drag, `move_plate` or `set_island` (C2). A placed slab is never moved by the layout:
    /// islands placed later or automatically keep clear of it, not it of them. Written only when true, so a layout
    /// file from before stays byte-identical.
    var placed = false
    /// The blueprint part this slab stands for (R2) — set only by `BlueprintProjection`, which owns its name, colour and
    /// rule. Written only when set, so a layout file without a blueprint stays byte-identical.
    var blueprintNode: String? = nil

    init(id: String, name: String, rule: GroupRule? = nil, members: Set<String> = [],
         excluded: Set<String> = [], colorHex: String? = nil, order: Int = 0, enabled: Bool = true,
         centerX: Float? = nil, centerZ: Float? = nil, radius: Float? = nil) {
        self.id = id; self.name = name; self.rule = rule; self.members = members
        self.excluded = excluded; self.colorHex = colorHex; self.order = order; self.enabled = enabled
        self.centerX = centerX; self.centerZ = centerZ; self.radius = radius
    }
    // Tolerant decode (only id/name required) so future fields never invalidate a persisted slab.
    enum CodingKeys: String, CodingKey { case id, name, rule, members, excluded, colorHex, order, enabled, centerX, centerZ, radius, placed, blueprintNode }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        rule = try c.decodeIfPresent(GroupRule.self, forKey: .rule)
        members = try c.decodeIfPresent(Set<String>.self, forKey: .members) ?? []
        excluded = try c.decodeIfPresent(Set<String>.self, forKey: .excluded) ?? []
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex)
        order = try c.decodeIfPresent(Int.self, forKey: .order) ?? 0
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        centerX = try c.decodeIfPresent(Float.self, forKey: .centerX)
        centerZ = try c.decodeIfPresent(Float.self, forKey: .centerZ)
        radius = try c.decodeIfPresent(Float.self, forKey: .radius)
        placed = try c.decodeIfPresent(Bool.self, forKey: .placed) ?? false
        blueprintNode = try c.decodeIfPresent(String.self, forKey: .blueprintNode)
    }
    // Sorted member/excluded ids → byte-deterministic encoding (see SceneOverlay.encode).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(rule, forKey: .rule)
        try c.encode(members.sorted(), forKey: .members)
        try c.encode(excluded.sorted(), forKey: .excluded)
        try c.encodeIfPresent(colorHex, forKey: .colorHex)
        try c.encode(order, forKey: .order)
        try c.encode(enabled, forKey: .enabled)
        try c.encodeIfPresent(centerX, forKey: .centerX)
        try c.encodeIfPresent(centerZ, forKey: .centerZ)
        try c.encodeIfPresent(radius, forKey: .radius)
        if placed { try c.encode(true, forKey: .placed) }
        try c.encodeIfPresent(blueprintNode, forKey: .blueprintNode)
    }
    static let keyPrefix = "slab:"
}

extension String {
    /// True if this plate key is a user SLAB (vs an auto "base:" island or a module). One place for the check
    /// that was scattered across move/resize/focus/toolbar sites.
    var isSlabKey: Bool { hasPrefix(Slab.keyPrefix) }
}
