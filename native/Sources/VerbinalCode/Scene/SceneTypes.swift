import simd

// What a click/hover resolves to — one case per strata element so every element is queryable.
enum HoverTarget {
    case function(FunctionSymbol)                                    // surface
    case file(String)                                               // surface file slab (path)
    case package(module: String, external: Bool, importers: Int)    // underground (one per package)
    case channel(ExternalChannel)                                   // sky
    case base(String)                                               // a whole base island's octagon slab (base id) — bases/archipelago layout
    /// Sculptural Super-Shape representing a grouped folder/subsystem of many files on an island slab.
    case cluster(island: String, path: String, fileCount: Int, loc: Int, role: String, canSubdivide: Bool)
    /// A district (a folder inside an island) on a dissected island: an exploded piece's plate, or the footprint of a
    /// neighbourhood on a big island. A backdrop: its buildings win.
    case district(island: String, path: String, files: Int)

    // Stable identity for hover coalescing.
    var hoverID: String {
        switch self {
        case .function(let f):                  return f.id
        case .file(let p):                      return "file:\(p)"
        case .package(let m, _, _):             return "pkg:\(m)"
        case .channel(let c):                   return "ch:\(c.rawValue)"
        case .base(let id):                     return id          // already "base:…"
        case .cluster(let i, let p, _, _, _, _): return "cluster:\(i)|\(p)"
        case .district(let i, let p, _):        return "district:\(i)|\(p)"
        }
    }
}

// One pickable instance, in global pick order. `shape`+`local` locate it in its
// per-class instance buffer (for highlight); mn/mx are its world AABB (for ray-pick).
struct PickEntry {
    let shape: ShapeClass
    let local: Int           // first instance in its class buffer
    let count: Int           // contiguous instances this pick owns (file stripes / resistor bands)
    let mn: SIMD3<Float>     // world AABB (LOOSE for a rotated pick — used by the cage/marquee, not the hit test)
    let mx: SIMD3<Float>
    let target: HoverTarget
    var backdrop: Bool = false   // the module plate slab: a fallback pick, yielded to ANY surface element
                                 // (file/function/package) on it — its loose rotated AABB must not shadow them
    /// For a pick on a ROTATED plate: the EXACT oriented box (the pick's original axis-aligned box + the
    /// inverse of the plate's world rotation). The ray test transforms the ray by `inv` and tests this box,
    /// so a tilted big shape's loose AABB can't swallow the small shapes beside it. nil ⇒ axis-aligned.
    var obb: PickOBB? = nil
}

struct PickOBB {
    let inv: simd_float4x4          // inverse of the plate's world rotation (about its centre)
    let mn: SIMD3<Float>            // the pick's ORIGINAL (un-rotated) box, in that local frame
    let mx: SIMD3<Float>
}

// A 3D line segment with an RGB color — the unit the EdgePass renders as a camera-facing
// ribbon (call-flow arcs on the surface, import risers underground, event beams to the sky).
struct LineSeg {
    let a: SIMD3<Float>
    let b: SIMD3<Float>
    let color: SIMD3<Float>
    /// This piece and the next are one line (an arc is a dozen pieces): what judges a line — the stage clip — keeps or
    /// drops it whole, never leaving the near half of a link hanging in the air. A copy that moves or tints a piece
    /// keeps it.
    var joinsNext = false
}

extension Array where Element == LineSeg {
    /// These pieces as ONE line: each joins the next.
    func joined() -> [LineSeg] {
        var out = self
        for i in out.indices.dropLast() { out[i].joinsNext = true }
        if let last = out.indices.last { out[last].joinsNext = false }
        return out
    }
}

// The three kinds of links, so they can be toggled independently for declutter.
enum LinkKind: String, Codable, CaseIterable, Sendable {
    case imports    // file → package risers (underground)
    case external   // function/file → channel beams (sky)
    case calls      // call-flow arcs (surface)
    case base       // bundled inter-base links (archipelago mode: island → island)
}

// The three spatial strata, toggleable on/off (hidden tiers aren't emitted, so they're also unpickable).
enum Tier: String, CaseIterable, Sendable {
    case sky          // channel anchors + beams
    case surface      // files / functions + call arcs + module containers
    case underground  // package resistors + import risers
}

// The top face of a file box (file view) or the top of a function-cluster region (function
// view) — where a graffiti spray decal is painted. `center` is world-space; halfX/halfZ are
// the face half-extents on X/Z, so the DecalPass can size and place the painted quad.
struct FileFace {
    var center: SIMD3<Float>   // var: the plate-rotation pass moves it so the caption rides a tumbled plate
    let halfX: Float
    let halfZ: Float
    var rotation: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 1)   // the plate's tumble (stored quat) → caption stays rigid on its box
}

// A default name decal sprayed under each underground package resistor (so you can tell the
// packages apart). `text` is already abbreviated for long module names.
struct PackageLabel {
    var center: SIMD3<Float>   // world point just below the resistor (var: rides a tumbled plate)
    var half: Float            // square half-extent (package: ignored, fixed size; slab caption: the on-board size)
    let text: String
    var rotation: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 1)   // the plate's tumble (stored quat) → label stays rigid on its package
    var faceUp: Bool = false   // false = package label under the board (reads from below); true = slab name caption floating ON its island (reads from above)
    var muted: Bool = false    // faceUp only: auto-base name (dim slate) vs user-authored name (bright) — a NAMED-by-me island still reads as "mine"
    var owner: String? = nil   // the plate key an island's name belongs to: it rides that island (drag, move) by KEY, not by position —
                               // an atlas label lies on the water beside its island, outside the footprint a position test would use
    var atlas: Bool = false    // printed on the water in front of its island (never under its buildings); turns to face the reader
}

// A custom slab's free-zone footprint (RTS-style): the island renders at THIS centre + radius regardless of
// how many files it claims, and its files pack inside. Decouples a slab's geometry from its content.
struct SlabZone: Equatable {
    var center: SIMD2<Float>
    var radius: Float
    var square: Bool = false   // a rect plate: its corners reach √2 × radius (IslandSeparation measures by them)
    /// The island's own height. A plate takes its height from its files; an EMPTY slab — a planned part of a new
    /// architecture, no code yet — has none, and stood on the water whatever height it was set to.
    var lift: Float = 0
}

// The full input to `BoardScene.build` — the 18 knobs that drive scene assembly, collapsed into one
// value so `build(_:)` reads as a single-argument pipeline. Field names + defaults mirror the original
// `build(...)` parameters exactly, so the behaviour is unchanged. (The legacy labelled-argument
// `build(repo:…)` is kept as a thin shim that just packs these fields and delegates.)
struct BoardBuildRequest {
    var repo: RepoModel
    var functionsByFile: [String: [FunctionSymbol]]
    var importsByFile: [String: [ImportSpec]]
    var callEdges: [CallEdge]
    var externalRefs: [ExternalRef]
    var legend: BoardLegend = .default
    var offsets: [String: SIMD2<Float>] = [:]            // file path → XZ rearrange offset (groups)
    var visibleTiers: Set<Tier> = Set(Tier.allCases)
    var paradigmHue: Bool = false
    var platesActive: Bool = false                       // plates / galaxy layout → render a base slab per module
    var elevations: [String: Float] = [:]                // file path → Y lift, so plates float in 3D (galaxy)
    var plateShape: PlateShape = .octagon                // DEFAULT foundational base shape: octagon (was rect); rect / circle still selectable
    var plateShapes: [String: PlateShape] = [:]          // per-module shape override (one plate ≠ the rest)
    var plateColors: [String: SIMD3<Float>] = [:]        // per-key slab tint override (user slabs); else the hashed district colour
    var plateCaptions: [String: String] = [:]            // per-key on-board NAME (user slabs + renamed bases) → sprayed big on the island floor
    var plateAutoCaptions: [String: String] = [:]        // per-key DEFAULT island name (un-renamed auto-bases) → painted muted, so the map is readable on first load
    var plateSubcaptions: [String: String] = [:]         // per-key floor CAPTION — a smaller second line sprayed UNDER the name
    var slabZones: [String: SlabZone] = [:]              // free-zone GEOMETRY per slab key: the footprint is THIS (centre+radius), not the file bbox — so an empty slab still renders + files pack inside
    var baseOf: [String: String] = [:]                   // file path → plate KEY override (bases / archipelago mode):
                                                         // groups files into ISOLATED BASES instead of top-level modules.
                                                         // Empty ⇒ key plates by top-level directory (the default).
    var baseLinks: [BaseLink] = []
    var linkVerdicts: [String: Int] = [:]                // C7: "from\tto" → -1 breaks a rule, 0 no rule, 1 allowed; empty = the inferred colouring                       // bundled inter-base dependency links (from/to = base ids =
                                                         // plate keys, weight) → island-to-island ribbons. Empty ⇒ none.
    var hiddenIslands: Set<String> = []                  // islands not drawn at all (C5): laid out with the rest, so hiding one moves nothing
    var collapsedBases: Set<String> = []                 // LOD: base ids whose member glyphs are HIDDEN — the island
                                                         // shows only its bare octagon slab + links (overview level).
    var hubBases: Set<String> = []                       // clustering-flagged hubs → quiet visual primacy (the code heart)
    var dimmedBases: Set<String> = []                    // non-code islands (docs/static) → desaturated supporting terrain
    /// Islands whose files have not been read yet (a federation parses an island when it is entered): their functions
    /// are UNKNOWN, not absent — so in the function view their files still stand as file buildings instead of the flat
    /// "no functions" floor tile (Chromium's whole board read as a grey plain in the default view).
    var unreadIslands: Set<String> = []
    /// Dissect ▸ Explode: this island is drawn taken apart into its districts (DissectLayout). Layout only.
    var explodeIsland: String? = nil
    /// …and these of its districts (each inside the one before) taken apart in turn.
    var explodeChain: [String] = []
    /// The dissected island, and the folder on it (`""`: the whole island) whose districts are pickable as footprints —
    /// where they are compact neighbourhoods (a big island's packing) rather than pieces on their own plates.
    var districtPicks: (island: String, scope: String)? = nil
    var focusedModule: String? = nil                     // selected plate → it pops, the others mute (dim & desaturate)
    var rotations: [String: simd_quatf] = [:]            // module → world-space tumble quaternion (yaw/pitch/roll)
    var waterNames: Bool = true                          // letter island names on the water — only where there IS water under them (B2)
    var blueprintShells: [String: BlueprintShell] = [:]  // slab key → the planned part's ghost standing on it (Blueprint Mode, R2)
    var blueprintPlatforms: [BlueprintPlatform] = []     // high-level container districts (Frontend, Backend, Data…) rendered as 3D architectural platforms
    var mode: ViewMode
    var globalTreemap: GlobalTreemap? = nil               // the repo-wide treemap, precomputed once per file list;
                                                         // used only if it `matches` `repo`, else computed here
    /// Memoized function construct classifications from `AppModel.classifications` (keyed on `analysisVersion`),
    /// avoiding redundant `ConstructClassifier.classifyAll` work across layout/collapse/selection rebuilds.
    var precomputedClassifications: [String: Classification]? = nil
    /// Precomputed O(islands) centers for aggregated District Overview: when all files sit on collapsed islands and
    /// no user slab zones exist, `BoardScene.computeLayout` bypasses the repo-wide treemap and per-file offset dicts.
    var collapsedPlateCenters: [String: SIMD2<Float>] = [:]
    /// Semantic Cluster Super-Shapes configuration for large repos (> 1,500 files): renders sculptural per-folder
    /// buildings on collapsed islands instead of bare empty slabs, and supports recursive Ungroup ↔ Regroup.
    var clusterConfig: CodeClusterConfig? = nil
    /// Open-world 3-ring spatial streaming selection around the camera focus (nil on small repos & golden tests).
    /// Zone 0 (`activeIslands`) renders full detail, Zone 1 (`horizonIslands`) renders 1 bare silhouette slab each,
    /// and Zone 2 (all other islands) is omitted completely while remaining navigable via the Minimap.
    var streamingSelection: StreamingSelection? = nil
    /// Precomputed O(islands) World Atlas for zero-file-scan streamed rebuilds (< 1 ms on 507k-file Chromium).
    var streamedAtlas: WorldAtlas? = nil
    /// Precomputed per-island Super-Shape clusters + ungrouped loose files for active Zone 0 islands only.
    var precomputedClusters: [String: (clusters: [CodeCluster], looseFiles: [FileEntry])]? = nil
    /// Per-plate Y elevation overrides (`overlay.plateOffsets[key].y`), avoiding 500k per-file elevation scans.
    var plateElevations: [String: Float] = [:]
}

// The renderable board: instances grouped by shape class (one draw call each), the pick
// table, the file/dir region outlines, and the strata connector segments.
/// A soft additive light-pool hugging a floating plate's base — anchors it in the void (the "grounded"
/// cue) without a real ground plane. `posRadius` = world centre (xyz) + radius (w); `color` = rgb glow.
struct PlateGlow { var posRadius: SIMD4<Float>; var color: SIMD4<Float> }

/// A high-level Blueprint Container rendered in 3D: either an expanded architectural floor platform enclosing its
/// child components (C4 Level 2) or a sculpted district monolith representing the collapsed subsystem (C4 Level 1).
struct BlueprintPlatform: Equatable {
    var id: String
    var name: String
    var subtitle: String
    var color: SIMD3<Float>
    var minX: Float
    var maxX: Float
    var minZ: Float
    var maxZ: Float
    var y: Float
    var collapsed: Bool
    var childCount: Int
    var shape: PlateShape = .rect
    var scale: Float = 1.0
    var centerX: Float { (minX + maxX) * 0.5 }
    var centerZ: Float { (minZ + maxZ) * 0.5 }
    var width: Float { maxX - minX }
    var depth: Float { maxZ - minZ }

    /// Shared XZ mesh/trim footprint scale for each `PlateShape` (DRY between `BoardScene.emitBlueprintPlatforms` and
    /// `BoardViewport.rebuildGroupOutlines`): octagon expands by `1.10×` (apothem `cos(π/8)` aligns flat walls with
    /// the bounding rect) and circle expands by `1.16×` so member nodes stay cleanly enclosed inside rounded rims.
    var footprintScaleXZ: (x: Float, z: Float) {
        switch shape {
        case .rect:    return (width, depth)
        case .octagon: return (width * 1.10, depth * 1.10)
        case .circle:  return (width * 1.16, depth * 1.16)
        }
    }
}

struct BuiltBoard {
    var instancesByClass: [ShapeClass: [GPUInstance]]
    var picks: [PickEntry]
    var pickIsland: [String?] = []   // parallel to `picks`: each pick's ISLAND key (slab/base) — the explicit slab→children membership the live drag traverses
    var fileRegions: [Rect]
    var dirRegions: [Rect]
    var segments: [LineSeg] = []
    var segmentsByKind: [LinkKind: [LineSeg]] = [:]    // for per-kind link declutter toggles
    var linksBySelectable: [String: [LineSeg]] = [:]   // function id / file path → its links (focus)
    var fileFaces: [String: FileFace] = [:]            // file path → top-face placement (spray decal)
    var packageLabels: [PackageLabel] = []             // default name decals under package resistors
    var plateCenters: [String: SIMD3<Float>] = [:]     // module → plate world centre (camera re-frames here on select)
    var plateBounds: [String: Rect] = [:]              // module → plate footprint; the live drag uses the SAME
                                                       // territory the build rotates/moves, so nothing freezes
    var plateGlows: [PlateGlow] = []                   // a soft glow-pool under each plate (anchors floating plates)
    var pieces: [DissectPiece] = []                    // an exploded island's districts, each on its own plate
    /// Pick index → the folder it belongs to, for a plate that picks as its island but stands for part of a folder: the
    /// loose files' and the leftovers' pieces (`…/·files`, `…/·rest`). A district stage keeps the ones of its own folder
    /// (the user, 2026-12-10: "where is a foundation under that slab?" — the loose files stood on nothing).
    var pickFolder: [Int: String] = [:]
    var explodedBounds: [String: Rect] = [:]           // an exploded island's whole footprint (its pieces too) — the fit

    static let empty = BuiltBoard(instancesByClass: [:], picks: [], fileRegions: [], dirRegions: [])
}
