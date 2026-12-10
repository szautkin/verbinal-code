import Foundation
import simd

// Builds the three-strata board:
//  • SURFACE  (y ≥ 0): functions as shaped/colored glyphs grouped in file regions; cross-file
//                       call-flow arcs (the app flow).
//  • UNDERGROUND (y < 0): ONE resistor per package (color-band code from its name), with a link
//                       from every file that imports it ("packages = mains from beyond the city").
//  • SKY      (y > top): channel anchors (user-event / network / storage / console / timer);
//                       entry/event functions and external-call sinks beam up to them.
// Every element is pickable so it has a hover card. Constants come from `Glossary`.
enum BoardScene {

    /// Geometry caps so large repos don't explode link counts (a 853-file repo produced 2.7M
    /// segments before these). `maxFlowPairs` bounds the deduped cross-file overview arcs drawn by
    /// default; `maxSelectionArcEdges` bounds the per-function arcs built for pick-highlighting.
    private static let maxFlowPairs = 4_000
    private static let maxSelectionArcEdges = 40_000

    /// Legacy labelled-argument entry point. Kept as a thin shim so existing call sites (tests + any
    /// other caller) compile unchanged; it just packs the 18 knobs into a `BoardBuildRequest` and runs the
    /// real pipeline below. New code should build a `BoardBuildRequest` and call `build(_:)` directly.
    static func build(repo: RepoModel,
                      functionsByFile: [String: [FunctionSymbol]],
                      importsByFile: [String: [ImportSpec]],
                      callEdges: [CallEdge],
                      externalRefs: [ExternalRef],
                      legend: BoardLegend = .default,
                      offsets: [String: SIMD2<Float>] = [:],   // file path → XZ rearrange offset (groups)
                      visibleTiers: Set<Tier> = Set(Tier.allCases),
                      paradigmHue: Bool = false,
                      platesActive: Bool = false,   // plates / galaxy layout → render a base slab per module
                      elevations: [String: Float] = [:],   // file path → Y lift, so plates float in 3D (galaxy)
                      plateShape: PlateShape = .octagon,    // DEFAULT foundational base shape: octagon; rect / circle still selectable
                      plateShapes: [String: PlateShape] = [:],  // per-module shape override (one plate ≠ the rest)
                      baseOf: [String: String] = [:],       // file path → plate-key override (bases/archipelago mode)
                      baseLinks: [BaseLink] = [],           // bundled inter-base links (island → island ribbons)
                      collapsedBases: Set<String> = [],     // LOD: bases whose member glyphs are hidden (bare slab)
                      focusedModule: String? = nil,         // selected plate → it pops, the others mute (dim & desaturate)
                      rotations: [String: simd_quatf] = [:], // module → world-space tumble quaternion (yaw/pitch/roll)
                      mode: ViewMode) -> BuiltBoard {
        build(BoardBuildRequest(repo: repo, functionsByFile: functionsByFile, importsByFile: importsByFile,
                                callEdges: callEdges, externalRefs: externalRefs, legend: legend, offsets: offsets,
                                visibleTiers: visibleTiers, paradigmHue: paradigmHue, platesActive: platesActive,
                                elevations: elevations, plateShape: plateShape, plateShapes: plateShapes,
                                baseOf: baseOf, baseLinks: baseLinks, collapsedBases: collapsedBases,
                                focusedModule: focusedModule, rotations: rotations, mode: mode))
    }

    /// Assemble the full board from one request. Reads as a short ordered pipeline:
    ///   1. `computeLayout`        — treemap cells, role/paradigm classification, fan-in, plate datum.
    ///   2. `classifyAndEmitTiers` — surface glyphs/slabs, plate bases, underground packages, sky, call-flow.
    ///   3. `applyPlateRotations`  — one post-pass that tumbles each rotated plate's whole column.
    /// Each step mutates a shared `BuildState` (the accumulators + the add/emit helpers). Pure refactor of
    /// the former inline body — the produced `BuiltBoard` is byte-for-byte identical (golden-test-locked).
    static func build(_ request: BoardBuildRequest) -> BuiltBoard {
        // The selected plate's slab is highlighted (in emitPlateSlabs); the UNSELECTED plates dim via a smooth
        // shader fade keyed on `focusRect` + `focusDim` (applyFocusDim) — so colours stay full in the build.
        var layout = computeLayout(request)   // EVERY island laid out — hiding one never moves another (C5)
        let r = hiding(request, &layout)
        let state = BuildState()
        classifyAndEmitTiers(r, layout, into: state)
        if r.platesActive { applyPlateRotations(r, layout, in: state) }
        return state.finish(request: r, layout: layout)
    }

    /// Hidden islands (C5) leave the drawing, not the layout: their glyphs are skipped like a collapsed island's,
    /// their plates leave the plan, and every link, import and channel that touches one of their files goes with them.
    private static func hiding(_ request: BoardBuildRequest, _ layout: inout LayoutPlan) -> BoardBuildRequest {
        let hidden = request.hiddenIslands
        guard !hidden.isEmpty else { return request }
        var r = request
        func hiddenFile(_ p: String) -> Bool { r.baseOf[p].map(hidden.contains) ?? false }
        var fileOfFunction: [String: String] = [:]
        for (path, fns) in r.functionsByFile { for f in fns { fileOfFunction[f.id] = path } }
        func hiddenFunction(_ id: String) -> Bool { fileOfFunction[id].map(hiddenFile) ?? false }
        r.collapsedBases.formUnion(hidden)
        r.callEdges = r.callEdges.filter { !hiddenFunction($0.fromID) && !hiddenFunction($0.toID) }
        r.externalRefs = r.externalRefs.filter { !hiddenFunction($0.functionID) }
        r.importsByFile = r.importsByFile.filter { !hiddenFile($0.key) }
        r.baseLinks = r.baseLinks.filter { !hidden.contains($0.from) && !hidden.contains($0.to) }
        for key in hidden {
            layout.plateBounds[key] = nil; layout.plateCenters[key] = nil
            layout.plateRadius[key] = nil; layout.moduleElevation[key] = nil
        }
        return r
    }

    // MARK: build pipeline

    /// The deterministic per-build inputs derived from the request, computed once up front and shared by
    /// every tier: the board geometry, treemap cells, tier-visibility flags, role/paradigm classifications,
    /// call fan-in, and (in plate mode) the per-module plate datum (footprints/elevations/centres + the
    /// disc-packed cells for round plates). Pure — emits no instances.
    private struct LayoutPlan {
        let board: Float
        let depth: Float
        let fileCells: [(FileEntry, Rect)]
        let dirRegions: [(String, Rect, Int)]
        let showSky: Bool
        let showSurface: Bool
        let showUnder: Bool
        let classifications: [String: Classification]
        let modulePara: [String: Paradigm]
        let fanIn: [String: Int]
        let shapeOf: (String) -> PlateShape
        var discRects: [String: Rect]       // file path → disc-packed cell (round plates only)
        var plateRadius: [String: Float]    // module → disc radius (round slab is sized to this)
        var plateBounds: [String: Rect]     // module → bounding rect of its laid-out files (plate slab)
        var moduleElevation: [String: Float] // module → Y lift, so its plate slab floats with its files
        var plateCenters: [String: SIMD3<Float>] // module → plate world centre (camera re-frames here on select)
        var pieces: [DissectPiece] = []          // Dissect ▸ Explode: the island's districts, each on its own plate
        var fileLift: [String: Float] = [:]      // …whose files float with their piece
        var explodedBounds: [String: Rect] = [:] // …and the whole exploded footprint (the camera's fit)
    }

    private static func computeLayout(_ r: BoardBuildRequest) -> LayoutPlan {
        let board = Glossary.boardSize
        let depth = Glossary.undergroundDepth
        let boardRect = Rect(x: -board / 2, z: -board / 2, w: board, d: board)
        let atlasFast = r.streamedAtlas != nil && r.platesActive
        let allFilesCollapsed = atlasFast || (!r.collapsedBases.isEmpty && !r.repo.files.isEmpty
            && r.repo.files.allSatisfy { r.baseOf[$0.path].map(r.collapsedBases.contains) ?? false })
        let fastAggregated = atlasFast || (allFilesCollapsed && r.platesActive && !r.collapsedPlateCenters.isEmpty)
        let (fileCells, dirRegions): ([(FileEntry, Rect)], [(String, Rect, Int)])
        if fastAggregated {
            fileCells = []; dirRegions = []
        } else {
            (fileCells, dirRegions) = r.globalTreemap.flatMap { $0.matches(r.repo) ? ($0.cells, $0.regions) : nil }
                ?? TreemapLayout.compute(files: r.repo.files, rect: boardRect)
        }
        // Hidden tiers aren't emitted. Cross-tier links auto-skip: their endpoint positions only exist
        // when both endpoints' tiers are emitted (a riser needs its file; a beam needs its function).
        let showSky = r.visibleTiers.contains(.sky)
        let showSurface = r.visibleTiers.contains(.surface)
        let showUnder = r.visibleTiers.contains(.underground)

        // Skip per-function classification & fan-in when every file sits on a collapsed island (District Overview),
        // or reuse the memoized `precomputedClassifications` from AppModel when supplied.
        let classifications: [String: Classification] = allFilesCollapsed
            ? [:]
            : (r.precomputedClassifications ?? ConstructClassifier.classifyAll(
                functionsByFile: r.functionsByFile, callEdges: r.callEdges, externalRefs: r.externalRefs))
        // Hue = paradigm (§5): classify each module's paradigm (only when the tint is on) → a per-function hue.
        let modulePara: [String: Paradigm] = (r.paradigmHue && !allFilesCollapsed)
            ? ParadigmClassifier.classifyModules(functionsByFile: r.functionsByFile, importsByFile: r.importsByFile,
                                                 classifications: classifications)
            : [:]
        // Scale ∝ √(loc·fanIn) (§4 magnitude): a heavily-depended-on function stands taller.
        var fanIn: [String: Int] = [:]
        if !allFilesCollapsed {
            for e in r.callEdges { fanIn[e.toID, default: 0] += 1 }
        }

        // The shape is per-module: `plateShapes[mod]` overrides the global `plateShape` default, so one
        // plate can be round while the rest stay square.
        let plateShapes = r.plateShapes, plateShape = r.plateShape
        let shapeOf: (String) -> PlateShape = { plateShapes[$0] ?? plateShape }

        var plan = LayoutPlan(board: board, depth: depth, fileCells: fileCells, dirRegions: dirRegions,
                              showSky: showSky, showSurface: showSurface, showUnder: showUnder,
                              classifications: classifications, modulePara: modulePara, fanIn: fanIn,
                              shapeOf: shapeOf, discRects: [:], plateRadius: [:], plateBounds: [:],
                              moduleElevation: [:], plateCenters: [:])

        // ── Per-module plate datum (the foundation) ─────────────────────────────────────────
        // Each plate is a module's full vertical territory: its surface boxes ride on the slab, its
        // imported packages hang below it, its outside-world channels float above it. We fix the
        // footprint + elevation here, before the tiers, so all three anchor to the same per-plate origin
        // and travel together when a plate is moved/elevated. Independent of which tiers are visible.
        // Round plates (circle / octagon) re-pack their files into a DISC so the boxes fill the shape
        // instead of sitting in a rectangle the round slab merely circumscribes (the empty-corner problem).
        if r.platesActive {
            let totalLOC = r.streamedAtlas?.totalLOC ?? r.repo.files.reduce(0) { $0 + $1.loc }
            let unit = Self.unitArea(totalLoc: totalLOC)
            var fastFilesBySlab: [String: [(path: String, loc: Int)]] = [:]
            if let atlas = r.streamedAtlas {
                // O(visible islands) datum directly from the cached WorldAtlas: zero 500k file scans!
                let stream = r.streamingSelection
                for e in atlas.entries {
                    let mod = e.id
                    if r.hiddenIslands.contains(mod) { continue }
                    if let stream, r.slabZones[mod] == nil, !stream.containsVisible(mod) { continue }
                    let elev = r.plateElevations[mod] ?? 0
                    let R = e.radius
                    plan.moduleElevation[mod] = elev
                    if shapeOf(mod) != .rect { plan.plateRadius[mod] = R }
                    plan.plateBounds[mod] = Rect(x: e.center.x - R, z: e.center.y - R, w: 2 * R, d: 2 * R)
                    plan.plateCenters[mod] = SIMD3<Float>(e.center.x, elev + 1.5, e.center.y)
                }
            } else if fastAggregated {
                // O(islands)-memory District Overview datum: one linear scan accumulates (area, maxSide, count) per
                // collapsed island with zero 500k-file treemap, offset dictionary, or moduleFiles array allocations.
                // When spatial streaming is active, Zone 2 (culled) islands are skipped right here!
                let stream = r.streamingSelection
                var areaByMod: [String: Float] = [:]
                var maxSideByMod: [String: Float] = [:]
                var countByMod: [String: Int] = [:]
                var elevByMod: [String: Float] = [:]
                for file in r.repo.files {
                    let mod = r.baseOf[file.path] ?? ParadigmClassifier.module(of: file.path)
                    let isUserSlab = r.slabZones[mod] != nil
                    if let stream, !isUserSlab, !stream.containsVisible(mod) { continue }
                    if isUserSlab { fastFilesBySlab[mod, default: []].append((file.path, file.loc)) }
                    let s = Self.locSide(loc: file.loc, unitArea: unit)
                    areaByMod[mod, default: 0] += s * s
                    maxSideByMod[mod] = max(maxSideByMod[mod] ?? 0, s)
                    countByMod[mod, default: 0] += 1
                    if let ev = r.elevations[file.path] { elevByMod[mod] = ev }
                }
                for (mod, count) in countByMod {
                    let c = r.collapsedPlateCenters[mod] ?? .zero
                    let elev = elevByMod[mod] ?? 0
                    let R = Self.discPlateRadius(area: areaByMod[mod] ?? 0, maxSide: maxSideByMod[mod] ?? 0, count: count)
                    plan.moduleElevation[mod] = elev
                    if shapeOf(mod) != .rect { plan.plateRadius[mod] = R }
                    plan.plateBounds[mod] = Rect(x: c.x - R, z: c.y - R, w: 2 * R, d: 2 * R)
                    plan.plateCenters[mod] = SIMD3<Float>(c.x, elev + 1.5, c.y)
                }
            } else {
                // Re-lay round modules as discs + fix each plate's footprint/elevation/centre. Pure layout
                // (no instances) so the surface, hanging packages, and sky channels all anchor to one origin.
                computePlateDatum(fileCells: fileCells, offsets: r.offsets, elevations: r.elevations, shapeOf: shapeOf,
                                  baseOf: r.baseOf, collapsed: r.collapsedBases, unitArea: unit,
                                  plateBounds: &plan.plateBounds, moduleElevation: &plan.moduleElevation,
                                  plateCenters: &plan.plateCenters, discRects: &plan.discRects, plateRadius: &plan.plateRadius)
            }
            // Slab FREE-ZONES override the content-derived footprint: the island sits at the slab's OWN
            // centre, at the user's radius AS A MINIMUM — the island grows when its content needs the room
            // (files keep their global √LOC size; they never scale to fill the zone). computePlateDatum
            // above sized round plates from the file bbox — for a slab we replace that with its zone geometry.
            for (key, zone) in r.slabZones {
                let round = shapeOf(key) != .rect
                let files: [(path: String, loc: Int)] = fastAggregated
                    ? (fastFilesBySlab[key] ?? [])
                    : fileCells.compactMap { (fc, _) -> (path: String, loc: Int)? in
                        (r.baseOf[fc.path] ?? ParadigmClassifier.module(of: fc.path)) == key ? (fc.path, fc.loc) : nil
                    }
                let R = Self.slabPlateRadius(files, zone: zone.radius, unitArea: unit)
                plan.plateBounds[key] = Rect(x: zone.center.x - R, z: zone.center.y - R, w: 2 * R, d: 2 * R)
                plan.plateRadius[key] = round ? R : nil
                let elev = plan.moduleElevation[key] ?? zone.lift   // an empty slab stands at its own height
                plan.moduleElevation[key] = elev
                plan.plateCenters[key] = SIMD3<Float>(zone.center.x, elev + 1.5, zone.center.y)
                if round {
                    for (p, rr) in Self.discPack(files, center: zone.center,
                                                 radius: Self.slabPackRadius(files, zone: zone.radius, unitArea: unit),
                                                 unitArea: unit) { plan.discRects[p] = rr }
                }
            }
            // Enforce Zone 2 culling on non-fastAggregated paths (e.g. when one island is expanded on a large repo):
            // drop plates outside Zone 0 + Zone 1 while always preserving Blueprint slabs & containers.
            if let stream = r.streamingSelection, !fastAggregated {
                for key in Array(plan.plateBounds.keys) {
                    if key.hasPrefix("container:") || r.blueprintShells[key] != nil || r.slabZones[key] != nil { continue }
                    if !stream.containsVisible(key) {
                        plan.plateBounds[key] = nil; plan.plateCenters[key] = nil
                        plan.plateRadius[key] = nil; plan.moduleElevation[key] = nil
                    }
                }
            }
            if let ex = r.explodeIsland, !r.collapsedBases.contains(ex) { explode(ex, r, plan: &plan, unitArea: unit) }
        }
        return plan
    }

    /// Dissect ▸ Explode: re-lay `island`'s files as pieces — one per district, each disc-packed on its own plate and set
    /// out around the island (DissectLayout); a district on `r.explodeChain` is itself taken apart, and so on down. Files,
    /// functions, links and labels all follow their cells.
    private static func explode(_ island: String, _ r: BoardBuildRequest, plan: inout LayoutPlan, unitArea unit: Float) {
        guard let plate = plan.plateBounds[island] else { return }
        var files: [(path: String, loc: Int)] = []
        var at: [String: SIMD2<Float>] = [:]
        for (fe, raw) in plan.fileCells where (r.baseOf[fe.path] ?? ParadigmClassifier.module(of: fe.path)) == island {
            files.append((fe.path, fe.loc))
            let rect = plan.discRects[fe.path]
                ?? r.offsets[fe.path].map { Rect(x: raw.x + $0.x, z: raw.z + $0.y, w: raw.w, d: raw.d) } ?? raw
            at[fe.path] = SIMD2(rect.centerX, rect.centerZ)
        }
        guard files.count > 1 else { return }
        let root = pieceTree(files, key: island, chain: r.explodeChain[...], at: at, unit: unit)
        guard !root.children.isEmpty else { return }
        let base = plan.moduleElevation[island] ?? 0
        var bounds = plate
        func place(_ node: PieceNode, _ center: SIMD2<Float>, _ level: Int) {
            guard node.children.isEmpty else {
                for (child, rel) in node.children { place(child, center + rel, level + 1) }
                return
            }
            let lift = DissectLayout.lift * Float(level)
            for (p, rr) in discPack(node.files, center: center, radius: discContentRadius(node.files, unitArea: unit), unitArea: unit) {
                plan.discRects[p] = rr
                plan.fileLift[p] = lift
            }
            var folders = 0   // the leftovers' label counts the folders they hold
            if node.key.hasSuffix("·rest") {
                let parent = node.key.split(separator: "/").dropLast().joined(separator: "/")
                folders = Set(node.files.compactMap { f -> Substring? in
                    let comps = (parent.isEmpty ? Substring(f.path) : f.path.dropFirst(parent.count + 1)).split(separator: "/")
                    return comps.count > 1 ? comps[0] : nil
                }).count
            }
            plan.pieces.append(DissectPiece(island: island, key: node.key, name: DissectLayout.name(ofPiece: node.key, folders: folders),
                                            files: node.files.count, center: center, radius: node.radius, top: base + lift))
            bounds = unionRect(bounds, Rect(x: center.x - node.radius, z: center.y - node.radius, w: 2 * node.radius, d: 2 * node.radius))
        }
        place(root, SIMD2(plate.centerX, plate.centerZ), 0)
        plan.pieces.sort { $0.key < $1.key }
        plan.explodedBounds[island] = bounds
    }

    /// One node of an exploded island: a leaf is a piece (its files packed on its own plate); an inner node is a district
    /// taken apart, its children ringed around its middle (`rel` from it). `radius`: the room it needs.
    private struct PieceNode {
        let key: String
        let files: [(path: String, loc: Int)]
        let radius: Float
        var children: [(PieceNode, SIMD2<Float>)] = []
    }

    /// `files` (all of `key`) taken apart into their districts, the one on `chain`'s head taken apart in turn.
    private static func pieceTree(_ files: [(path: String, loc: Int)], key: String, chain: ArraySlice<String>,
                                  at: [String: SIMD2<Float>], unit: Float) -> PieceNode {
        let leaf = PieceNode(key: key, files: files, radius: discPlateRadius(files, unitArea: unit))
        let districtOf = DissectLayout.districts(of: files.map(\.path))
        var groups: [String: [(path: String, loc: Int)]] = [:]
        for f in files { groups[districtOf[f.path] ?? "·files", default: []].append(f) }
        guard groups.count > 1 else { return leaf }
        var mid = SIMD2<Float>.zero
        for f in files { mid += at[f.path] ?? .zero }
        mid /= Float(files.count)
        let spread = sqrt(files.reduce(Float(0)) { $0 + simd_length_squared((at[$1.path] ?? mid) - mid) } / Float(files.count))
        var children: [String: PieceNode] = [:]
        var specs: [(key: String, radius: Float, files: Int, angle: Float?)] = []
        for k in groups.keys.sorted() {
            let fs = groups[k]!
            let child = chain.first == k ? pieceTree(fs, key: k, chain: chain.dropFirst(), at: at, unit: unit)
                                         : PieceNode(key: k, files: fs, radius: discPlateRadius(fs, unitArea: unit))
            children[k] = child
            var m = SIMD2<Float>.zero
            for f in fs { m += at[f.path] ?? mid }
            let d = m / Float(fs.count) - mid
            // A district that lay all over its parent (a small island packs by size, not folder) has no direction.
            specs.append((k, child.radius, fs.count, simd_length(d) > spread * 0.15 ? atan2(d.y, d.x) : nil))
        }
        let gap = max(1.5, (specs.map(\.radius).max() ?? 1) * 0.25)
        let rel = DissectLayout.arrange(specs, center: .zero, gap: gap)
        var node = PieceNode(key: key, files: files,
                             radius: specs.map { simd_length(rel[$0.key] ?? .zero) + $0.radius }.max() ?? leaf.radius)
        node.children = specs.compactMap { sp in children[sp.key].map { ($0, rel[sp.key] ?? .zero) } }
        return node
    }

    /// The mutable accumulators (and the add/emit helpers over them) shared across the tier-emit phases and
    /// the rotation pass. A reference type so the existing `emit*` helpers can keep their closure-based
    /// `addInstance`/`addPick` parameters unchanged. `finish` packs it into the final `BuiltBoard`.
    private final class BuildState {
        var byClass: [ShapeClass: [GPUInstance]] = [:]
        var picks: [PickEntry] = []
        var fileRegions: [Rect] = []
        var segments: [LineSeg] = []
        var positions: [String: SIMD3<Float>] = [:]    // function id → top-centre (edge endpoint)
        var fileCenter: [String: SIMD3<Float>] = [:]    // file path → surface centre
        var filePos: [String: SIMD3<Float>] = [:]       // file path → top centre (file-mode links)
        var fileFaces: [String: FileFace] = [:]         // file path → top-face placement (spray decal)
        var linksBySelectable: [String: [LineSeg]] = [:] // function id / file path → its own links (focus)
        var plateGlows: [PlateGlow] = []                 // soft light-pool under each plate (anchors floating plates)
        var packageLabels: [PackageLabel] = []
        var afterImports = 0   // [0..<afterImports] = import risers (link-kind tagging)
        var afterExternal = 0  // [afterImports..<afterExternal] = sky beams
        var afterCalls = 0     // [afterExternal..<afterCalls] = call arcs; [afterCalls...] = inter-base bundles

        func addInstance(_ shape: ShapeClass, _ inst: GPUInstance) -> Int {
            let local = byClass[shape]?.count ?? 0
            byClass[shape, default: []].append(inst)
            return local
        }
        func addPick(_ shape: ShapeClass, _ local: Int, _ mn: SIMD3<Float>, _ mx: SIMD3<Float>, _ target: HoverTarget, _ count: Int = 1) {
            picks.append(PickEntry(shape: shape, local: local, count: count, mn: mn, mx: mx, target: target))
        }
        // The module plate slab registers as a BACKDROP pick: it yields to any surface element on it, so a
        // rotated plate's loose pick AABB can't shadow the functions/files/packages riding it (double-click
        // a function still resolves to the function, not the plate's representative file).
        var pickFolder: [Int: String] = [:]   // see BuiltBoard.pickFolder
        func addBackdropPick(_ shape: ShapeClass, _ local: Int, _ mn: SIMD3<Float>, _ mx: SIMD3<Float>, _ target: HoverTarget, _ count: Int = 1) {
            picks.append(PickEntry(shape: shape, local: local, count: count, mn: mn, mx: mx, target: target, backdrop: true))
        }
        func emit(_ shape: ShapeClass, _ inst: GPUInstance,
                  _ mn: SIMD3<Float>, _ mx: SIMD3<Float>, _ target: HoverTarget) {
            addPick(shape, addInstance(shape, inst), mn, mx, target)
        }

        func finish(request: BoardBuildRequest, layout: LayoutPlan) -> BuiltBoard {
            // Tag segments by kind (range-based — avoids threading a kind through every emit site).
            assert(afterCalls >= afterExternal)   // afterCalls is set to segments.count after every append
            let callsEnd = afterCalls
            let segmentsByKind: [LinkKind: [LineSeg]] = [
                .imports:  Array(segments[0..<afterImports]),
                .external: Array(segments[afterImports..<afterExternal]),
                .calls:    Array(segments[afterExternal..<callsEnd]),
                .base:     Array(segments[callsEnd...]),
            ]
            // Per-pick ISLAND key — the explicit slab→children membership (the scene "node hierarchy"). Surface
            // glyphs use the plate key (base id in bases mode, else paradigm module); a plate slab IS its island;
            // underground libraries + sky beams are assigned to the island whose plate footprint (disc) holds
            // them. The live drag gathers a slab's children via THIS, so a move carries exactly its own column —
            // no neighbour bleed (replaces the spatial footprint guess). SSOT for membership.
            let plateKeyOf: (String) -> String = { request.baseOf[$0] ?? ParadigmClassifier.module(of: $0) }
            let sortedBounds = layout.plateBounds.filter { !$0.key.hasPrefix("container:") }.sorted { $0.key < $1.key }   // deterministic (build is golden-locked)
            let pickIsland: [String?] = picks.map { p in
                switch p.target {
                case .file(let path):  return plateKeyOf(path)
                case .function(let f): return plateKeyOf(f.filePath)
                case .base(let id):    return id
                case .cluster(let island, _, _, _, _, _): return island
                case .district(let island, _, _): return island
                case .package, .channel:
                    let c = (p.mn + p.mx) * 0.5
                    let holding = sortedBounds.filter { PlateFootprint(rect: $0.value).contains(c.x, c.z) }.map(\.key)
                    guard holding.count > 1 else { return holding.first }
                    // Islands stacked over each other (X-5): a package hangs under ITS plate — the nearest plate top
                    // above it — and a channel rises over its own, the nearest below. By footprint alone the upper
                    // island's packages went to the lower one: a drag left them behind, the spotlight folded the wrong ones.
                    let top: (String) -> Float = { layout.moduleElevation[$0] ?? 0 }
                    if case .package = p.target {
                        return holding.filter { top($0) >= p.mx.y - 0.01 }.min { top($0) < top($1) } ?? holding.first
                    }
                    return holding.filter { top($0) <= p.mn.y + 0.01 }.max { top($0) < top($1) } ?? holding.first
                }
            }
            #if DEBUG
            let skyCount = layout.showSky ? Set(request.externalRefs.map { $0.channel }).count : 0
            FileHandle.standardError.write(Data("[verbinal] picks=\(picks.count) classes=\(byClass.count) segs=\(segments.count) sky=\(skyCount)\n".utf8))
            #endif
            // Merge Blueprint Container platform territories into the output BuiltBoard bounds/centers AFTER all
            // geometry emission (orthogonal to emitPlateSlabs, so containers NEVER spawn bogus octagon slabs, yet
            // Renderer, Minimap, focus, and live drag all share one authoritative territory table).
            var outBounds = layout.plateBounds
            var outCenters = layout.plateCenters
            for p in request.blueprintPlatforms {
                let key = BlueprintProjection.containerKey(p.id)
                outBounds[key] = Rect(x: p.minX, z: p.minZ, w: p.width, d: p.depth)
                outCenters[key] = SIMD3<Float>(p.centerX, p.y + (p.collapsed ? 4.5 : 0.5), p.centerZ)
            }
            return BuiltBoard(instancesByClass: byClass,
                              picks: picks,
                              pickIsland: pickIsland,
                              fileRegions: fileRegions,
                              dirRegions: layout.dirRegions.filter { $0.2 <= 1 }.map { $0.1 },
                              segments: segments,
                              segmentsByKind: segmentsByKind,
                              linksBySelectable: linksBySelectable,
                              fileFaces: fileFaces,
                              packageLabels: packageLabels,
                              plateCenters: outCenters,
                              plateBounds: outBounds,
                              plateGlows: plateGlows,
                              pieces: layout.pieces,
                              pickFolder: pickFolder,
                              explodedBounds: layout.explodedBounds)
        }
    }

    /// Phases 2: emit every tier into `s`, in the original order (surface glyphs/slabs → plate base slabs →
    /// promoted-directory containers → underground packages → sky channels → surface call-flow). Records the
    /// `afterImports`/`afterExternal` segment marks the kind-tagging in `finish` relies on.
    private static func classifyAndEmitTiers(_ r: BoardBuildRequest, _ layout: LayoutPlan, into s: BuildState) {
        // District tint: a file's neighbourhood colour, a dominant district split one level deeper (Glossary).
        let dominant = Glossary.dominantDistricts(r.repo.files)
        func districtTint(_ path: String) -> SIMD3<Float> {
            Glossary.districtColor(String(Glossary.districtKey(ofFile: path, splitting: dominant)))
        }
        // ── Surface: functions + file slabs ────────────────────────────────────────────────
        // A group's (dx,dz) shifts every member file's cell — the box, its functions, links, and face all
        // derive from `fileRect`, so they relocate together. Files on disk are untouched.
        for (file, rawRect) in layout.fileCells where layout.showSurface {
            // LOD: a collapsed base shows only its bare octagon slab (sized in computePlateDatum) — skip its
            // member file/function glyphs. Its inter-base links still anchor to the island.
            if !r.collapsedBases.isEmpty, let bk = r.baseOf[file.path], r.collapsedBases.contains(bk) { continue }
            if let stream = r.streamingSelection {
                let bk = r.baseOf[file.path] ?? ParadigmClassifier.module(of: file.path)
                if r.slabZones[bk] == nil, !stream.activeIslands.contains(bk) { continue }
            }
            let fileRect = layout.discRects[file.path] ?? r.offsets[file.path].map {   // round plates: disc-packed cell
                Rect(x: rawRect.x + $0.x, z: rawRect.z + $0.y, w: rawRect.w, d: rawRect.d)
            } ?? rawRect
            let elevation = (r.elevations[file.path] ?? 0) + (layout.fileLift[file.path] ?? 0)   // an exploded piece floats
            s.fileCenter[file.path] = SIMD3<Float>(fileRect.centerX, elevation, fileRect.centerZ)

            // A file whose functions are unknown — its island not read yet, or source in a language the extractor doesn't
            // read — stands as its file building in either view; only a read function-less file (or docs/data) is a tile.
            let functionsUnknown = r.mode != .file && r.functionsByFile[file.path] == nil
                && (FunctionExtractor.isUnreadSource(file.path)
                    || (!r.unreadIslands.isEmpty && r.unreadIslands.contains(r.baseOf[file.path] ?? ParadigmClassifier.module(of: file.path))))
            if r.mode == .file || functionsUnknown {
                // File-level: one box per file (height ∝ LOC), striped VERTICALLY by its FUNCTIONS
                // (kind-colored, width ∝ LOC) — functions collapsed into the file cube. No
                // functions ⇒ a solid district-tinted box.
                let fr = r.legend.resolve(.file, id: file.path, builtinShape: .prism, builtinColor: fileSlabColor)
                let fileColorOverride = r.legend.instanceOverrides[file.path]?.color ?? r.legend.categories[.file]?.color
                let h = fileHeight(file.loc) * fr.heightScale
                // A user SHAPE mark replaces the striped box with that solid shape (stripes only exist on
                // the prism) — the "custom shapes for files" the Edit/Mark UIs offer. Default stays striped.
                if fr.shape != .prism {
                    let c = fileColorOverride ?? districtTint(file.path)
                    var (inst, mn, mx) = shapeInstance(in: fileRect, height: h, shape: fr.shape, color: c,
                                                       rough: fr.roughness, metal: fr.metalness, originY: elevation)
                    if fileColorOverride != nil { inst.chroma = 1 }
                    s.emit(fr.shape, inst, mn, mx, .file(file.path))
                } else if let solid = r.legend.instanceOverrides[file.path]?.color {
                    // A per-file COLOUR mark paints the WHOLE body solid — the mark's job is to stand out
                    // at a glance, not to stay anatomical (zebra-tinted stripes read as "sort of coloured").
                    // The spray decal still sits on the top face; category-level colour keeps the stripes.
                    var (inst, mn, mx) = fileBox(in: fileRect, height: h, color: solid,
                                                 rough: fr.roughness, metal: fr.metalness, originY: elevation)
                    inst.chroma = 1
                    s.emit(.prism, inst, mn, mx, .file(file.path))
                } else {
                    emitFileStripes(file: file, fileRect: fileRect, height: h, originY: elevation,
                                    functions: r.functionsByFile[file.path] ?? [],
                                    colorOverride: fileColorOverride, districtColor: districtTint(file.path),
                                    rough: fr.roughness, metal: fr.metalness,
                                    addInstance: s.addInstance, addPick: s.addPick)
                }
                s.filePos[file.path] = SIMD3<Float>(fileRect.centerX, elevation + h + 0.2, fileRect.centerZ)
                let fi = innerRect(fileRect)
                s.fileFaces[file.path] = FileFace(center: SIMD3<Float>(fileRect.centerX, elevation + h, fileRect.centerZ),
                                                  halfX: max(fi.w * 0.5, 0.05), halfZ: max(fi.d * 0.5, 0.05))
                continue
            }

            let funcs = (r.functionsByFile[file.path] ?? [])
                .sorted { $0.loc != $1.loc ? $0.loc > $1.loc : $0.startLine < $1.startLine }

            if funcs.isEmpty {
                let r2 = r.legend.resolve(.file, id: file.path, builtinShape: .prism, builtinColor: fileSlabColor)
                if r2.shape != .prism {
                    // Shape-marked file in FUNCTION mode too (its no-function pedestal becomes the mark, at
                    // file height so it reads as a landmark, not a floor tile).
                    let (inst, mn, mx) = shapeInstance(in: fileRect, height: fileHeight(file.loc) * r2.heightScale,
                                                       shape: r2.shape, color: r2.color,
                                                       rough: r2.roughness, metal: r2.metalness, originY: elevation)
                    s.emit(r2.shape, inst, mn, mx, .file(file.path))
                } else {
                    let (inst, mn, mx) = slab(in: fileRect, color: r2.color, rough: r2.roughness, metal: r2.metalness, originY: elevation)
                    s.emit(.prism, inst, mn, mx, .file(file.path))
                }
                let fi = innerRect(fileRect)
                s.fileFaces[file.path] = FileFace(center: SIMD3<Float>(fileRect.centerX, elevation + Glossary.slabHeight, fileRect.centerZ),
                                                  halfX: max(fi.w * 0.5, 0.05), halfZ: max(fi.d * 0.5, 0.05))
            } else {
                s.fileRegions.append(fileRect)
                let inner = innerRect(fileRect)
                var maxH: Float = 0
                if inner.w > 0.001 && inner.d > 0.001 {
                    let rects = TreemapLayout.squarifyRects(funcs.map { Double($0.loc) }, in: inner)
                    for (k, fn) in funcs.enumerated() {
                        let bi = glyphStyle(for: fn.kind)
                        let cls = layout.classifications[fn.id]
                        // A classified function takes its construct shape; an unclassified one keeps the
                        // familiar kind shape. A pinned (overridden) shape counts as certain → no fade.
                        let roleShape = cls.map { $0.construct != .plain ? $0.construct.shape : bi.shape } ?? bi.shape
                        let pinned = r.legend.instanceOverrides[fn.id]?.shape != nil
                        let conf = Float(pinned ? 1.0 : (cls?.confidence ?? 0.25))
                        // Hue = paradigm (per module) when the tint is on, else the kind color; then a
                        // confidence desaturation. Legend color overrides still win in resolve().
                        let baseHue = r.paradigmHue ? (layout.modulePara[ParadigmClassifier.module(of: fn.filePath)] ?? .neutral).hue : bi.color
                        let roleColor = Self.desaturate(baseHue, by: conf)
                        let rf = r.legend.resolveFunction(id: fn.id, kind: fn.kind, construct: cls?.construct,
                                                          builtinShape: roleShape, builtinColor: roleColor)
                        let importance = min(Float(2.2), 0.8 + 0.2 * sqrt(Float(max(1, layout.fanIn[fn.id] ?? 0))))
                        let h = funcHeight(fn.loc) * rf.heightScale * importance
                        maxH = max(maxH, h)
                        var (inst, mn, mx) = shapeInstance(in: rects[k], height: h, shape: rf.shape, color: rf.color,
                                                           rough: rf.roughness, metal: rf.metalness, originY: elevation)
                        if rf.chosenColor { inst.chroma = 1 }   // a chosen colour keeps its saturation (QA-05)
                        s.emit(rf.shape, inst, mn, mx, .function(fn))
                        s.positions[fn.id] = SIMD3<Float>(rects[k].centerX, elevation + h + 0.15, rects[k].centerZ)
                    }
                }
                // Function view: float the decal just above the tallest glyph in the cluster.
                s.fileFaces[file.path] = FileFace(center: SIMD3<Float>(fileRect.centerX, elevation + maxH + 0.1, fileRect.centerZ),
                                                  halfX: max(inner.w * 0.5, 0.05), halfZ: max(inner.d * 0.5, 0.05))
            }
        }

        // ── Plate base slabs: a thin tinted platform under each module's laid-out cluster (plates/galaxy).
        //    The slab is PICKABLE (targets a representative file of the module) so clicking the bare platform
        //    selects the plate, not just the boxes on it. ──────────────────────────────────────────────────
        if r.platesActive {
            emitPlateSlabs(repo: r.repo, plateBounds: layout.plateBounds, plateRadius: layout.plateRadius,
                           moduleElevation: layout.moduleElevation, focusedModule: r.focusedModule, shapeOf: layout.shapeOf,
                           plateKeyOf: { r.baseOf[$0] ?? ParadigmClassifier.module(of: $0) },
                           plateColors: r.plateColors, plateCaptions: r.plateCaptions,
                           plateAutoCaptions: r.plateAutoCaptions,
                           plateSubcaptions: r.plateSubcaptions,
                           hubBases: r.hubBases, dimmedBases: r.dimmedBases,
                           horizonBases: r.streamingSelection?.horizonIslands ?? [],
                           waterNames: r.waterNames,
                           tilted: Set(r.rotations.filter { $0.value.act(SIMD3<Float>(0, 1, 0)).y < 0.999 }.keys),
                           ghostSlabs: Set(r.blueprintShells.keys), bare: Set(layout.explodedBounds.keys),
                           addInstance: s.addInstance, addPick: s.addBackdropPick,
                           plateGlows: &s.plateGlows, packageLabels: &s.packageLabels)
        }
        if !layout.pieces.isEmpty {
            emitPieces(layout.pieces, shape: layout.shapeOf(layout.pieces[0].island).shapeClass, into: s)
        }
        if let dp = r.districtPicks { emitDistrictFootprints(island: dp.island, scope: dp.scope, r, layout, into: s) }
        emitBlueprintPlatforms(r.blueprintPlatforms, addInstance: s.addInstance,
                               addPick: s.addPick, addBackdropPick: s.addBackdropPick, plateGlows: &s.plateGlows)
        emitBlueprintShells(r.blueprintShells, plateBounds: layout.plateBounds, moduleElevation: layout.moduleElevation,
                            hidden: r.hiddenIslands, addInstance: s.addInstance, addPick: s.addPick)
        if let clusterCfg = r.clusterConfig, r.platesActive, layout.showSurface, !r.collapsedBases.isEmpty {
            emitCodeClusters(r, layout, config: clusterCfg, into: s)
        }

        // ── Module containers: a thin tinted platform under each opt-in promoted directory ──
        for (dirPath, dirRect, dirDepth) in layout.dirRegions where layout.showSurface && dirDepth <= 2 && r.legend.promotedDirs.contains(dirPath) {
            let base = Glossary.districtColor(String(dirPath.prefix(while: { $0 != "/" }))) * 0.55
            let rd = r.legend.resolve(.module, id: dirPath, builtinShape: .prism, builtinColor: base)
            let h = 0.1 * rd.heightScale
            let model = translationMatrix(SIMD3<Float>(dirRect.centerX, 0, dirRect.centerZ))
                      * scaleMatrix(SIMD3<Float>(dirRect.w * 0.98, h, dirRect.d * 0.98))
            _ = s.addInstance(.prism, GPUInstance(model: model,
                                                  color: SIMD4<Float>(rd.color.x, rd.color.y, rd.color.z, 1),
                                                  roughness: rd.roughness, metalness: rd.metalness))
        }

        // ── Underground: resistor per package, links from every importing file. In plate mode each
        //    module's packages hang directly beneath ITS plate (a per-plate dependency basement); on the
        //    single board they share one global shelf. ─────────────────────────────────────────────────
        if layout.showUnder {
            if r.platesActive {
                emitPackagesPerPlate(importsByFile: r.importsByFile, fileCenter: s.fileCenter,
                                     plateBounds: layout.plateBounds, moduleElevation: layout.moduleElevation,
                                     depth: layout.depth, legend: r.legend,
                                     collapsed: r.collapsedBases,
                                     plateKeyOf: { r.baseOf[$0] ?? ParadigmClassifier.module(of: $0) },
                                     addInstance: s.addInstance, addPick: s.addPick,
                                     segments: &s.segments, linksByFile: &s.linksBySelectable, packageLabels: &s.packageLabels)
            } else {
                emitPackages(importsByFile: r.importsByFile, fileCenter: s.fileCenter, depth: layout.depth, board: layout.board, legend: r.legend,
                             addInstance: s.addInstance, addPick: s.addPick, segments: &s.segments,
                             linksByFile: &s.linksBySelectable, packageLabels: &s.packageLabels)
            }
        }
        s.afterImports = s.segments.count   // [0..<afterImports] = import risers (link-kind tagging)

        // ── Sky: channel anchors + beams to the outside world. In plate mode each plate gets its OWN
        //    anchors for the channels it touches, floating directly above it (a per-plate heaven); on the
        //    single board the channels share fixed global anchors. ─────────────────────────────────────
        emitSkyChannels(externalRefs: r.externalRefs, mode: r.mode, platesActive: r.platesActive, showSky: layout.showSky,
                        plateBounds: layout.plateBounds, moduleElevation: layout.moduleElevation, filePos: s.filePos, positions: s.positions,
                        collapsed: r.collapsedBases,
                        plateKeyOf: { r.baseOf[$0] ?? ParadigmClassifier.module(of: $0) },
                        emitCapsule: { s.emit(.capsule, $0, $1, $2, $3) },
                        segments: &s.segments, linksBySelectable: &s.linksBySelectable)

        s.afterExternal = s.segments.count   // [afterImports..<afterExternal] = sky beams; rest = call arcs

        // ── Surface call-flow: cross-file arcs by default; per-function links for selection ──
        emitCallFlow(callEdges: r.callEdges, mode: r.mode, platesActive: r.platesActive,
                     filePos: s.filePos, positions: s.positions,
                     plateKeyOf: { r.baseOf[$0] ?? ParadigmClassifier.module(of: $0) },
                     segments: &s.segments, linksBySelectable: &s.linksBySelectable)

        // ── Inter-base bundles: fat island→island ribbons over the gaps (archipelago mode). The hub, which
        //    every island links into, reads as the centre by sheer fan-in — no special-casing needed. ──
        s.afterCalls = s.segments.count
        let streamedBaseLinks: [BaseLink] = r.streamingSelection.map { stream in
            r.baseLinks.filter {
                (stream.activeIslands.contains($0.from) || stream.activeIslands.contains($0.to))
                    && stream.containsVisible($0.from) && stream.containsVisible($0.to)
            }
        } ?? r.baseLinks
        emitBaseLinks(baseLinks: streamedBaseLinks, plateCenters: layout.plateCenters, plateBounds: layout.plateBounds,
                      plateRadius: layout.plateRadius, verdicts: r.linkVerdicts, segments: &s.segments)
    }

    /// Phase 3 — plate rotation: tumble each rotated plate's geometry about its 3-D centre (full
    /// yaw/pitch/roll). Done as ONE post-build pass — a point-in-footprint test maps instances / picks / link
    /// endpoints to AT MOST ONE plate by their ORIGINAL XZ, so no rotation threads through every emit site,
    /// and a steep tilt that sweeps a plate's tall geometry into a neighbour's column can't double-rotate it
    /// (membership is decided once, before any matrix is applied). Plates are spatially separated.
    private static func applyPlateRotations(_ r: BoardBuildRequest, _ layout: LayoutPlan, in s: BuildState) {
        // Footprint pad + membership now live in PlateFootprint (the SSOT shared with the live-drag
        // instance/overlay previews) — so the `margin=3` literal exists once, not three times.
        let rotated: [(key: String, R: simd_float4x4, q: simd_quatf, foot: PlateFootprint)] =
            r.rotations.compactMap { (mod, q) in
                guard q.isMeaningfulRotation, let center = layout.plateCenters[mod], let b = layout.plateBounds[mod] else { return nil }
                return (mod, Self.rotationAbout(center, q), q, PlateFootprint(rect: b))
            }
        if rotated.isEmpty { return }
        func plate(_ x: Float, _ z: Float) -> (R: simd_float4x4, q: simd_quatf)? {   // first plate whose footprint holds (x,z)
            for p in rotated where p.foot.contains(x, z) { return (p.R, p.q) }
            return nil
        }
        for (shape, insts) in s.byClass {           // instances (boxes, slab, packages, channels)
            var arr = insts
            for i in arr.indices {
                let t = arr[i].model.columns.3
                if let pr = plate(t.x, t.z) { arr[i].model = pr.R * arr[i].model }
            }
            s.byClass[shape] = arr
        }
        for i in s.picks.indices {                  // pick AABBs (so rotated boxes/slab stay clickable)
            let p = s.picks[i]
            let cx = (p.mn.x + p.mx.x) * 0.5, cz = (p.mn.z + p.mx.z) * 0.5
            if let pr = plate(cx, cz) {
                let (nmn, nmx) = Self.rotatedBounds(p.mn, p.mx, pr.R)
                var np = PickEntry(shape: p.shape, local: p.local, count: p.count, mn: nmn, mx: nmx, target: p.target, backdrop: p.backdrop)
                np.obb = PickOBB(inv: pr.R.inverse, mn: p.mn, mx: p.mx)   // EXACT oriented box for the hit test
                s.picks[i] = np
            }
        }
        func rotSeg(_ seg: LineSeg) -> LineSeg {     // link endpoints (risers / beams / arcs follow)
            // PER-ENDPOINT lookup: the build allows a segment's two endpoints to belong to different
            // plates. (The live overlay uses one plate via PlateRide.segment — identical here because
            // only one plate is ever active during a drag, and plates are spatially separated.)
            let a = plate(seg.a.x, seg.a.z).map { plateRidePoint($0.R, seg.a) } ?? seg.a
            let b = plate(seg.b.x, seg.b.z).map { plateRidePoint($0.R, seg.b) } ?? seg.b
            return LineSeg(a: a, b: b, color: seg.color, joinsNext: seg.joinsNext)
        }
        for i in s.segments.indices { s.segments[i] = rotSeg(s.segments[i]) }
        for key in s.linksBySelectable.keys { s.linksBySelectable[key] = s.linksBySelectable[key]?.map(rotSeg) }
        // Decals (package + file captions) ride the plate RIGIDLY: both their anchor AND their
        // orientation tumble with it (we store the plate's quaternion, applied when the decal is
        // built), so a caption stays stuck to its package face — not detaching (frozen) nor keeping a
        // world-fixed heading while the package spins under it (the "labels rotate independently" bug).
        for i in s.packageLabels.indices {
            // An island's name rides ITS island (by owner) — it lies on the water beside it, maybe inside a
            // neighbour's footprint, so position alone would hand it to the wrong plate. Others go by position.
            let label = s.packageLabels[i]
            let owned = label.owner.map { key in rotated.first { $0.key == key }.map { (R: $0.R, q: $0.q) } }
            if let pr = owned ?? plate(label.center.x, label.center.z) {
                s.packageLabels[i].center = plateRidePoint(pr.R, s.packageLabels[i].center)
                s.packageLabels[i].rotation = pr.q.stored   // slab captions ride the plate too → the name sits FLAT on the island, tumbling with it
            }
        }
        for key in s.fileFaces.keys {
            if let c = s.fileFaces[key]?.center, let pr = plate(c.x, c.z) {
                s.fileFaces[key]?.center = plateRidePoint(pr.R, c)
                s.fileFaces[key]?.rotation = pr.q.stored
            }
        }
        for i in s.plateGlows.indices {             // glows are flat ground discs → rotate position only
            let pr = s.plateGlows[i].posRadius
            if let m = plate(pr.x, pr.z) {
                let p = plateRidePoint(m.R, SIMD3<Float>(pr.x, pr.y, pr.z))
                s.plateGlows[i].posRadius = SIMD4<Float>(p.x, p.y, p.z, pr.w)
            }
        }
    }

    // MARK: surface helpers

    private static func funcHeight(_ loc: Int) -> Float {
        min(max(Float(loc) * Glossary.heightPerLOC, Glossary.minFuncHeight), Glossary.maxFuncHeight)
    }

    /// A rotation by quaternion `q` about `center` — T(c)·R(q)·T(-c). `q` is world-space, so this tilts a
    /// plate's whole column (boxes, slab, packages, channels) about its true centre. Shared SSOT (Math.swift).
    private static func rotationAbout(_ center: SIMD3<Float>, _ q: simd_quatf) -> simd_float4x4 {
        translationMatrix(center) * rotationMatrix(q) * translationMatrix(-center)
    }
    /// Axis-aligned bounds of an AABB after transform `m` (transform all 8 corners, take min/max — a looser
    /// box, fine for ray-picking a rotated plate's elements). Point transform via the shared `plateRidePoint`.
    private static func rotatedBounds(_ mn: SIMD3<Float>, _ mx: SIMD3<Float>, _ m: simd_float4x4) -> (SIMD3<Float>, SIMD3<Float>) {
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for xi in [mn.x, mx.x] { for yi in [mn.y, mx.y] { for zi in [mn.z, mx.z] {
            let p = plateRidePoint(m, SIMD3<Float>(xi, yi, zi)); lo = simd_min(lo, p); hi = simd_max(hi, p)
        }}}
        return (lo, hi)
    }

    // MARK: the repo-global LOC→size scale (the grammar invariant: a box's footprint means √LOC — the SAME
    // √LOC — on every island, so moving a file between islands NEVER changes its size; only its place)

    /// World-area per line of code for ISLAND layouts. The base density is exact (the squarified treemap
    /// tiles the board rect, so a file's global cell area is `loc · boardArea/Σloc`); the ×3.5 boost keeps
    /// the archipelago at its established world scale (~1.9× the single board linearly) so the absolute-
    /// width overlays tuned against it — inter-base ribbons, link beams, walkers — stay in proportion.
    /// Every island packer sizes boxes from this ONE density: same LOC → same box on every island.
    static func unitArea(totalLoc: Int) -> Float {
        Glossary.boardSize * Glossary.boardSize * 3.5 / Float(max(1, totalLoc))
    }

    /// A file box's side at the global density (its treemap cell squared up, with the packed-cell gap).
    /// Clamped both ways: a dust-mote file stays visible, and a behemoth file saturates at 15% of the
    /// board rather than dwarfing every island it lands on (side ∝ √LOC holds between the clamps).
    static func locSide(loc: Int, unitArea: Float) -> Float {
        min(max(sqrt(Float(max(1, loc)) * unitArea) * 0.80, 0.12), Glossary.boardSize * 0.15)
    }

    /// The disc radius that HOLDS `files` at the global density (area-based, with a largest-box guard) —
    /// the content floor for a round island. A slab's user-drawn zone is a MINIMUM: the island grows past
    /// it when its content needs the room; it never scales its files to fill it.
    static func discContentRadius(_ files: [(path: String, loc: Int)], unitArea: Float) -> Float {
        guard !files.isEmpty else { return 1 }
        var area: Float = 0, maxSide: Float = 0
        for f in files {
            let s = locSide(loc: f.loc, unitArea: unitArea)
            area += s * s; maxSide = max(maxSide, s)
        }
        return max(sqrt(area / (.pi * 0.42)), maxSide * 1.15, 1.0)   // 0.42 = sunflower fill (loose square packing)
    }

    /// The largest box side an island's files produce at the global density (containment bounds need it).
    static func maxLocSide(_ files: [(path: String, loc: Int)], unitArea: Float) -> Float {
        files.reduce(Float(0)) { max($0, locSide(loc: $1.loc, unitArea: unitArea)) }
    }

    /// The rendered PLATE radius for a content-packed island: the packed spread (0.9·content radius) + the
    /// largest box's half-side + the slab pad — so the slab always contains its boxes by construction.
    /// The SSOT for BOTH the island spread (BoardLayout.baseFileOffsets) and the plate slab
    /// (computePlateDatum / the slab pass): if the two disagreed, islands could render wider than the
    /// layout spaced them and overlap.
    static func discPlateRadius(_ files: [(path: String, loc: Int)], unitArea: Float) -> Float {
        guard !files.isEmpty else { return 1.5 }
        return discContentRadius(files, unitArea: unitArea) * 0.9
             + maxLocSide(files, unitArea: unitArea) * 0.5 + platePad
    }

    /// Allocation-free equivalent of `discPlateRadius` from pre-accumulated `(area, maxSide, count)` totals.
    static func discPlateRadius(area: Float, maxSide: Float, count: Int) -> Float {
        guard count > 0 else { return 1.5 }
        let contentR = max(sqrt(area / (.pi * 0.42)), maxSide * 1.15, 1.0)
        return contentR * 0.9 + maxSide * 0.5 + platePad
    }

    /// A slab island's effective radii: the user's zone is a MINIMUM for the plate; files SPREAD over the
    /// zone's room (positions only — sizes stay global) and never overhang the plate.
    static func slabPlateRadius(_ files: [(path: String, loc: Int)], zone: Float, unitArea: Float) -> Float {
        max(zone, discPlateRadius(files, unitArea: unitArea))
    }
    static func slabPackRadius(_ files: [(path: String, loc: Int)], zone: Float, unitArea: Float) -> Float {
        max(discContentRadius(files, unitArea: unitArea),
            (zone - platePad - maxLocSide(files, unitArea: unitArea) * 0.5) / 0.9)
    }

    /// Sunflower (phyllotaxis) packing of a module's files into a disc of `radius` at `center` — fills a
    /// round (circle/octagon) plate so the boxes conform to its shape instead of sitting in a rectangle the
    /// slab merely circumscribes. Box side = `locSide` at the repo-global `unitArea` (largest near the
    /// centre) — the disc spreads the boxes, it does NOT size them. Deterministic (sorted).
    static func discPack(_ files: [(path: String, loc: Int)], center: SIMD2<Float>, radius: Float,
                         unitArea: Float) -> [String: Rect] {
        let n = files.count
        guard n > 0, radius > 0 else { return [:] }
        let golden: Float = 2.39996323
        // The sunflower's points: uniform density, the same for any order of the files.
        func point(_ i: Int) -> SIMD2<Float> {
            let t = (Float(i) + 0.5) / Float(n)
            let r = radius * sqrt(t) * 0.90        // keep the outermost just inside the disc edge
            let ang = Float(i) * golden
            return SIMD2(center.x + r * cos(ang), center.y + r * sin(ang))
        }
        let sorted: [(path: String, loc: Int)]
        var places: [SIMD2<Float>] = (0..<n).map(point)
        if n > districtPackAbove {
            // A big island gets DISTRICTS: the same points, walked along a Hilbert curve, handed out in path order — every
            // folder's files are contiguous in path order, and a run of the curve is a compact patch, so each folder (and
            // each folder inside it) is a neighbourhood you can name and fly to, not a sprinkle across the whole disc.
            sorted = files.sorted { $0.path < $1.path }
            let lo = center - SIMD2(repeating: radius), span = max(2 * radius, 0.001)
            let keyed = places.map { p -> (UInt64, SIMD2<Float>) in
                let q = (p - lo) / span * 65535
                return (hilbertIndex(UInt32(max(0, min(65535, q.x))), UInt32(max(0, min(65535, q.y)))), p)
            }
            places = keyed.sorted { $0.0 < $1.0 }.map(\.1)
        } else {
            sorted = files.sorted { $0.loc != $1.loc ? $0.loc > $1.loc : $0.path < $1.path }   // big files downtown
        }
        var out: [String: Rect] = [:]
        out.reserveCapacity(n)
        for (i, f) in sorted.enumerated() {
            let c = places[i]
            let side = locSide(loc: f.loc, unitArea: unitArea)
            out[f.path] = Rect(x: c.x - side / 2, z: c.y - side / 2, w: side, d: side)
        }
        return out
    }

    /// Islands with more files than this are packed by district (folder neighbourhoods) rather than by size.
    static let districtPackAbove = 1_000

    /// Position along a Hilbert curve over a 65,536² grid — nearby on the curve means nearby on the grid.
    static func hilbertIndex(_ x0: UInt32, _ y0: UInt32) -> UInt64 {
        let n: UInt32 = 1 << 16
        var x = x0, y = y0, d: UInt64 = 0
        var s = n / 2
        while s > 0 {
            let rx: UInt32 = (x & s) > 0 ? 1 : 0
            let ry: UInt32 = (y & s) > 0 ? 1 : 0
            d += UInt64(s) * UInt64(s) * UInt64((3 * rx) ^ ry)
            if ry == 0 {
                if rx == 1 { x = n - 1 - x; y = n - 1 - y }
                swap(&x, &y)
            }
            s /= 2
        }
        return d
    }

    /// Axis-aligned union (bounding rect) of two rects — accumulates a module's plate footprint.
    private static func unionRect(_ a: Rect, _ b: Rect) -> Rect {
        let minX = min(a.x, b.x), minZ = min(a.z, b.z)
        let maxX = max(a.x + a.w, b.x + b.w), maxZ = max(a.z + a.d, b.z + b.d)
        return Rect(x: minX, z: minZ, w: maxX - minX, d: maxZ - minZ)
    }

    /// The grammar's confidence→opacity, done as a saturation pull toward neutral grey (so it needs no
    /// alpha blending and doesn't collide with material finishes). Gentle: even a faint plain box keeps
    /// ~2/3 of its hue, so the board never washes out.
    private static func desaturate(_ c: SIMD3<Float>, by confidence: Float) -> SIMD3<Float> {
        let t = max(0, min(1, 0.55 + 0.45 * confidence))   // plain(0.25) → 0.66, certain → 1.0
        let grey = SIMD3<Float>(repeating: (c.x + c.y + c.z) / 3)
        return grey + (c - grey) * t
    }

    private static func shapeInstance(in rect: Rect, height: Float, shape: ShapeClass,
                                      color: SIMD3<Float>, rough: Float, metal: Float, originY: Float = 0) -> (GPUInstance, SIMD3<Float>, SIMD3<Float>) {
        let gap = Glossary.funcGap
        let baseW = rect.w * (1 - gap), baseD = rect.d * (1 - gap)
        var sx = baseW, sz = baseD
        // OCP: the footprint policy lives ON ShapeClass (`shape.footprint`), so a new shape declares its own
        // rather than silently falling into a full-rect default here. Behaviour is identical for every
        // existing case (square solids, the thin panel, full-rect boxes).
        switch shape.footprint {
        case .square:    let m = min(baseW, baseD); sx = m; sz = m   // rotationally-ish symmetric → square
        case .thinPanel: sz = min(baseD, 0.18)
        case .fullRect:  break
        }
        let model = translationMatrix(SIMD3<Float>(rect.centerX, originY, rect.centerZ))
                  * scaleMatrix(SIMD3<Float>(max(sx, 0.02), height, max(sz, 0.02)))
        return (GPUInstance(model: model, color: SIMD4<Float>(color.x, color.y, color.z, 1), roughness: rough, metalness: metal),
                SIMD3<Float>(rect.x, originY, rect.z),
                SIMD3<Float>(rect.x + rect.w, originY + height, rect.z + rect.d))
    }

    /// One axis-aligned box: the model (translate·scale with an XZ inset `gap`) + its world AABB. The single
    /// place the box convention lives — `slab`/`fileBox` are thin presets over it.
    private static func boxInstance(in rect: Rect, height: Float, gap: Float, color c: SIMD3<Float>,
                                    rough: Float, metal: Float, originY: Float) -> (GPUInstance, SIMD3<Float>, SIMD3<Float>) {
        let model = translationMatrix(SIMD3<Float>(rect.centerX, originY, rect.centerZ))
                  * scaleMatrix(SIMD3<Float>(rect.w * (1 - gap), height, rect.d * (1 - gap)))
        return (GPUInstance(model: model, color: SIMD4<Float>(c.x, c.y, c.z, 1), roughness: rough, metalness: metal),
                SIMD3<Float>(rect.x, originY, rect.z), SIMD3<Float>(rect.x + rect.w, originY + height, rect.z + rect.d))
    }

    private static func slab(in rect: Rect, color: SIMD3<Float>, rough: Float, metal: Float, originY: Float = 0) -> (GPUInstance, SIMD3<Float>, SIMD3<Float>) {
        boxInstance(in: rect, height: Glossary.slabHeight, gap: Glossary.slabGap, color: color, rough: rough, metal: metal, originY: originY)
    }

    private static func fileHeight(_ loc: Int) -> Float {
        min(max(Float(loc) * Glossary.fileHeightPerLOC, Glossary.minFileHeight), Glossary.maxFileHeight)
    }

    /// The inset region where a file cell seats its function glyphs / stripes.
    private static func innerRect(_ r: Rect) -> Rect {
        r.inset(by: min(Glossary.fileInsetMax, r.w * Glossary.fileInsetFrac))
    }

    private static func fileBox(in rect: Rect, height: Float, color c: SIMD3<Float>, rough: Float, metal: Float, originY: Float = 0) -> (GPUInstance, SIMD3<Float>, SIMD3<Float>) {
        boxInstance(in: rect, height: height, gap: Glossary.fileBoxGap, color: c, rough: rough, metal: metal, originY: originY)
    }

    // A file box striped VERTICALLY by its functions — one flush stripe per function (width ∝ LOC,
    // colored by kind), tiling into one solid block, orthogonal to the underground resistors'
    // horizontal bands. No functions ⇒ a solid district box. One pick = the file.
    private static func emitFileStripes(file: FileEntry, fileRect: Rect, height: Float, originY: Float = 0,
                                        functions: [FunctionSymbol],
                                        colorOverride: SIMD3<Float>?, districtColor: SIMD3<Float>? = nil,
                                        rough: Float, metal: Float,
                                        addInstance: (ShapeClass, GPUInstance) -> Int,
                                        addPick: (ShapeClass, Int, SIMD3<Float>, SIMD3<Float>, HoverTarget, Int) -> Void) {
        let mn = SIMD3<Float>(fileRect.x, originY, fileRect.z)
        let mx = SIMD3<Float>(fileRect.x + fileRect.w, originY + height, fileRect.z + fileRect.d)
        let inner = innerRect(fileRect)
        let funcs = functions.sorted { $0.startLine < $1.startLine }   // source order, left→right

        if funcs.isEmpty || inner.w <= 0.01 {
            let c = colorOverride ?? districtColor ?? Glossary.fileDistrictColor(file.path)
            let (inst, _, _) = fileBox(in: fileRect, height: height, color: c, rough: rough, metal: metal, originY: originY)
            addPick(.prism, addInstance(.prism, inst), mn, mx, .file(file.path), 1)
            return
        }

        // Equal-width stripe per function, kind-colored (or the file's override color), with a zebra
        // brightness alternation so adjacent stripes read even when functions share a kind.
        let n = funcs.count
        let stripeW = inner.w / Float(n)
        var firstLocal = 0
        for (i, fn) in funcs.enumerated() {
            let base = colorOverride ?? glyphStyle(for: fn.kind).color
            let c = (i % 2 == 1) ? base * 0.7 : base
            let x = inner.x + (Float(i) + 0.5) * stripeW
            let inst = GPUInstance(model: translationMatrix(SIMD3<Float>(x, originY, inner.centerZ))
                                       * scaleMatrix(SIMD3<Float>(max(stripeW, 0.02), height, max(inner.d, 0.02))),
                                   color: SIMD4<Float>(c.x, c.y, c.z, 1), roughness: rough, metalness: metal)
            let local = addInstance(.prism, inst)
            if i == 0 { firstLocal = local }
        }
        addPick(.prism, firstLocal, mn, mx, .file(file.path), n)
    }

    // MARK: underground packages

    private static func emitPackages(importsByFile: [String: [ImportSpec]],
                                     fileCenter: [String: SIMD3<Float>],
                                     depth: Float, board: Float, legend: BoardLegend,
                                     addInstance: (ShapeClass, GPUInstance) -> Int,
                                     addPick: (ShapeClass, Int, SIMD3<Float>, SIMD3<Float>, HoverTarget, Int) -> Void,
                                     segments: inout [LineSeg],
                                     linksByFile: inout [String: [LineSeg]],
                                     packageLabels: inout [PackageLabel]) {
        // Dedupe: module → (external?, importing files). Underground = THIRD-PARTY / foundational-library
        // dependencies ONLY — the project's own modules/files/constants (relative & in-project imports) are
        // NOT buried here; their relationships live on the surface (links/flows).
        var external: [String: Bool] = [:]
        var importers: [String: [String]] = [:]
        for (file, imps) in importsByFile.sorted(by: { $0.key < $1.key }) {   // deterministic emission order
            for imp in imps where imp.isExternal {
                external[imp.module] = true
                importers[imp.module, default: []].append(file)
            }
        }
        let packages = importers.keys.sorted()
        if packages.isEmpty { return }

        // Lay packages out underground, sized by how many files import them.
        let shelf = Rect(x: -board * 0.45, z: -board * 0.45, w: board * 0.9, d: board * 0.9)
        let cells = TreemapLayout.squarifyRects(packages.map { Double(importers[$0]?.count ?? 0) }, in: shelf)
        for (i, pkg) in packages.enumerated() {
            emitResistor(pkg: pkg, in: cells[i], files: importers[pkg] ?? [], isExternal: external[pkg] ?? true,
                         plateElev: 0, depth: depth, fileCenter: fileCenter, legend: legend,
                         addInstance: addInstance, addPick: addPick,
                         segments: &segments, linksByFile: &linksByFile, packageLabels: &packageLabels)
        }
    }

    /// Emit ONE underground "resistor" for a package: its colour-band cylinder, a pick, its label, and a
    /// riser from each importing file. Shared by the global + per-plate basements — only the plate elevation
    /// (baseY = plateElev − depth) and the importing-file set differ.
    private static func emitResistor(pkg: String, in c: Rect, files: [String], isExternal: Bool,
                                     plateElev: Float, depth: Float, fileCenter: [String: SIMD3<Float>],
                                     legend: BoardLegend,
                                     addInstance: (ShapeClass, GPUInstance) -> Int,
                                     addPick: (ShapeClass, Int, SIMD3<Float>, SIMD3<Float>, HoverTarget, Int) -> Void,
                                     segments: inout [LineSeg],
                                     linksByFile: inout [String: [LineSeg]],
                                     packageLabels: inout [PackageLabel]) {
        let h = Glossary.packageHeight
        let bands = Glossary.resistorBandCount
        let bandH = h / Float(bands)
        let baseY = plateElev - depth
        let rad = max(min(c.w, c.d) * Glossary.resistorRadiusFrac, Glossary.minResistorRadius)
        let colors = Glossary.resistorBands(pkg)
        let pr = legend.resolve(.package, id: "pkg:\(pkg)", builtinShape: .cylinder, builtinColor: colors.first ?? SIMD3(0.5, 0.5, 0.5))
        let colorOverride = legend.instanceOverrides["pkg:\(pkg)"]?.color ?? legend.categories[.package]?.color
        var firstLocal = 0
        for b in 0..<bands {
            let y = baseY + Float(b) * bandH
            let col = colorOverride ?? colors[b % colors.count]
            let inst = GPUInstance(model: translationMatrix(SIMD3<Float>(c.centerX, y, c.centerZ))
                                       * scaleMatrix(SIMD3<Float>(rad * 2, bandH, rad * 2)),
                                   color: SIMD4<Float>(col.x, col.y, col.z, 1), roughness: pr.roughness, metalness: pr.metalness)
            let local = addInstance(.cylinder, inst)
            if b == 0 { firstLocal = local }
        }
        addPick(.cylinder, firstLocal,
                SIMD3<Float>(c.centerX - rad, baseY, c.centerZ - rad),
                SIMD3<Float>(c.centerX + rad, baseY + h, c.centerZ + rad),
                .package(module: pkg, external: isExternal, importers: files.count), bands)
        packageLabels.append(PackageLabel(center: SIMD3<Float>(c.centerX, baseY - Glossary.packageLabelDrop, c.centerZ),
                                          half: max(rad, 0.05), text: Glossary.abbreviatePackage(pkg)))
        // One riser per importing file → this package marker (links belong to the PACKAGE, not the files).
        let linkColor = isExternal ? Glossary.importExternalColor : Glossary.importInternalColor
        let top = SIMD3<Float>(c.centerX, baseY + h, c.centerZ)
        let pkgKey = "pkg:\(pkg)"
        for f in files {
            guard let fc = fileCenter[f] else { continue }
            let link = LineSeg(a: SIMD3<Float>(fc.x, plateElev - 0.05, fc.z), b: top, color: linkColor)
            segments.append(link)
            linksByFile[pkgKey, default: []].append(link)
        }
    }

    // Plate mode: each module's imported packages hang in a basement directly beneath ITS plate, dropped
    // by `depth` from the plate's elevation, so the dependency footprint travels with the plate. A package
    // imported by several modules appears once under each — every plate owns its full dependency territory.
    private static func emitPackagesPerPlate(importsByFile: [String: [ImportSpec]],
                                             fileCenter: [String: SIMD3<Float>],
                                             plateBounds: [String: Rect],
                                             moduleElevation: [String: Float],
                                             depth: Float, legend: BoardLegend,
                                             collapsed: Set<String> = [],
                                             plateKeyOf: (String) -> String,
                                             addInstance: (ShapeClass, GPUInstance) -> Int,
                                             addPick: (ShapeClass, Int, SIMD3<Float>, SIMD3<Float>, HoverTarget, Int) -> Void,
                                             segments: inout [LineSeg],
                                             linksByFile: inout [String: [LineSeg]],
                                             packageLabels: inout [PackageLabel]) {
        // Underground = THIRD-PARTY / foundational-library dependencies ONLY (a per-plate basement of the
        // libraries that module pulls in). Collapsed islands omit their underground basement until expanded so
        // 500k-file federations don't emit tens of thousands of sub-pixel package cylinders under bare slabs.
        var external: [String: Bool] = [:]
        var byModule: [String: [String: [String]]] = [:]   // importing plate → package → its importing files
        for (file, imps) in importsByFile {
            let mod = plateKeyOf(file)
            if !collapsed.isEmpty && collapsed.contains(mod) { continue }
            for imp in imps where imp.isExternal {
                external[imp.module] = true
                byModule[mod, default: [:]][imp.module, default: []].append(file)
            }
        }
        // Sort file lists only for the expanded modules that survived filtering (deterministic emission order).
        for mod in byModule.keys {
            for pkg in byModule[mod]!.keys { byModule[mod]![pkg]!.sort() }
        }

        for (mod, pkgs) in byModule.sorted(by: { $0.key < $1.key }) {
            guard let plate = plateBounds[mod], !pkgs.isEmpty else { continue }
            let elev = moduleElevation[mod] ?? 0
            let names = pkgs.keys.sorted()
            // This module's packages on a shelf the size of its plate footprint, sized by importer count.
            let cells = TreemapLayout.squarifyRects(names.map { Double(pkgs[$0]?.count ?? 0) }, in: plate)
            for (i, pkg) in names.enumerated() {
                emitResistor(pkg: pkg, in: cells[i], files: pkgs[pkg] ?? [], isExternal: external[pkg] ?? true,
                             plateElev: elev, depth: depth, fileCenter: fileCenter, legend: legend,
                             addInstance: addInstance, addPick: addPick,
                             segments: &segments, linksByFile: &linksByFile, packageLabels: &packageLabels)
            }
        }
    }

    // MARK: arcs

    /// Per-module plate datum: union each module's file cells into a footprint, lift it to the files'
    /// elevation, re-pack ROUND modules as a sunflower disc (sizing `plateRadius`), then re-derive the
    /// disc footprint + plate centre. Pure layout — emits no instances — so every tier built afterward
    /// anchors to the same per-plate origin. Extracted from `build()` (golden-test-locked).
    private static func computePlateDatum(
        fileCells: [(FileEntry, Rect)], offsets: [String: SIMD2<Float>], elevations: [String: Float],
        shapeOf: (String) -> PlateShape, baseOf: [String: String], collapsed: Set<String>, unitArea: Float,
        plateBounds: inout [String: Rect], moduleElevation: inout [String: Float],
        plateCenters: inout [String: SIMD3<Float>],
        discRects: inout [String: Rect], plateRadius: inout [String: Float]
    ) {
        var moduleFiles: [String: [(path: String, loc: Int)]] = [:]
        var unmapped = Set<String>()   // plates holding a file that is NOT on an island (keyed by its module)
        for (file, rawRect) in fileCells {
            let r = offsets[file.path].map {
                Rect(x: rawRect.x + $0.x, z: rawRect.z + $0.y, w: rawRect.w, d: rawRect.d)
            } ?? rawRect
            let island = baseOf[file.path]
            let mod = island ?? ParadigmClassifier.module(of: file.path)   // top-level module by default; a base id in bases/archipelago mode
            if island == nil, !collapsed.isEmpty { unmapped.insert(mod) }
            plateBounds[mod] = plateBounds[mod].map { Self.unionRect($0, r) } ?? r
            moduleElevation[mod] = elevations[file.path] ?? 0
            moduleFiles[mod, default: []].append((file.path, file.loc))
        }
        // Re-lay each ROUND module's files as a sunflower disc at its plate centre; square plates keep
        // their treemap. Only round modules get a plateRadius (→ the slab is sized to the disc below).
        // Content-sized: the plate HUGS its packed files (discPlateRadius — the same SSOT the island
        // spread uses, so a rendered plate can never outgrow the room the layout gave it).
        for (mod, b) in plateBounds where shapeOf(mod) != .rect {
            let files = moduleFiles[mod] ?? []
            plateRadius[mod] = Self.discPlateRadius(files, unitArea: unitArea)
            // A COLLAPSED island draws no files, and its disc-packed cells are read only by surface emission,
            // which skips exactly those files (`baseOf` ∈ `collapsedBases`) — so they are not packed at all.
            // `unmapped` keeps the skip exact even if a module's name collided with a collapsed island id.
            if collapsed.contains(mod), !unmapped.contains(mod) { continue }
            for (p, rr) in Self.discPack(files, center: SIMD2<Float>(b.centerX, b.centerZ),
                                         radius: Self.discContentRadius(files, unitArea: unitArea), unitArea: unitArea) {
                discRects[p] = rr
            }
        }
        for (mod, R) in plateRadius {   // a disc-packed module's footprint is now the disc — re-derive it.
            let c = plateBounds[mod].map { SIMD2<Float>($0.centerX, $0.centerZ) } ?? .zero
            plateBounds[mod] = Rect(x: c.x - R, z: c.y - R, w: 2 * R, d: 2 * R)
        }
        for (mod, b) in plateBounds {   // plate centre (for the camera to re-frame on select)
            plateCenters[mod] = SIMD3<Float>(b.centerX, (moduleElevation[mod] ?? 0) + 1.5, b.centerZ)
        }
    }

    /// The plate-slab fill colour: a district/slab hue lifted toward soft grey (user slabs barely, so they stay
    /// VIVID; auto-bases a lot, so they read as light surfaces), brightened when focused. SHARED by the full
    /// build (`emitPlateSlabs`) and the renderer's incremental `setPlateColor` fast-path, so they never drift.
    static func slabPlateTint(_ baseColor: SIMD3<Float>, focused: Bool, userColored: Bool) -> SIMD3<Float> {
        let lightened = mix(baseColor, SIMD3<Float>(0.72, 0.74, 0.80), t: userColored ? 0.05 : 0.45)
        return focused ? lightened * 1.15 : lightened * (userColored ? 1.05 : 0.90)
    }
    static let platePad: Float = 0.7          // slab footprint padding beyond its packed files

    /// The districts of `scope` (a folder on the dissected `island`; `""`: all of it) as pickable footprints — a box over
    /// each one's files, a hair above the plate so it wins over the island's slab, owning no instances (hovering it draws
    /// its outline instead). Only where they are compact: a big packing (> districtPackAbove files) keeps each folder
    /// together; a small one packs by size and spreads every folder over the whole disc.
    private static func emitDistrictFootprints(island: String, scope: String, _ r: BoardBuildRequest, _ layout: LayoutPlan,
                                               into s: BuildState) {
        var paths: [String] = []
        var box: [String: (mn: SIMD3<Float>, mx: SIMD3<Float>)] = [:]
        var cells: [(String, Rect, Float)] = []
        for (fe, raw) in layout.fileCells where (r.baseOf[fe.path] ?? ParadigmClassifier.module(of: fe.path)) == island
                                                && (scope.isEmpty || fe.path.hasPrefix(scope + "/")) {
            let rect = layout.discRects[fe.path]
                ?? r.offsets[fe.path].map { Rect(x: raw.x + $0.x, z: raw.z + $0.y, w: raw.w, d: raw.d) } ?? raw
            cells.append((fe.path, rect, (r.elevations[fe.path] ?? 0) + (layout.fileLift[fe.path] ?? 0)))
            paths.append(fe.path)
        }
        guard paths.count > districtPackAbove else { return }
        let of = DissectLayout.districts(of: paths)
        var count: [String: Int] = [:]
        for (p, rect, y) in cells {
            guard let d = of[p], !d.hasSuffix("·rest"), !d.hasSuffix("·files") else { continue }
            let mn = SIMD3<Float>(rect.x, y - 0.02, rect.z), mx = SIMD3<Float>(rect.x + rect.w, y + 0.14, rect.z + rect.d)
            box[d] = box[d].map { (simd_min($0.mn, mn), simd_max($0.mx, mx)) } ?? (mn, mx)
            count[d, default: 0] += 1
        }
        for d in box.keys.sorted() {
            let b = box[d]!
            s.addBackdropPick(.prism, 0, b.mn, b.mx, .district(island: island, path: d, files: count[d] ?? 0), 0)
        }
    }

    /// Dissect ▸ Explode: each piece stands on its own plate — the island's shape, tinted its district's colour, a little
    /// thinner than an island's — with a soft pool of light under it. It picks as its island (a backdrop: buildings win).
    private static func emitPieces(_ pieces: [DissectPiece], shape cls: ShapeClass, into s: BuildState) {
        for piece in pieces {
            let tint = slabPlateTint(Glossary.districtColor(piece.key), focused: false, userColored: false)
            let thick = plateThickness * 0.7
            let d = 2 * piece.radius + 2 * platePad
            let scale = SIMD3<Float>(d, thick, d)
            let model = translationMatrix(SIMD3<Float>(piece.center.x, piece.top - thick, piece.center.y)) * scaleMatrix(scale)
            let local = s.addInstance(cls, GPUInstance(model: model, color: SIMD4<Float>(tint.x, tint.y, tint.z, 1),
                                                       roughness: 0.85, metalness: 0))
            // A piece is its district (click focuses it, double-click takes it apart); the leftovers are just the island's.
            let pseudo = piece.key.hasSuffix("·rest") || piece.key.hasSuffix("·files")
            if pseudo {   // …but its plate is part of its folder: a stage there keeps it (BuiltBoard.pickFolder)
                s.pickFolder[s.picks.count] = piece.key.split(separator: "/").dropLast().joined(separator: "/")
            }
            s.addBackdropPick(cls, local, SIMD3<Float>(piece.center.x - d / 2, piece.top - 0.02, piece.center.y - d / 2),
                              SIMD3<Float>(piece.center.x + d / 2, piece.top + 0.12, piece.center.y + d / 2),
                              pseudo ? .base(piece.island) : .district(island: piece.island, path: piece.key, files: piece.files))
            let gc = Glossary.districtColor(piece.key) * 0.2
            s.plateGlows.append(PlateGlow(posRadius: SIMD4<Float>(piece.center.x, piece.top - thick - 0.15, piece.center.y, d * 0.42),
                                          color: SIMD4<Float>(gc.x, gc.y, gc.z, 1)))
        }
    }
    /// Blueprint Mode (R2/R16): a planned part with no code yet stands on its slab as its role's silhouette, drawn as a
    /// ghost (flags 0x400; 0x800 while an assistant builds it) — the hologram of what is meant to stand there. It picks
    /// as its island, so a click opens the island's card and a drag carries it with the slab.
    /// Emits sculptural Semantic Cluster Super-Shapes on collapsed islands for large repos (> 1,500 files), plus
    /// individual file/function glyphs for any leaf clusters the user explicitly ungrouped (`config.ungroupedPaths`).
    private static func emitCodeClusters(_ r: BoardBuildRequest, _ layout: LayoutPlan,
                                         config: CodeClusterConfig, into s: BuildState) {
        let stream = r.streamingSelection
        if let stream, stream.macroOverviewOnly, stream.activeIslands.isEmpty { return }
        let totalLOC = r.streamedAtlas?.totalLOC ?? r.repo.files.reduce(0) { $0 + $1.loc }
        let unit = Self.unitArea(totalLoc: totalLOC)

        // Fast O(active islands) path: reuse cached per-island Super-Shape clusters with ZERO 500k-file scan!
        if let pre = r.precomputedClusters {
            for mod in pre.keys.sorted() {
                if r.hiddenIslands.contains(mod) { continue }
                if let stream, !stream.activeIslands.contains(mod) { continue }
                guard let pair = pre[mod], let plate = layout.plateBounds[mod] else { continue }
                emitClusterBatch(mod: mod, clusters: pair.clusters, looseFiles: pair.looseFiles,
                                 plate: plate, radius: layout.plateRadius[mod] ?? (min(plate.w, plate.d) * 0.5),
                                 elev: layout.moduleElevation[mod] ?? 0, unit: unit, r: r, into: s)
            }
            return
        }

        // Fallback linear scan (direct unit tests passing raw `RepoModel` without a precomputed cluster cache).
        var filesByIsland: [String: [FileEntry]] = [:]
        for f in r.repo.files {
            guard let mod = r.baseOf[f.path], r.collapsedBases.contains(mod), !r.hiddenIslands.contains(mod) else { continue }
            if let stream, !stream.activeIslands.contains(mod) { continue }
            filesByIsland[mod, default: []].append(f)
        }
        for mod in filesByIsland.keys.sorted() {
            guard let files = filesByIsland[mod], !files.isEmpty,
                  let plate = layout.plateBounds[mod] else { continue }
            let (clusters, looseFiles) = CodeClusterLayout.partitionIsland(islandKey: mod, files: files, config: config)
            emitClusterBatch(mod: mod, clusters: clusters, looseFiles: looseFiles,
                             plate: plate, radius: layout.plateRadius[mod] ?? (min(plate.w, plate.d) * 0.5),
                             elev: layout.moduleElevation[mod] ?? 0, unit: unit, r: r, into: s)
        }
    }

    private static func emitClusterBatch(mod: String, clusters: [CodeCluster], looseFiles: [FileEntry],
                                         plate: Rect, radius: Float, elev: Float, unit: Float,
                                         r: BoardBuildRequest, into s: BuildState) {
        let center = SIMD2<Float>(plate.centerX, plate.centerZ)
        let packed = CodeClusterLayout.packClusters(clusters, center: center, plateRadius: radius)
        for item in packed {
            let c = item.cluster
            var (inst, mn, mx) = shapeInstance(in: item.rect, height: item.height, shape: c.shape,
                                               color: c.color, rough: 0.42, metal: 0.14, originY: elev)
            inst.chroma = 0.85
            s.emit(c.shape, inst, mn, mx,
                   .cluster(island: mod, path: c.path, fileCount: c.fileCount, loc: c.loc,
                            role: c.roleLabel, canSubdivide: c.canSubdivide))
        }
        // Emit real individual files/functions for any leaf cluster the user ungrouped on this island.
        if !looseFiles.isEmpty {
            let looseCenter = packed.isEmpty
                ? center
                : SIMD2<Float>(center.x, center.y + max(radius * 0.42, 2.0))
            let looseRadius = packed.isEmpty ? max(radius - platePad, 1.5) : max(radius * 0.45, 2.0)
            let looseRects = Self.discPack(looseFiles.map { ($0.path, $0.loc) }, center: looseCenter,
                                           radius: looseRadius, unitArea: unit)
            for file in looseFiles {
                guard let fileRect = looseRects[file.path] else { continue }
                s.fileCenter[file.path] = SIMD3<Float>(fileRect.centerX, elev, fileRect.centerZ)
                let funcs = (r.functionsByFile[file.path] ?? [])
                    .sorted { $0.loc != $1.loc ? $0.loc > $1.loc : $0.startLine < $1.startLine }
                if r.mode == .file || funcs.isEmpty {
                    let fr = r.legend.resolve(.file, id: file.path, builtinShape: .prism, builtinColor: fileSlabColor)
                    let h = fileHeight(file.loc) * fr.heightScale
                    emitFileStripes(file: file, fileRect: fileRect, height: h, originY: elev,
                                    functions: funcs, colorOverride: nil, rough: fr.roughness, metal: fr.metalness,
                                    addInstance: s.addInstance, addPick: s.addPick)
                    s.filePos[file.path] = SIMD3<Float>(fileRect.centerX, elev + h + 0.2, fileRect.centerZ)
                } else {
                    let inner = innerRect(fileRect)
                    if inner.w > 0.001 && inner.d > 0.001 {
                        let rects = TreemapLayout.squarifyRects(funcs.map { Double($0.loc) }, in: inner)
                        for (k, fn) in funcs.enumerated() {
                            let bi = glyphStyle(for: fn.kind)
                            let h = funcHeight(fn.loc)
                            let (inst, mn, mx) = shapeInstance(in: rects[k], height: h, shape: bi.shape,
                                                               color: bi.color, rough: 0.45, metal: 0.08, originY: elev)
                            s.emit(bi.shape, inst, mn, mx, .function(fn))
                            s.positions[fn.id] = SIMD3<Float>(rects[k].centerX, elev + h, rects[k].centerZ)
                        }
                    }
                }
            }
        }
    }

    /// High-level Blueprint Containers rendered as sculptural 3D architectural platforms (C4 Level 2 expanded floor
    /// plinths enclosing member components) or solid district monoliths (C4 Level 1 collapsed / empty containers).
    private static func emitBlueprintPlatforms(_ platforms: [BlueprintPlatform],
                                               addInstance: (ShapeClass, GPUInstance) -> Int,
                                               addPick: (ShapeClass, Int, SIMD3<Float>, SIMD3<Float>, HoverTarget, Int) -> Void,
                                               addBackdropPick: (ShapeClass, Int, SIMD3<Float>, SIMD3<Float>, HoverTarget, Int) -> Void,
                                               plateGlows: inout [PlateGlow]) {
        for p in platforms {
            let key = BlueprintProjection.containerKey(p.id)
            let padMesh = p.shape.shapeClass
            let foot = p.footprintScaleXZ
            let halfX = foot.x * 0.5, halfZ = foot.z * 0.5
            let padMin = SIMD3<Float>(p.centerX - halfX, p.y - 1.2, p.centerZ - halfZ)
            let padMax = SIMD3<Float>(p.centerX + halfX, p.y + 0.12, p.centerZ + halfZ)
            if p.collapsed {
                // C4 Level 1 architectural monolith: matte base pad (in chosen PlateShape) + matching sculpted satin block.
                // Both meshes register count=1 picks under `.base(key)` so live dragging moves pad + block together.
                let padH: Float = 1.0
                let padColor = mix(SIMD3<Float>(0.16, 0.19, 0.25), p.color, t: 0.34)
                let padModel = translationMatrix(SIMD3<Float>(p.centerX, p.y - padH * 0.5, p.centerZ))
                             * scaleMatrix(SIMD3<Float>(foot.x, padH, foot.z))
                let padLocal = addInstance(padMesh, GPUInstance(model: padModel, color: SIMD4<Float>(padColor, 1),
                                                                roughness: 0.88, metalness: 0.04))
                addBackdropPick(padMesh, padLocal,
                                SIMD3<Float>(padMin.x, p.y - padH, padMin.z), padMax, .base(key), 1)

                let bodyMesh: ShapeClass = (p.shape == .rect) ? .cappedPrism : padMesh
                let mw = min(foot.x * 0.62, 32 * max(p.scale, 0.8))
                let md = min(foot.z * 0.58, 26 * max(p.scale, 0.8))
                let mh: Float = 9.5 * min(max(p.scale, 0.75), 1.5)
                let bodyColor = mix(SIMD3<Float>(0.20, 0.24, 0.32), p.color, t: 0.64)
                let bodyModel = translationMatrix(SIMD3<Float>(p.centerX, p.y, p.centerZ))
                              * scaleMatrix(SIMD3<Float>(mw, mh, md))
                let local = addInstance(bodyMesh, GPUInstance(model: bodyModel, color: SIMD4<Float>(bodyColor, 1),
                                                              roughness: 0.62, metalness: 0.10))
                addPick(bodyMesh, local,
                        SIMD3<Float>(padMin.x, p.y - padH, padMin.z),
                        SIMD3<Float>(padMax.x, p.y + mh, padMax.z), .base(key), 1)
                let glowR = max(foot.x, foot.z) * 0.62
                plateGlows.append(PlateGlow(posRadius: SIMD4<Float>(p.centerX, p.y - padH, p.centerZ, glowR),
                                            color: SIMD4<Float>(p.color * 0.45, 0.32)))
            } else {
                // C4 Level 2 expanded district floor plinth: matte architectural slate in chosen PlateShape (rect/octagon/circle).
                // Registered as a BACKDROP pick with count=1:
                //  - backdrop=true guarantees any blueprint node standing on top ALWAYS wins hover/click/drag.
                //  - count=1 guarantees live dragging the district floor carries its GPU plinth (never left behind).
                let h: Float = 1.2
                let floorColor = mix(SIMD3<Float>(0.15, 0.18, 0.24), p.color, t: 0.24)
                let floorModel = translationMatrix(SIMD3<Float>(p.centerX, p.y - h * 0.55, p.centerZ))
                               * scaleMatrix(SIMD3<Float>(foot.x, h, foot.z))
                let local = addInstance(padMesh, GPUInstance(model: floorModel, color: SIMD4<Float>(floorColor, 1),
                                                             roughness: 0.94, metalness: 0.02))
                addBackdropPick(padMesh, local, padMin, padMax, .base(key), 1)
                let glowR = max(foot.x, foot.z) * 0.58
                plateGlows.append(PlateGlow(posRadius: SIMD4<Float>(p.centerX, p.y - h, p.centerZ, glowR),
                                            color: SIMD4<Float>(p.color * 0.30, 0.22)))
            }
        }
    }

    static let ghostBit: UInt32 = 0x400, buildingBit: UInt32 = 0x800
    private static func emitBlueprintShells(_ shells: [String: BlueprintShell], plateBounds: [String: Rect],
                                            moduleElevation: [String: Float], hidden: Set<String>,
                                            addInstance: (ShapeClass, GPUInstance) -> Int,
                                            addPick: (ShapeClass, Int, SIMD3<Float>, SIMD3<Float>, HoverTarget, Int) -> Void) {
        for (key, shell) in shells.sorted(by: { $0.key < $1.key }) where !hidden.contains(key) {
            guard let b = plateBounds[key] else { continue }
            let elev = moduleElevation[key] ?? 0
            let s = min(max(shell.scale, 0.5), 2.5)
            let w = max(min(b.w, b.d) * 0.62, 2) * s
            let h = max(w * 1.15, 6 * s)
            let model = translationMatrix(SIMD3<Float>(b.centerX, elev, b.centerZ)) * scaleMatrix(SIMD3<Float>(w, h, w))
            let inst = GPUInstance(model: model, color: SIMD4<Float>(shell.color, 1),
                                   flags: ghostBit | (shell.building ? buildingBit : 0), roughness: 0.4)
            let local = addInstance(shell.shape, inst)
            // Generous RTS unit hit volume covering both silhouette and base halo ring so individual nodes
            // (Entry, Process, Route, Endpoint…) are crisp to select and drag even from high architectural zoom.
            let pickHalf = max(w * 0.5, 3.6 * s)
            let pickH = max(h, 7.5 * s)
            addPick(shell.shape, local, SIMD3<Float>(b.centerX - pickHalf, elev, b.centerZ - pickHalf),
                    SIMD3<Float>(b.centerX + pickHalf, elev + pickH, b.centerZ + pickHalf), .base(key), 1)
        }
    }

    static let plateThickness: Float = 0.32   // slab Y thickness (so it doesn't vanish edge-on when tumbling)
    /// A round (octagon/circle) plate's scale for a given disc radius — SHARED by `emitPlateSlabs` and the
    /// renderer's incremental `setPlateRadius`, so a live edge-drag can't drift from a full rebuild.
    static func roundPlateScale(radius R: Float) -> SIMD3<Float> { let d = 2 * R + 2 * platePad; return SIMD3<Float>(d, plateThickness, d) }

    /// Plate-base tier: one thick, light, pickable foundation slab under each module's cluster + its faint
    /// anchor light-pool. Round plates size the slab to their disc; rect plates to their footprint. Extracted
    /// from `build()` (golden-test-locked).
    private static func emitPlateSlabs(repo: RepoModel, plateBounds: [String: Rect], plateRadius: [String: Float],
                                       moduleElevation: [String: Float], focusedModule: String?,
                                       shapeOf: (String) -> PlateShape, plateKeyOf: (String) -> String,
                                       plateColors: [String: SIMD3<Float>], plateCaptions: [String: String],
                                       plateAutoCaptions: [String: String],
                                       plateSubcaptions: [String: String],
                                       hubBases: Set<String> = [], dimmedBases: Set<String> = [],
                                       horizonBases: Set<String> = [],
                                       waterNames: Bool = true, tilted: Set<String> = [],
                                       ghostSlabs: Set<String> = [], bare: Set<String> = [],
                                       addInstance: (ShapeClass, GPUInstance) -> Int,
                                       addPick: (ShapeClass, Int, SIMD3<Float>, SIMD3<Float>, HoverTarget, Int) -> Void,
                                       plateGlows: inout [PlateGlow], packageLabels: inout [PackageLabel]) {
        func slabColor(_ mod: String) -> SIMD3<Float> { plateColors[mod] ?? Glossary.districtColor(mod) }
        var moduleRepFile: [String: String] = [:]   // plate key → a file in it (the slab's pick target)
        for f in repo.files { let mm = plateKeyOf(f.path); if moduleRepFile[mm] == nil { moduleRepFile[mm] = f.path } }
        // `bare`: an exploded island — its pieces, each on its own plate, ARE the island; an emptied slab under them
        // would only show the water's quad fighting its top face.
        for (mod, b) in plateBounds.sorted(by: { $0.key < $1.key }) where !mod.hasPrefix("container:") && !bare.contains(mod) {
            let pad: Float = Self.platePad
            let rect = Rect(x: b.x - pad, z: b.z - pad, w: b.w + 2 * pad, d: b.d + 2 * pad)
            let focused = focusedModule == mod
            // Planned/building blueprint parts with no code yet stand as clean ghost silhouettes on a thin base ring
            // (no heavy octagon stone slab until real files land in their folder). Keep a tight contact shadow so they
            // feel anchored on their elevation tier; bounds, picks, focus, drag and pills all continue to work via the ghost.
            if ghostSlabs.contains(mod) {
                let elev = moduleElevation[mod] ?? 0
                let gc = slabColor(mod) * (focused ? 0.28 : 0.16)
                plateGlows.append(PlateGlow(posRadius: SIMD4<Float>(rect.centerX, elev - 0.14, rect.centerZ, min(rect.w, rect.d) * 0.34),
                                            color: SIMD4<Float>(gc.x, gc.y, gc.z, 1)))
                continue
            }
            // A clean, LIGHT slab (not a dark plate that swallows the view from a distance): the district hue
            // lifted toward a soft light grey, so plates read as bright surfaces. Selected pops brighter.
            // A USER-coloured slab keeps its colour VIVID (barely lifted) so it stands out from the muted
            // auto-base islands — the whole point of a user slab is "I can spot it".
            let userColored = plateColors[mod] != nil
            // Content primacy (auto plates only — a user colour is sacred): a NON-CODE island (docs,
            // static content) desaturates toward its own grey so behavior-bearing terrain stays the
            // star; the clustering-flagged HUB gets a small lift + a whisper of emissive below.
            var district = slabColor(mod)
            if !userColored, dimmedBases.contains(mod) {
                let luma = SIMD3<Float>(repeating: district.x * 0.299 + district.y * 0.587 + district.z * 0.114)
                district = mix(district, luma, t: 0.6) * 0.94
            }
            let isHorizon = horizonBases.contains(mod)
            var tint = slabPlateTint(district, focused: focused, userColored: userColored)
            let isHub = !userColored && hubBases.contains(mod)
            if isHorizon, !focused {
                // Zone 1 atmospheric horizon silhouette: muted matte disc so active Zone 0 islands stay hero landmarks.
                let luma = SIMD3<Float>(repeating: tint.x * 0.299 + tint.y * 0.587 + tint.z * 0.114)
                tint = mix(tint, luma, t: 0.55) * 0.78
            } else if isHub, !focused { tint *= 1.08 }
            let cls = shapeOf(mod).shapeClass
            // Round plates pack their files into a disc (radius plateRadius), so the slab is sized to that disc
            // — tight, no empty corners. A rect plate stays a rect; a non-disc-packed round plate falls back.
            let scale: SIMD3<Float>   // thick enough (0.32) that a plate doesn't vanish edge-on when rotating
            if cls == .prism { scale = SIMD3<Float>(rect.w, Self.plateThickness, rect.d) }
            else if let R = plateRadius[mod] { scale = Self.roundPlateScale(radius: R) }
            else { let diag = sqrt(rect.w * rect.w + rect.d * rect.d); scale = SIMD3<Float>(diag, Self.plateThickness, diag) }
            let elev = moduleElevation[mod] ?? 0
            // Seat the plate's TOP face on the file plane (elev). Meshes are unit y∈[0,1] (bottom-origin), so a
            // plate translated to `elev` would occupy [elev, elev+thickness] — its top would rise ABOVE where
            // glyphs seat (their bottoms are at elev) and BURY them (a 0.22-tall module slab vanishes under the
            // 0.32 plate). Drop the plate by its full thickness so its top face lands exactly on elev and glyphs
            // rest ON the surface. scale.y == plateThickness for every plate shape (prism / round / fallback).
            let model = translationMatrix(SIMD3<Float>(rect.centerX, elev - scale.y, rect.centerZ)) * scaleMatrix(scale)
            var slabInst = GPUInstance(model: model, color: SIMD4<Float>(tint.x, tint.y, tint.z, 1),
                                       roughness: 0.85, metalness: 0)
            if focused { slabInst.emissive = 0.15 }   // a SUBTLE glow marks the selected plate — focus already reads from the dimmed neighbours + brighter tint + recenter; a strong emissive over a wide plate blooms to a white blob in HDR (esp. a dense/vivid island)
            else if isHub { slabInst.emissive = 0.05 }   // the hub's whisper — well below the focus pop, never blooms
            let local = addInstance(cls, slabInst)
            // The slab's pick target: in the bases/archipelago layout the plate key IS a base id, so picking
            // the bare island resolves to the WHOLE base (→ its info card + focus); otherwise fall back to a
            // representative file (plates/galaxy layout, where a plate has no Base record).
            let slabTarget: HoverTarget? = (mod.hasPrefix("base:") || mod.hasPrefix("slab:")) ? .base(mod) : moduleRepFile[mod].map { .file($0) }
            if let slabTarget {                      // pick the slab → select this plate (boxes on top win first)
                addPick(cls, local, SIMD3<Float>(rect.x, elev - 0.02, rect.z),
                        SIMD3<Float>(rect.x + rect.w, elev + 0.12, rect.z + rect.d), slabTarget, 1)
            }
            // Zone 1 horizon proxies skip contact shadows & water text decals (1 bare slab solid only).
            if isHorizon { continue }
            // A faint light-pool / contact shadow hugging the plate UNDERSIDE (now elev − thickness), tinted by
            // its district — a subtle anchor in the void. Must track the plate down, or the shadow disc bands the
            // octagon's sides at mid-height instead of grounding it (the plate-overlay rubber-band invariant).
            let gc = district * (focused ? 0.30 : isHub ? 0.24 : 0.18)   // dimmed islands pool dimmer; the hub anchors a touch warmer
            plateGlows.append(PlateGlow(posRadius: SIMD4<Float>(rect.centerX, elev - scale.y - 0.15, rect.centerZ, scale.x * 0.42),
                                        color: SIMD4<Float>(gc.x, gc.y, gc.z, 1)))
            // The island's NAME is printed like a map label on the water just in FRONT of it — never on the plate,
            // where its own buildings covered it (QA-04: "MCP & AGENT" ran through the glyph carpet). A name the
            // person gave (a slab, a renamed island) prints in bright ink, an automatic one muted, so "named by me"
            // still reads at a glance. Both belong to their island (`owner`): they ride it when it moves.
            // Only where there IS water under it (B2, QA3-02): an island raised above the water, or tipped so its
            // column leans, would have its name hang in the air — seen from above, over whatever island is lower.
            // Such an island is named by its pill alone (BoardLabels.islandAnchors).
            let onWater = waterNames && abs(elev) < 0.01 && !tilted.contains(mod)
            let side = min(scale.x, scale.z) * 0.62
            let front = rect.z + rect.d                       // the plate's front edge (the default read direction)
            var nameBottom = front
            if onWater, let name = plateCaptions[mod] ?? plateAutoCaptions[mod] {
                let mine = plateCaptions[mod] != nil
                let half = side * (mine ? 0.62 : isHub ? 0.58 : 0.5)   // a name the person gave prints largest; the hub's a touch larger
                let z = front + half * 0.55
                packageLabels.append(PackageLabel(center: SIMD3<Float>(rect.centerX, elev + 0.04, z), half: half, text: name,
                                                  faceUp: true, muted: !mine, owner: mod, atlas: true))
                nameBottom = z + half * 0.5
            }
            if onWater, let sub = plateSubcaptions[mod] {
                // The CAPTION — a smaller second line under the name, on the water too (a signature under the title).
                let half = side * 0.3
                packageLabels.append(PackageLabel(center: SIMD3<Float>(rect.centerX, elev + 0.04, nameBottom + half * 0.45),
                                                  half: half, text: sub, faceUp: true, owner: mod, atlas: true))
            }
        }
    }

    /// Inter-base bundles (archipelago mode): one arched ribbon-bundle per `BaseLink`, from the source
    /// island's perimeter (facing the target) to the target island's perimeter, lifted over the gap.
    /// Thickness = a small fan of parallel arcs whose count grows with the link weight, so heavier
    /// dependency bundles read as fatter. Colour = the layering diagnostic (E2): inward/toward-core = cool
    /// teal (healthy), inner→outer = red (a layering violation), lateral peers = faint amber. The hub island
    /// — which every other base links into — becomes the visual centre by fan-in, ringed by cool inward links.
    private static func emitBaseLinks(baseLinks: [BaseLink], plateCenters: [String: SIMD3<Float>],
                                      plateBounds: [String: Rect], plateRadius: [String: Float],
                                      verdicts: [String: Int] = [:],
                                      segments: inout [LineSeg]) {
        guard !baseLinks.isEmpty else { return }
        func radius(_ id: String) -> Float {
            if let r = plateRadius[id] { return r }
            if let b = plateBounds[id] { return max(b.w, b.d) * 0.5 }
            return 1
        }
        // Layering (E2): a base's net OUTWARD flow ranks it from core (low — depended-upon by many) to
        // volatile edge (high — depends on many). A link toward a MORE-core base is inward/healthy (cool); a
        // link toward a MORE-outer base is a layering violation (red); equal rank is a lateral peer (faint).
        var inbound: [String: Int] = [:], outbound: [String: Int] = [:]
        for l in baseLinks { outbound[l.from, default: 0] += l.weight; inbound[l.to, default: 0] += l.weight }
        func rank(_ b: String) -> Int { (outbound[b] ?? 0) - (inbound[b] ?? 0) }
        // On dense federations (>120 inter-island pairs, e.g. 40+ Chromium districts), keep all rule-breaking links,
        // each island's single heaviest outgoing highway, and the top-weighted highways overall so the dependency web
        // reads cleanly instead of turning into an opaque white static cloud. Small/normal repos emit every link.
        let shownLinks: [BaseLink]
        if baseLinks.count > 120 {
            let sorted = baseLinks.sorted {
                if $0.weight != $1.weight { return $0.weight > $1.weight }
                return ($0.from, $0.to) < ($1.from, $1.to)
            }
            var kept: [BaseLink] = []
            var seenPairs = Set<String>()
            var bestOutSeen = Set<String>()
            // 1. Always preserve rule violations.
            for l in sorted where verdicts[l.from + "\t" + l.to] == -1 {
                if seenPairs.insert(l.from + "\t" + l.to).inserted { kept.append(l); bestOutSeen.insert(l.from) }
            }
            // 2. Keep each island's single strongest outgoing dependency so no district looks orphaned.
            for l in sorted where !bestOutSeen.contains(l.from) {
                bestOutSeen.insert(l.from)
                if seenPairs.insert(l.from + "\t" + l.to).inserted { kept.append(l) }
            }
            // 3. Fill up to 120 total heaviest architectural highways.
            for l in sorted where kept.count < 120 {
                if seenPairs.insert(l.from + "\t" + l.to).inserted { kept.append(l) }
            }
            shownLinks = kept
        } else {
            shownLinks = baseLinks
        }
        let up = SIMD3<Float>(0, 1, 0)
        for link in shownLinks {
            guard let ca = plateCenters[link.from], let cb = plateCenters[link.to] else { continue }
            var d = cb - ca; d.y = 0
            let len = simd_length(d)
            guard len > 0.001 else { continue }
            let dir = d / len
            let a = ca + dir * radius(link.from)        // anchor on the source island's rim, facing the target
            let b = cb - dir * radius(link.to)          // anchor on the target island's rim
            let perp = SIMD3<Float>(-dir.z, 0, dir.x)
            let span = simd_length(b - a)
            let ctrlLift = up * (span * 0.18 + 1.2)     // arc height over the gap
            let n = max(1, min(5, 1 + Int((log2(Double(max(1, link.weight)) + 1)).rounded(.down))))  // thickness ∝ weight
            let intensity = Float(min(1.0, 0.5 + Double(link.weight) * 0.05))
            let ru = rank(link.from), rv = rank(link.to)
            let color: SIMD3<Float>
            if !verdicts.isEmpty {
                // C7: the person's or an assistant's own rules judge the link — a break is red, an allowed link cool,
                // one no rule covers a faint neutral. (No rules: the inferred layering below, byte for byte.)
                switch verdicts[link.from + "\t" + link.to] ?? 0 {
                case -1: color = SIMD3<Float>(0.96, 0.26, 0.22) * (0.7 + 0.3 * intensity)
                case 1:  color = SIMD3<Float>(0.30, 0.55 + 0.30 * intensity, 0.88)
                default: color = SIMD3<Float>(0.62, 0.64, 0.68) * 0.6
                }
            } else if rv < ru {        // toward the core — healthy (cool teal)
                color = SIMD3<Float>(0.30, 0.55 + 0.30 * intensity, 0.88)
            } else if rv > ru { // inner → outer — a layering violation (red)
                color = SIMD3<Float>(0.96, 0.26, 0.22) * (0.7 + 0.3 * intensity)
            } else {            // peer / lateral (faint amber)
                color = SIMD3<Float>(0.85, 0.70, 0.42) * 0.7
            }
            // Energy-normalise the fan: n parallel strands add up in HDR, so without this a heavy bundle
            // clipped to a white glow-pipe and the layering colour (teal/red — the E2 diagnostic) was
            // unreadable exactly where it matters. A fat bundle should read WIDER, only mildly brighter.
            let strandColor = color * (0.45 + 0.55 / sqrt(Float(n)))
            let steps = 7
            for k in 0..<n {
                let off = perp * (Float(k) - Float(n - 1) * 0.5) * 0.28
                let aa = a + off, bb = b + off
                let ctrl = (aa + bb) * 0.5 + ctrlLift
                var prev = aa
                var strand: [LineSeg] = []
                for sIdx in 1...steps {                  // quadratic bezier arc over the gap
                    let t = Float(sIdx) / Float(steps), omt = 1 - Float(sIdx) / Float(steps)
                    let p = omt * omt * aa + 2 * omt * t * ctrl + t * t * bb
                    strand.append(LineSeg(a: prev, b: p, color: strandColor))
                    prev = p
                }
                segments.append(contentsOf: strand.joined())
            }
        }
    }

    /// Sky tier: a glowing channel beacon per outside-world I/O channel (per-plate above its plate, or fixed
    /// global anchors on the single board) + an energy beam from each touching file/function up to it.
    /// Extracted from `build()` (golden-test-locked); the file/function beam dispatch is shared by an
    /// anchor-resolver closure (was two near-duplicate branches).
    private static func emitSkyChannels(externalRefs: [ExternalRef], mode: ViewMode, platesActive: Bool, showSky: Bool,
                                        plateBounds: [String: Rect], moduleElevation: [String: Float],
                                        filePos: [String: SIMD3<Float>], positions: [String: SIMD3<Float>],
                                        collapsed: Set<String> = [],
                                        plateKeyOf: (String) -> String,
                                        emitCapsule: (GPUInstance, SIMD3<Float>, SIMD3<Float>, HoverTarget) -> Void,
                                        segments: inout [LineSeg], linksBySelectable: inout [String: [LineSeg]]) {
        // An energy beam: a few segments brightening from dim at the box to a hot (HDR, whitened) tip at the
        // beacon, so it reads as light flowing up the channel and blooms where it meets the anchor.
        func addBeam(file: String, key: String, channel: ExternalChannel, from: SIMD3<Float>, to: SIMD3<Float>) {
            let end = to - SIMD3<Float>(0, 1.1, 0)
            let c = Glossary.channelColor(channel)
            let dim = c * 0.5
            let hot = (c * 0.72 + SIMD3<Float>(1, 1, 1) * 0.28) * 1.5   // HDR whitened tip — bright but won't bloom into a sun
            let n = 10                                                  // smoother beam
            let beam = (0..<n).map { i -> LineSeg in
                let t0 = Float(i) / Float(n), t1 = Float(i + 1) / Float(n)
                return LineSeg(a: from + (end - from) * t0, b: from + (end - from) * t1, color: dim + (hot - dim) * ((t0 + t1) * 0.5))
            }.joined()
            segments.append(contentsOf: beam)
            // A beam belongs to BOTH ends: it glows when its channel OR its file/function is selected.
            linksBySelectable["ch:\(channel.rawValue)", default: []].append(contentsOf: beam)
            linksBySelectable[key, default: []].append(contentsOf: beam)
        }
        // Shared file/function beam dispatch — the only difference between the per-plate + global branches is
        // where a (module, channel) pair's anchor lives, resolved by `anchorFor`.
        func dispatchBeams(anchorFor: (_ mod: String, _ ch: ExternalChannel) -> SIMD3<Float>?) {
            if mode == .file {
                var seen = Set<String>()
                for ref in externalRefs {
                    let file = String(ref.functionID.prefix(while: { $0 != "#" }))
                    let mod = plateKeyOf(file)
                    guard seen.insert(file + "|" + ref.channel.rawValue).inserted,
                          let from = filePos[file], let to = anchorFor(mod, ref.channel) else { continue }
                    addBeam(file: file, key: file, channel: ref.channel, from: from, to: to)
                }
            } else {
                for ref in externalRefs {
                    let mod = plateKeyOf(String(ref.functionID.prefix(while: { $0 != "#" })))
                    guard let from = positions[ref.functionID], let to = anchorFor(mod, ref.channel) else { continue }
                    addBeam(file: ref.functionID, key: ref.functionID, channel: ref.channel, from: from, to: to)
                }
            }
        }
        if showSky && platesActive {
            // Per-(plate, channel) anchor: above the plate, fanned out so multiple channels stay legible.
            // Grouped by plateKeyOf — the SAME key the plates themselves use — so the archipelago works
            // too: grouping by top-level module while bases keyed plates by base id made every
            // `plateBounds[mod]` lookup miss, and the whole sky tier silently vanished in bases mode.
            var chByModule: [String: Set<ExternalChannel>] = [:]
            for ref in externalRefs {
                let file = String(ref.functionID.prefix(while: { $0 != "#" }))
                let mod = plateKeyOf(file)
                if !collapsed.isEmpty && collapsed.contains(mod) { continue }
                chByModule[mod, default: []].insert(ref.channel)
            }
            var anchorAt: [String: SIMD3<Float>] = [:]   // "module|channel" → anchor
            for (mod, chs) in chByModule {
                guard let plate = plateBounds[mod] else { continue }
                let elev = moduleElevation[mod] ?? 0
                let ordered = chs.sorted { $0.rawValue < $1.rawValue }
                let n = max(ordered.count, 1)
                let ring = max(min(plate.w, plate.d) * 0.35, 1.2)
                for (i, ch) in ordered.enumerated() {
                    let ang = Float(i) / Float(n) * 2 * Float.pi
                    let p = SIMD3<Float>(plate.centerX + cos(ang) * ring, elev + Glossary.skyHeight, plate.centerZ + sin(ang) * ring)
                    anchorAt["\(mod)|\(ch.rawValue)"] = p
                    let c = Glossary.channelColor(ch)
                    var inst = GPUInstance(model: translationMatrix(p - SIMD3<Float>(0, 1.1, 0)) * scaleMatrix(SIMD3<Float>(1.0, 1.7, 1.0)),
                                           color: SIMD4<Float>(c.x, c.y, c.z, 1))
                    inst.emissive = 1.3   // channel beacon glows → blooms (the "energy" cue)
                    emitCapsule(inst, SIMD3<Float>(p.x - 0.6, p.y - 1.1, p.z - 0.6), SIMD3<Float>(p.x + 0.6, p.y + 1.1, p.z + 0.6), .channel(ch))
                }
            }
            dispatchBeams { mod, ch in anchorAt["\(mod)|\(ch.rawValue)"] }
        } else {
            let usedChannels = showSky ? Set(externalRefs.map { $0.channel }).sorted(by: { $0.rawValue < $1.rawValue }) : []
            var anchorPos: [ExternalChannel: SIMD3<Float>] = [:]
            for ch in usedChannels {
                let p = Glossary.skyAnchorPosition(ch)
                anchorPos[ch] = p
                let c = Glossary.channelColor(ch)
                var inst = GPUInstance(model: translationMatrix(p - SIMD3<Float>(0, 1.1, 0)) * scaleMatrix(SIMD3<Float>(1.3, 2.2, 1.3)),
                                       color: SIMD4<Float>(c.x, c.y, c.z, 1))
                inst.emissive = 1.3   // channel beacon glows → blooms (the "energy" cue)
                emitCapsule(inst, SIMD3<Float>(p.x - 0.7, p.y - 1.1, p.z - 0.7), SIMD3<Float>(p.x + 0.7, p.y + 1.1, p.z + 0.7), .channel(ch))
            }
            dispatchBeams { _, ch in anchorPos[ch] }
        }
    }

    /// Surface call-flow tier: cross-file arcs by default (deduped + capped), per-function arcs cached for
    /// selection. Cross-PLATE flows route along a common floor; intra-plate keep the direct lifted arc.
    /// Extracted from `build()` as a self-contained phase (golden-test-locked).
    private static func emitCallFlow(callEdges: [CallEdge], mode: ViewMode, platesActive: Bool,
                                     filePos: [String: SIMD3<Float>], positions: [String: SIMD3<Float>],
                                     plateKeyOf: (String) -> String,
                                     segments: inout [LineSeg], linksBySelectable: inout [String: [LineSeg]]) {
        // Intra- vs cross-PLATE routing keys by plateKeyOf (the plates' own keys): with island layouts,
        // two files re-homed onto the SAME slab were "cross-module" by top-level dir and got a floor-routed
        // detour (and same-dir files split across islands got a direct arc clipping through the gap).
        let floorY: Float = 0.25
        func flowArc(_ a: SIMD3<Float>, _ b: SIMD3<Float>, modA: String, modB: String,
                     from: SIMD3<Float>, to: SIMD3<Float>) -> [LineSeg] {
            (platesActive && modA != modB) ? floorRoutedArc(a, b, floorY: floorY, from: from, to: to)
                                           : arc(a, b, from: from, to: to)
        }
        if mode == .file {
            // File-level: aggregate cross-file call edges to one arc per file pair.
            var seen = Set<String>()
            for e in callEdges {
                let fa = String(e.fromID.prefix(while: { $0 != "#" }))
                let fb = String(e.toID.prefix(while: { $0 != "#" }))
                if fa == fb { continue }
                guard seen.insert(fa + "→" + fb).inserted,
                      let a = filePos[fa], let b = filePos[fb] else { continue }
                let segs = flowArc(a, b, modA: plateKeyOf(fa), modB: plateKeyOf(fb),
                                   from: Glossary.flowFrom, to: Glossary.flowTo)
                segments.append(contentsOf: segs)
                linksBySelectable[fa, default: []].append(contentsOf: segs)
                linksBySelectable[fb, default: []].append(contentsOf: segs)
            }
        } else {
            // Function-level. A large repo can have >100k cross-file call edges; one 12-seg arc each
            // explodes geometry (a 853-file repo produced 2.7M segments). So the DEFAULT overview is
            // deduped to one arc per file-pair and hard-capped; per-function selection arcs (shown only on
            // pick) are cached upfront but budget-bounded.
            var seenPairs = Set<String>()
            var flowBudget = maxFlowPairs
            var selBudget = maxSelectionArcEdges
            for e in callEdges {
                guard let a = positions[e.fromID], let b = positions[e.toID] else { continue }
                let fa = String(e.fromID.prefix(while: { $0 != "#" }))
                let fb = String(e.toID.prefix(while: { $0 != "#" }))
                let mA = plateKeyOf(fa)
                let mB = plateKeyOf(fb)
                if selBudget > 0 {
                    selBudget -= 1
                    let sel = flowArc(a, b, modA: mA, modB: mB, from: Glossary.selFrom, to: Glossary.selTo)
                    linksBySelectable[e.fromID, default: []].append(contentsOf: sel)
                    linksBySelectable[e.toID, default: []].append(contentsOf: sel)
                }
                if fa != fb, flowBudget > 0, seenPairs.insert(fa + "→" + fb).inserted {
                    flowBudget -= 1
                    segments.append(contentsOf: flowArc(a, b, modA: mA, modB: mB, from: Glossary.flowFrom, to: Glossary.flowTo))
                }
            }
        }
    }

    private static func arc(_ a: SIMD3<Float>, _ b: SIMD3<Float>,
                            from: SIMD3<Float>, to: SIMD3<Float>) -> [LineSeg] {
        let dist = simd_length(b - a)
        let lift = min(max(dist * 0.28, 0.6), 4.5)
        let ctrl = (a + b) * 0.5 + SIMD3<Float>(0, lift, 0)
        let steps = 12
        var pts: [SIMD3<Float>] = []
        pts.reserveCapacity(steps + 1)
        for i in 0...steps {
            let t = Float(i) / Float(steps)
            let u = 1 - t
            pts.append(u * u * a + 2 * u * t * ctrl + t * t * b)   // quadratic bézier
        }
        var segs: [LineSeg] = []
        for i in 0..<pts.count - 1 {
            let t = (Float(i) + 0.5) / Float(steps)
            segs.append(LineSeg(a: pts[i], b: pts[i + 1], color: from + (to - from) * t))
        }
        return segs.joined()
    }

    // A cross-plate flow routed via a common floor: drop straight down from `a`, travel the floor as a
    // gently-lifted arc, then rise to `b`. Reads as "leave the plate, cross on the ground, climb the other".
    private static func floorRoutedArc(_ a: SIMD3<Float>, _ b: SIMD3<Float>, floorY: Float,
                                       from: SIMD3<Float>, to: SIMD3<Float>) -> [LineSeg] {
        let aFloor = SIMD3<Float>(a.x, floorY, a.z)
        let bFloor = SIMD3<Float>(b.x, floorY, b.z)
        var segs: [LineSeg] = [LineSeg(a: a, b: aFloor, color: from)]
        segs.append(contentsOf: arc(aFloor, bFloor, from: from, to: to))
        segs.append(LineSeg(a: bFloor, b: b, color: to))
        segs = segs.joined()   // down, across, up: one line
        return segs
    }
}
