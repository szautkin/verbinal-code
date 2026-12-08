import simd

/// Pure, stateless board-layout math: file-path → board position offsets for the treemap base layout and
/// the plate / volatility-galaxy spatial modes, plus the small NodeID→file and group-colour helpers the
/// layout/overlay code shares. Extracted verbatim from AppModel (which keeps thin static forwarders so the
/// public `AppModel.xxx` surface the tests call is unchanged). No instance state, nothing actor-isolated —
/// every function is `nonisolated static`, matching the repo's pure-helper idiom (CycleDetection / CodeGraph
/// / IncrementalAnalysis are all enums).
enum BoardLayout {
    /// File path → its (un-offset) treemap centre on the board — the deterministic base layout the onion
    /// arranger computes ring offsets against.
    nonisolated static func treemapCenters(repo: RepoModel) -> [String: SIMD2<Float>] {
        GlobalTreemap(repo: repo).centers
    }

    /// File-path → XZ offset that relocates each file from its global treemap spot into its MODULE's plate.
    /// A nested squarified layout: the top-level directories are laid out as weighted plates (area ∝ total
    /// LOC) over a larger board, each inset by a gap; a file is then treemapped WITHIN its plate. The result
    /// is "spatial separation, not one plate but many" carried entirely by the offsets seam — so the
    /// renderer, picks, highlights and walkers all follow with no scene/renderer change. Deterministic
    /// (modules sorted). Returns nil when there's nothing to separate (≤1 module).
    nonisolated static func plateFileOffsets(repo: RepoModel?, centers: [String: SIMD2<Float>]? = nil) -> [String: SIMD2<Float>]? {
        guard let repo, repo.files.count > 1 else { return nil }
        var byModule: [String: [FileEntry]] = [:]
        for f in repo.files {
            let top = f.path.contains("/") ? String(f.path.prefix(while: { $0 != "/" })) : "·root"
            byModule[top, default: []].append(f)
        }
        guard byModule.count > 1 else { return nil }   // one module → no separation to do

        let global = centers ?? Self.treemapCenters(repo: repo)   // the cached `GlobalTreemap` when the caller has one
        let b = Glossary.boardSize * 1.6   // give the separated plates more total room than a single board
        // 1) lay out the MODULES as weighted pseudo-cells (area ∝ total LOC), sorted for determinism.
        let modulePseudo = byModule.keys.sorted().map { mod in
            FileEntry(path: mod, loc: max(1, byModule[mod]!.reduce(0) { $0 + $1.loc }), bytes: 0)
        }
        let (moduleCells, _) = TreemapLayout.compute(files: modulePseudo,
                                                     rect: Rect(x: -b / 2, z: -b / 2, w: b, d: b))
        var offs: [String: SIMD2<Float>] = [:]
        for (pseudo, rect) in moduleCells {
            guard let files = byModule[pseudo.path] else { continue }
            // 2) inset the module rect to leave a gap between plates, then treemap its files inside.
            let gap = min(rect.w, rect.d) * 0.12
            let plate = Rect(x: rect.x + gap, z: rect.z + gap,
                             w: max(rect.w - 2 * gap, 0.5), d: max(rect.d - 2 * gap, 0.5))
            let (cells, _) = TreemapLayout.compute(files: files, rect: plate)
            for (file, r) in cells {
                offs[file.path] = SIMD2<Float>(r.centerX, r.centerZ) - (global[file.path] ?? .zero)
            }
        }
        return offs
    }

    /// File-path → XZ offset that relocates each file from its global treemap spot into its **base's
    /// island** — the same nested-treemap "spatial separation, not one plate but many" as
    /// `plateFileOffsets`, but grouped by the clustering's **bases** (`baseByFile`) instead of by top-level
    /// directory. So a repo whose whole tree is one top-level module (e.g. `src/`) still splits into many
    /// isolated octagon islands. Files without a base entry fall back to their top-level module (matching
    /// `BoardScene`'s `plateKeyOf` fallback so the slab and the offsets agree). Deterministic (bases sorted);
    /// wider inter-island gap than plates so the islands read as genuinely separated. nil if ≤1 base.
    /// O(islands)-memory island centers for aggregated District Overview: computes the exact same treemap-spaced
    /// auto-base centers as `baseFileOffsets` without allocating a 500k-file `GlobalTreemap`, `discPack`, or
    /// `[String: SIMD2<Float>]` per-file offset table.
    nonisolated static func baseIslandCenters(repo: RepoModel?, baseByFile: [String: String]) -> [String: SIMD2<Float>] {
        guard let repo, repo.files.count > 1 else { return [:] }
        var totalLoc = 0
        for f in repo.files { totalLoc += f.loc }
        let unit = BoardScene.unitArea(totalLoc: totalLoc)
        var areaByKey: [String: Float] = [:]
        var maxSideByKey: [String: Float] = [:]
        var countByKey: [String: Int] = [:]
        for f in repo.files {
            let key = baseByFile[f.path] ?? ParadigmClassifier.module(of: f.path)
            let s = BoardScene.locSide(loc: f.loc, unitArea: unit)
            areaByKey[key, default: 0] += s * s
            maxSideByKey[key] = max(maxSideByKey[key] ?? 0, s)
            countByKey[key, default: 0] += 1
        }
        let autoKeys = countByKey.keys.sorted()
        guard autoKeys.count > 1 else { return [:] }
        var plateR: [String: Float] = [:]
        plateR.reserveCapacity(autoKeys.count)
        var totalPlateArea: Float = 0
        for key in autoKeys {
            let r = BoardScene.discPlateRadius(area: areaByKey[key] ?? 0, maxSide: maxSideByKey[key] ?? 0, count: countByKey[key] ?? 0)
            plateR[key] = r
            totalPlateArea += .pi * r * r
        }
        let b = max(Glossary.boardSize, 2.1 * sqrt(totalPlateArea))
        let basePseudo = autoKeys.map { key in
            FileEntry(path: key, loc: max(1, Int((plateR[key] ?? 1) * (plateR[key] ?? 1) * 100)), bytes: 0)
        }
        let (baseCells, _) = TreemapLayout.compute(files: basePseudo, rect: Rect(x: -b / 2, z: -b / 2, w: b, d: b))
        var centers: [String: SIMD2<Float>] = [:]
        centers.reserveCapacity(baseCells.count)
        for (pseudo, rect) in baseCells { centers[pseudo.path] = SIMD2<Float>(rect.centerX, rect.centerZ) }
        return centers
    }

    nonisolated static func baseFileOffsets(repo: RepoModel?, baseByFile: [String: String],
                                            slabZones: [String: SlabZone] = [:],
                                            centers: [String: SIMD2<Float>]? = nil) -> [String: SIMD2<Float>]? {
        guard let repo, repo.files.count > 1 else { return nil }
        var byBase: [String: [FileEntry]] = [:]
        for f in repo.files {
            let key = baseByFile[f.path] ?? ParadigmClassifier.module(of: f.path)
            byBase[key, default: []].append(f)
        }
        guard byBase.count > 1 || !slabZones.isEmpty else { return nil }   // one base, no slabs → nothing to separate

        let global = centers ?? Self.treemapCenters(repo: repo)   // the cached `GlobalTreemap` when the caller has one
        var offs: [String: SIMD2<Float>] = [:]

        // Slab keys with an explicit free-zone: their files pack into a DISC at the zone centre — the
        // user's radius as a MINIMUM (content can grow the island; it never scales to fill the zone) —
        // independent of content/folder, so the slab sits exactly where the user placed it (RTS-style).
        // Radius + sizes MUST match BoardScene.computeLayout's slab pass (same unitArea/contentRadius),
        // or the offsets and the rendered discRects would disagree.
        let unit = BoardScene.unitArea(totalLoc: repo.files.reduce(0) { $0 + $1.loc })
        for (key, zone) in slabZones {
            guard let files = byBase[key] else { continue }
            let fl = files.map { ($0.path, $0.loc) }
            for (path, r) in BoardScene.discPack(fl, center: zone.center,
                                                 radius: BoardScene.slabPackRadius(fl, zone: zone.radius, unitArea: unit),
                                                 unitArea: unit) {
                offs[path] = SIMD2<Float>(r.centerX, r.centerZ) - (global[path] ?? .zero)
            }
        }

        // Auto-base keys (everything NOT a placed slab): the treemap-island layout.
        let autoKeys = byBase.keys.filter { slabZones[$0] == nil }.sorted()
        guard autoKeys.count > 1 else { return offs.isEmpty ? nil : offs }   // ≤1 auto-base → leave them at their global spot
        // Island spread derived from the islands' RENDERED plate radii (BoardScene.discPlateRadius — the
        // same SSOT the scene sizes the slabs with): the treemap square holds ~4.4× the summed plate area,
        // and each cell's weight is its island's plate area, so cells always fit their islands with clear
        // water between them — the archipelago compacts or grows with the repo instead of scattering small
        // islands across a fixed sea.
        let plateR: [String: Float] = Dictionary(uniqueKeysWithValues: autoKeys.map { key in
            (key, BoardScene.discPlateRadius(byBase[key]!.map { ($0.path, $0.loc) }, unitArea: unit))
        })
        // Summed in SORTED key order, not `plateR.values` order: a Dictionary's iteration order is per-instance,
        // so the float sum — and with it the board size and every island's position — could differ in the last
        // bits between two computations of the same layout (caught comparing a seeded model with a computed one).
        let totalPlateArea = autoKeys.reduce(Float(0)) { acc, key in let r = plateR[key] ?? 0; return acc + .pi * r * r }
        let b = max(Glossary.boardSize, 2.1 * sqrt(totalPlateArea))
        // 1) lay out the BASES as weighted pseudo-cells (area ∝ each island's PLATE area — the exact
        //    non-overlap metric), sorted for determinism.
        let basePseudo = autoKeys.map { key in
            FileEntry(path: key, loc: max(1, Int((plateR[key] ?? 1) * (plateR[key] ?? 1) * 100)), bytes: 0)
        }
        let (baseCells, _) = TreemapLayout.compute(files: basePseudo,
                                                   rect: Rect(x: -b / 2, z: -b / 2, w: b, d: b))
        // 2) Make room for the slabs (QA-03): an island whose cell lands on a slab moves to the nearest clear spot;
        //    the rest keep the treemap's arrangement. Slab discs are measured as rendered (IslandSeparation).
        let cells = baseCells.sorted { $0.0.path < $1.0.path }
        var cellCenter: [String: SIMD2<Float>] = [:]
        if slabZones.isEmpty {
            for (pseudo, rect) in cells { cellCenter[pseudo.path] = SIMD2<Float>(rect.centerX, rect.centerZ) }
        } else {
            let fixed = slabZones.keys.sorted().map { key in
                IslandSeparation.slabDisc(slabZones[key]!, files: (byBase[key] ?? []).map { ($0.path, $0.loc) }, unitArea: unit)
            }
            let movable = cells.map { pseudo, rect in
                IslandSeparation.Disc(center: SIMD2<Float>(rect.centerX, rect.centerZ),
                                      radius: (plateR[pseudo.path] ?? 1) + BoardScene.platePad)
            }
            for ((pseudo, _), c) in zip(cells, IslandSeparation.avoid(movable, fixed: fixed)) { cellCenter[pseudo.path] = c }
        }
        for (pseudo, _) in cells {
            guard let files = byBase[pseudo.path], let center = cellCenter[pseudo.path] else { continue }
            // 3) Pack the island's files as a CONTENT-SIZED disc at the cell centre, at the same repo-global
            //    density every island uses (see BoardScene.unitArea) — so the plate hugs its city instead of
            //    circumscribing a sparse spread, and a file is the same size on every island. Cell area ∝ LOC
            //    and the content disc's area ∝ LOC too, so discs stay inside their cells (the slack between
            //    cell and disc IS the water gap between islands).
            let fl = files.map { ($0.path, $0.loc) }
            for (path, r) in BoardScene.discPack(fl, center: center,
                                                 radius: BoardScene.discContentRadius(fl, unitArea: unit),
                                                 unitArea: unit) {
                offs[path] = SIMD2<Float>(r.centerX, r.centerZ) - (global[path] ?? .zero)
            }
        }
        return offs
    }

    /// Per-module 3D placement for the Volatility Galaxy: ONE smooth spiral. Modules are sorted by a
    /// continuous volatility score (pure/stable → I/O-heavy) and laid on a golden-angle spiral whose radius
    /// and elevation both rise smoothly with rank — no discrete bands. The single source of truth for both
    /// the XZ offsets and the Y lift, so they stay coherent. Returns center XZ + footprint side + Y per module.
    nonisolated static func galaxyPlacement(repo: RepoModel, functionsByFile: [String: [FunctionSymbol]],
                                            externalRefs: [ExternalRef]) -> [String: (center: SIMD2<Float>, side: Float, elevation: Float)] {
        var byModule: [String: [FileEntry]] = [:]
        for f in repo.files {
            let top = f.path.contains("/") ? String(f.path.prefix(while: { $0 != "/" })) : "·root"
            byModule[top, default: []].append(f)
        }
        let ioFns = Set(externalRefs.filter { $0.channel != .console }.map { $0.functionID })
        // Continuous volatility = fraction of a module's functions that do I/O (0 = pure/stable core).
        func score(_ files: [FileEntry]) -> Double {
            var total = 0, io = 0
            for f in files { for fn in functionsByFile[f.path] ?? [] { total += 1; if ioFns.contains(fn.id) { io += 1 } } }
            return total > 0 ? Double(io) / Double(total) : 0.35
        }
        let modules = byModule.keys.sorted { a, b in
            let sa = score(byModule[a]!), sb = score(byModule[b]!)
            return sa != sb ? sa < sb : a < b   // core (low I/O) first; deterministic tie-break by name
        }
        let n = modules.count
        let b = Glossary.boardSize, golden = Float(2.39996323)
        var out: [String: (center: SIMD2<Float>, side: Float, elevation: Float)] = [:]
        for (i, mod) in modules.enumerated() {
            let rank = n > 1 ? Float(i) / Float(n - 1) : 0          // 0 (core) … 1 (edge) — smooth
            let radius = b * (0.35 + 1.75 * sqrt(rank))             // continuous; small base so the core doesn't pile up
            let angle = Float(i) * golden
            let center = SIMD2<Float>(cos(angle) * radius, sin(angle) * radius)
            let elevation = 16 * rank                               // smooth rise: core grounded → edge high
            let modLoc = byModule[mod]!.reduce(0) { $0 + $1.loc }
            let side = min(b, max(6, Float(modLoc).squareRoot() * 1.6))
            out[mod] = (center, side, elevation)
        }
        return out
    }

    /// Volatility-Galaxy XZ offsets (§6 / "Volatility Galaxy") from the shared smooth spiral placement.
    /// Reuses the offsets seam (deterministic; nil for ≤1 module).
    nonisolated static func galaxyFileOffsets(repo: RepoModel?, functionsByFile: [String: [FunctionSymbol]],
                                              externalRefs: [ExternalRef],
                                              centers: [String: SIMD2<Float>]? = nil) -> [String: SIMD2<Float>]? {
        guard let repo, repo.files.count > 1 else { return nil }
        let placement = Self.galaxyPlacement(repo: repo, functionsByFile: functionsByFile, externalRefs: externalRefs)
        guard placement.count > 1 else { return nil }
        let global = centers ?? Self.treemapCenters(repo: repo)   // the cached `GlobalTreemap` when the caller has one
        var byModule: [String: [FileEntry]] = [:]
        for f in repo.files {
            let top = f.path.contains("/") ? String(f.path.prefix(while: { $0 != "/" })) : "·root"
            byModule[top, default: []].append(f)
        }
        var offs: [String: SIMD2<Float>] = [:]
        for (mod, p) in placement {
            guard let files = byModule[mod] else { continue }
            let rect = Rect(x: p.center.x - p.side / 2, z: p.center.y - p.side / 2, w: p.side, d: p.side)
            let (cells, _) = TreemapLayout.compute(files: files, rect: rect)
            for (file, r) in cells {
                offs[file.path] = SIMD2<Float>(r.centerX, r.centerZ) - (global[file.path] ?? .zero)
            }
        }
        return offs
    }

    nonisolated static func fileOfNode(_ id: String) -> String? { NodeID.fileOf(id) }   // one decode impl — see NodeID

    /// "#RRGGBB" → sRGB triple, or nil when malformed — the strict half of `groupColor`, for callers
    /// that must REJECT bad input (MCP mark_files) instead of falling back to a hashed colour.
    nonisolated static func parseHexColor(_ hex: String) -> SIMD3<Float>? {
        var s = hex.trimmingCharacters(in: .whitespaces); if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return SIMD3(Float((v >> 16) & 0xFF) / 255, Float((v >> 8) & 0xFF) / 255, Float(v & 0xFF) / 255)
    }

    nonisolated static func groupColor(_ hex: String?, _ id: String) -> SIMD3<Float> {
        if let hex, let c = parseHexColor(hex) { return c }
        let h = id.utf8.reduce(5381) { ($0 &* 33 &+ Int($1)) & 0x7fffffff }   // stable (no per-process hash seed)
        return sprayRGBclamped(h % sprayRGB.count)
    }
}
