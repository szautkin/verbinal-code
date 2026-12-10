// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

/// Compact permanent metadata for one island in the repository's macro World Atlas (~64 bytes/island).
/// Always kept in memory for all islands so the Minimap, Search, Focus, and spatial streaming know the entire
/// archipelago without building GPU geometry for distant districts.
struct WorldAtlasEntry: Equatable, Sendable {
    let id: String
    let center: SIMD2<Float>
    let radius: Float
    let fileCount: Int
    let loc: Int

    var rect: Rect {
        Rect(x: center.x - radius, z: center.y - radius, w: 2 * radius, d: 2 * radius)
    }
}

/// O(islands) macro spatial index of the entire archipelago.
struct WorldAtlas: Equatable, Sendable {
    let entries: [WorldAtlasEntry]
    let byID: [String: WorldAtlasEntry]
    let worldRadius: Float
    let totalLOC: Int

    static let empty = WorldAtlas(entries: [])

    init(entries: [WorldAtlasEntry]) {
        self.entries = entries.sorted { $0.id < $1.id }
        var map: [String: WorldAtlasEntry] = [:]
        map.reserveCapacity(entries.count)
        var maxR: Float = 20
        var sumLOC = 0
        for e in self.entries {
            map[e.id] = e
            maxR = max(maxR, simd_length(e.center) + e.radius)
            sumLOC += e.loc
        }
        self.byID = map
        self.worldRadius = maxR
        self.totalLOC = sumLOC
    }

    var totalIslands: Int { entries.count }

    /// Builds a lightweight `WorldAtlas` directly from `RepoModel` + `baseByFile` + precomputed island centers
    /// in a single linear scan (zero 500k treemap or per-file offset dictionaries).
    static func build(repo: RepoModel, baseByFile: [String: String],
                      centers: [String: SIMD2<Float>], hiddenIslands: Set<String> = []) -> WorldAtlas {
        guard !repo.files.isEmpty else { return .empty }
        let unit = BoardScene.unitArea(totalLoc: repo.files.reduce(0) { $0 + $1.loc })
        var areaByMod: [String: Float] = [:]
        var maxSideByMod: [String: Float] = [:]
        var countByMod: [String: Int] = [:]
        var locByMod: [String: Int] = [:]
        for f in repo.files {
            let mod = baseByFile[f.path] ?? ParadigmClassifier.module(of: f.path)
            if hiddenIslands.contains(mod) { continue }
            let s = BoardScene.locSide(loc: f.loc, unitArea: unit)
            areaByMod[mod, default: 0] += s * s
            maxSideByMod[mod] = max(maxSideByMod[mod] ?? 0, s)
            countByMod[mod, default: 0] += 1
            locByMod[mod, default: 0] += f.loc
        }
        var out: [WorldAtlasEntry] = []
        out.reserveCapacity(countByMod.count)
        for (mod, count) in countByMod {
            let c = centers[mod] ?? .zero
            let r = BoardScene.discPlateRadius(area: areaByMod[mod] ?? 0,
                                               maxSide: maxSideByMod[mod] ?? 0,
                                               count: count)
            out.append(WorldAtlasEntry(id: mod, center: c, radius: r,
                                       fileCount: count, loc: locByMod[mod] ?? 0))
        }
        return WorldAtlas(entries: out)
    }
}

/// Configuration for open-world 3-ring slab streaming around the camera focus (`camera.target`).
struct StreamingConfig: Equatable, Sendable {
    var enabled: Bool = true
    /// Streaming activates automatically only when an archipelago exceeds this many islands (small repos render all).
    var activateAboveIslands: Int = 16
    /// Zone 0: the islands rendered at full detail (slab + Semantic Super-Shapes + local ribbons + labels) — the nearest
    /// on screen. 28, measured on all of Chromium (Optimized, a low camera orbiting the world in 20° steps): no main-thread
    /// stall at either 14 or 28 (every step at the ping floor), drawn 123 → 229 instances, GPU 2.3 → 3.3 ms a frame —
    /// and the far row of the view is no longer a line of bare discs (the user, 2026-12-09).
    var maxActiveSlabs: Int = 28
    /// Zone 1: next nearest islands rendered as 1 bare atmospheric silhouette disc each (0 Super-Shapes, 0 ribbons).
    var maxHorizonSlabs: Int = 20
    /// Sticky bonus for islands already in Zone 0 to prevent border flicker when orbiting near a ring boundary.
    var hysteresisFactor: Float = 1.15
    /// Fraction of `activeRadius` the camera focus must travel from the last anchor before triggering a restream.
    var panRestreamFraction: Float = 0.25
    /// When `camera.distance` exceeds `max(320, activeRadius * macroZoomMultiplier)`, drop Super-Shapes into a
    /// lightweight macro silhouette overview (1 bare disc per slab) so zoomed-out navigation stays 60–120 FPS.
    var macroZoomMultiplier: Float = 3.8

    static let `default` = StreamingConfig()
}

/// Output of `WorldStreaming.select`: partitions the archipelago into Zone 0 (Active), Zone 1 (Horizon), and Zone 2 (Culled).
struct StreamingSelection: Equatable, Sendable {
    let activeIslands: Set<String>
    let horizonIslands: Set<String>
    let totalIslands: Int
    let anchor: SIMD2<Float>
    let activeRadius: Float
    let macroOverviewOnly: Bool
    /// Where the eye was and which way it looked when this was chosen (nil: chosen around `anchor` alone).
    var eye: SIMD3<Float>? = nil
    var forward: SIMD3<Float>? = nil

    var visibleIslands: Set<String> { activeIslands.union(horizonIslands) }
    var culledCount: Int { max(0, totalIslands - activeIslands.count - horizonIslands.count) }
    func containsVisible(_ id: String) -> Bool { activeIslands.contains(id) || horizonIslands.contains(id) }
}

/// Pure, deterministic game-world spatial streaming selector.
enum WorldStreaming {

    /// Selects the 3-ring streaming window around `focusXZ` (camera target on the XZ plane).
    /// Returns `nil` when streaming is disabled or the world is small enough to render completely.
    ///
    /// With the camera's `viewProjection`, Zone 0 is what the person SEES: the islands on screen, nearest in depth
    /// first (the centre of the screen breaks ties — all of them, in an orthographic view) — not the ones nearest the
    /// orbit point: looking out across the map, the islands right in front of the camera came out as bare discs while
    /// far ones had detail (the user, 2026-12-09). Islands off screen keep the orbit-point order behind them (ready
    /// for a pan). `eye` and `forward` are kept so a turn or a move of the eye re-chooses (`shouldRestream`).
    static func select(atlas: WorldAtlas,
                       focusXZ: SIMD2<Float>,
                       cameraDistance: Float,
                       eye: SIMD3<Float>? = nil,
                       forward: SIMD3<Float>? = nil,
                       viewProjection: simd_float4x4? = nil,
                       previous: StreamingSelection? = nil,
                       pinned: Set<String> = [],
                       config: StreamingConfig = .default) -> StreamingSelection? {
        guard config.enabled, atlas.entries.count > config.activateAboveIslands else { return nil }

        let prevActive = previous?.activeIslands ?? []
        let hyst = max(1.0, config.hysteresisFactor)

        // Always keep pinned / selected / ungrouped / expanded islands in Zone 0 (never evict active work).
        var active = Set<String>()
        var unpinned: [(entry: WorldAtlasEntry, score: Float, rawDist: Float)] = []
        unpinned.reserveCapacity(atlas.entries.count)

        for e in atlas.entries {
            let centerDist = simd_length(e.center - focusXZ)
            var edgeDist = max(0, centerDist - e.radius)
            if let vp = viewProjection {
                edgeDist = screenRank(vp, center: e.center, radius: e.radius, orbitDistance: edgeDist)
            }
            if pinned.contains(e.id) {
                active.insert(e.id)
            } else {
                let score = prevActive.contains(e.id) ? (edgeDist / hyst) : edgeDist
                unpinned.append((e, score, centerDist))
            }
        }

        unpinned.sort {
            if $0.score != $1.score { return $0.score < $1.score }
            if $0.rawDist != $1.rawDist { return $0.rawDist < $1.rawDist }
            return $0.entry.id < $1.entry.id
        }

        let activeRemaining = max(0, config.maxActiveSlabs - active.count)
        let activeSlice = unpinned.prefix(activeRemaining)
        for item in activeSlice { active.insert(item.entry.id) }

        // Compute the active neighborhood radius (for hysteresis step & minimap ring).
        var activeR: Float = 24
        for id in active {
            if let e = atlas.byID[id] {
                activeR = max(activeR, simd_length(e.center - focusXZ) + e.radius)
            }
        }

        let macroOnly = cameraDistance > max(320, activeR * config.macroZoomMultiplier)
        let horizonBudget = macroOnly
            ? max(config.maxHorizonSlabs, 48)
            : config.maxHorizonSlabs

        var horizon = Set<String>()
        if macroOnly {
            // Zoomed way out: keep pinned islands active, render up to `horizonBudget` nearest slabs as crisp bare discs.
            let pinnedInAtlas = active.intersection(pinned)
            active = pinnedInAtlas
            for item in unpinned.prefix(horizonBudget) {
                horizon.insert(item.entry.id)
            }
        } else {
            let afterActive = unpinned.dropFirst(activeRemaining)
            for item in afterActive.prefix(horizonBudget) {
                horizon.insert(item.entry.id)
            }
        }

        return StreamingSelection(activeIslands: active,
                                  horizonIslands: horizon,
                                  totalIslands: atlas.totalIslands,
                                  anchor: focusXZ,
                                  activeRadius: activeR,
                                  macroOverviewOnly: macroOnly,
                                  eye: eye, forward: forward)
    }

    /// An island's place in what the person sees (smaller first). On screen: how big it looks — its depth over its
    /// radius (the streamed world draws each slab at its atlas radius, BoardScene's `e.radius`), a little less toward
    /// the edges; in an orthographic view, its size alone. Off screen, or behind the eye: after everything on screen, in
    /// orbit-point order — ranking by size or depth WITHOUT this test handed the detail to islands just below the
    /// screen's bottom edge.
    static func screenRank(_ vp: simd_float4x4, center: SIMD2<Float>, radius: Float, orbitDistance: Float) -> Float {
        let clip = vp * SIMD4<Float>(center.x, 0, center.y, 1)
        guard clip.w > 1e-4 else { return 1_000_000 + orbitDistance }                    // behind the eye
        let ndc = SIMD2<Float>(clip.x, clip.y) / clip.w
        let reach = vp * SIMD4<Float>(center.x + radius, 0, center.y, 1)
        let margin = reach.w > 1e-4 ? simd_length(SIMD2(reach.x, reach.y) / reach.w - ndc) : 0
        let limit = 1.05 + min(margin, 1)
        guard abs(ndc.x) <= limit, abs(ndc.y) <= limit else { return 1_000_000 + orbitDistance }   // off screen
        return clip.w / max(radius, 1) * (1 + 0.35 * simd_length(ndc))
    }

    /// Cheap O(1) gate deciding whether camera movement warrants re-running `select(...)`.
    static func shouldRestream(focusXZ: SIMD2<Float>,
                               cameraDistance: Float,
                               eye: SIMD3<Float>? = nil,
                               forward: SIMD3<Float>? = nil,
                               previous: StreamingSelection?,
                               config: StreamingConfig = .default) -> Bool {
        guard let prev = previous else { return true }
        let nowMacro = cameraDistance > max(320, prev.activeRadius * config.macroZoomMultiplier)
        if nowMacro != prev.macroOverviewOnly { return true }
        let step = max(8.0, prev.activeRadius * config.panRestreamFraction)
        if simd_length(focusXZ - prev.anchor) > step { return true }
        // What looks biggest changes as the eye moves or turns too — an orbit, a zoom — not only as the target pans.
        if let eye, let was = prev.eye, simd_length(eye - was) > max(8, cameraDistance * 0.25) { return true }
        if let f = forward, let was = prev.forward, simd_dot(simd_normalize(f), simd_normalize(was)) < 0.966 { return true }   // > 15°
        if (eye == nil) != (prev.eye == nil) { return true }
        return false
    }
}
