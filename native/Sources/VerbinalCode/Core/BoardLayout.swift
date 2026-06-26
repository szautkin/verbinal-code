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
        let b = Glossary.boardSize
        let (cells, _) = TreemapLayout.compute(files: repo.files, rect: Rect(x: -b / 2, z: -b / 2, w: b, d: b))
        var out: [String: SIMD2<Float>] = [:]
        for (file, r) in cells { out[file.path] = SIMD2<Float>(r.centerX, r.centerZ) }
        return out
    }

    /// File-path → XZ offset that relocates each file from its global treemap spot into its MODULE's plate.
    /// A nested squarified layout: the top-level directories are laid out as weighted plates (area ∝ total
    /// LOC) over a larger board, each inset by a gap; a file is then treemapped WITHIN its plate. The result
    /// is "spatial separation, not one plate but many" carried entirely by the offsets seam — so the
    /// renderer, picks, highlights and walkers all follow with no scene/renderer change. Deterministic
    /// (modules sorted). Returns nil when there's nothing to separate (≤1 module).
    nonisolated static func plateFileOffsets(repo: RepoModel?) -> [String: SIMD2<Float>]? {
        guard let repo, repo.files.count > 1 else { return nil }
        var byModule: [String: [FileEntry]] = [:]
        for f in repo.files {
            let top = f.path.contains("/") ? String(f.path.prefix(while: { $0 != "/" })) : "·root"
            byModule[top, default: []].append(f)
        }
        guard byModule.count > 1 else { return nil }   // one module → no separation to do

        let global = Self.treemapCenters(repo: repo)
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
    nonisolated static func baseFileOffsets(repo: RepoModel?, baseByFile: [String: String],
                                            slabZones: [String: SlabZone] = [:]) -> [String: SIMD2<Float>]? {
        guard let repo, repo.files.count > 1 else { return nil }
        var byBase: [String: [FileEntry]] = [:]
        for f in repo.files {
            let key = baseByFile[f.path] ?? ParadigmClassifier.module(of: f.path)
            byBase[key, default: []].append(f)
        }
        guard byBase.count > 1 || !slabZones.isEmpty else { return nil }   // one base, no slabs → nothing to separate

        let global = Self.treemapCenters(repo: repo)
        var offs: [String: SIMD2<Float>] = [:]

        // Slab keys with an explicit free-zone: their files pack into a DISC at the zone centre/radius —
        // independent of content/folder, so the slab sits exactly where the user placed it (RTS-style).
        for (key, zone) in slabZones {
            guard let files = byBase[key] else { continue }
            for (path, r) in BoardScene.discPack(files.map { ($0.path, $0.loc) }, center: zone.center, radius: zone.radius) {
                offs[path] = SIMD2<Float>(r.centerX, r.centerZ) - (global[path] ?? .zero)
            }
        }

        // Auto-base keys (everything NOT a placed slab): the treemap-island layout as before.
        let autoKeys = byBase.keys.filter { slabZones[$0] == nil }.sorted()
        guard autoKeys.count > 1 else { return offs.isEmpty ? nil : offs }   // ≤1 auto-base → leave them at their global spot
        let b = Glossary.boardSize * 1.9   // islands want more total room than module plates (1.6) for clear gaps
        // 1) lay out the BASES as weighted pseudo-cells (area ∝ total LOC), sorted for determinism.
        let basePseudo = autoKeys.map { key in
            FileEntry(path: key, loc: max(1, byBase[key]!.reduce(0) { $0 + $1.loc }), bytes: 0)
        }
        let (baseCells, _) = TreemapLayout.compute(files: basePseudo,
                                                   rect: Rect(x: -b / 2, z: -b / 2, w: b, d: b))
        for (pseudo, rect) in baseCells {
            guard let files = byBase[pseudo.path] else { continue }
            // 2) Center a SQUARE island in the cell, shrunk to 0.7 of its narrow axis. Octagon/round plates
            //    re-pack their files into an area-preserving DISC (~1.26× the file-region side, BoardScene
            //    `computePlateDatum`), which would overflow an elongated treemap cell and collide with the
            //    neighbour; a 0.7-square keeps that disc inside the cell's narrow axis, so islands never
            //    overlap (and the empty long-axis slack reads as the gap between islands).
            let side = max(min(rect.w, rect.d) * 0.7, 0.5)
            let island = Rect(x: rect.centerX - side / 2, z: rect.centerZ - side / 2, w: side, d: side)
            let (cells, _) = TreemapLayout.compute(files: files, rect: island)
            for (file, r) in cells {
                offs[file.path] = SIMD2<Float>(r.centerX, r.centerZ) - (global[file.path] ?? .zero)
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
                                              externalRefs: [ExternalRef]) -> [String: SIMD2<Float>]? {
        guard let repo, repo.files.count > 1 else { return nil }
        let placement = Self.galaxyPlacement(repo: repo, functionsByFile: functionsByFile, externalRefs: externalRefs)
        guard placement.count > 1 else { return nil }
        let global = Self.treemapCenters(repo: repo)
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

    nonisolated static func fileOfNode(_ id: String) -> String? {
        if id.hasPrefix("file:") { return String(id.dropFirst(5)) }
        if id.hasPrefix("fn:") {
            let body = id.dropFirst(3)
            if let hash = body.firstIndex(of: "#") { return String(body[..<hash]) }
        }
        return nil
    }

    nonisolated static func groupColor(_ hex: String?, _ id: String) -> SIMD3<Float> {
        if let hex {
            var s = hex.trimmingCharacters(in: .whitespaces); if s.hasPrefix("#") { s.removeFirst() }
            if s.count == 6, let v = UInt32(s, radix: 16) {
                return SIMD3(Float((v >> 16) & 0xFF) / 255, Float((v >> 8) & 0xFF) / 255, Float(v & 0xFF) / 255)
            }
        }
        let h = id.utf8.reduce(5381) { ($0 &* 33 &+ Int($1)) & 0x7fffffff }   // stable (no per-process hash seed)
        return sprayRGBclamped(h % sprayRGB.count)
    }
}
