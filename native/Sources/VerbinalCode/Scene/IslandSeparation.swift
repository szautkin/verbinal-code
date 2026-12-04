// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import simd

/// Islands never overlap (QA-03: seven slabs made in a row intersected each other and the automatic islands).
/// Pure and deterministic — same discs in, same centres out — so the layout and the model agree on every build.
///
/// The rules, in the order the layout applies them:
/// 1. **Slabs keep where the person put them** — settled in creation order: each keeps its centre unless it overlaps
///    one settled before it, then it moves to the nearest clear spot. (A slab placed while it was small and grown
///    since by the files it claims is the usual case.)
/// 2. **Automatic islands make room** — each keeps its place unless it lands on a slab; then it moves to the nearest
///    clear spot. Islands that were already clear never move, so the archipelago keeps its shape.
///
/// Discs are measured as RENDERED: plate radius + pad, and a square plate by its corner (√2).
enum IslandSeparation {
    static let gap: Float = 1.5   // clear water between two islands

    struct Disc: Equatable {
        var center: SIMD2<Float>
        var radius: Float
    }

    static func overlaps(_ a: Disc, _ b: Disc, gap: Float = gap) -> Bool {
        simd_distance(a.center, b.center) < a.radius + b.radius + gap
    }

    /// `start` if a disc of `radius` there is clear of every one in `occupied`; else the nearest clear spot outward on
    /// a golden-angle spiral (the RTS "can't place here" nudge).
    static func clearCenter(start: SIMD2<Float>, radius: Float, occupied: [Disc], gap: Float = gap) -> SIMD2<Float> {
        func clear(_ c: SIMD2<Float>) -> Bool { !occupied.contains { overlaps($0, Disc(center: c, radius: radius), gap: gap) } }
        if clear(start) { return start }
        let step = max(radius + gap, 0.5) * 0.5
        for k in 1..<4_000 {
            let ang = Float(k) * 2.399963267
            let c = start + SIMD2<Float>(cos(ang), sin(ang)) * (step * Float(k).squareRoot())
            if clear(c) { return c }
        }
        return start
    }

    /// Rule 1: discs in creation order; each moves only off the ones settled before it.
    static func settle(_ discs: [Disc]) -> [SIMD2<Float>] {
        var placed: [Disc] = []
        for d in discs {
            placed.append(Disc(center: clearCenter(start: d.center, radius: d.radius, occupied: placed), radius: d.radius))
        }
        return placed.map(\.center)
    }

    /// Rule 2: `movable` (in a fixed order) around `fixed` — clear ones stay; the rest move, in order, to the nearest
    /// spot clear of the fixed discs, the islands that stayed, and those already moved.
    static func avoid(_ movable: [Disc], fixed: [Disc]) -> [SIMD2<Float>] {
        let stays = movable.map { m in !fixed.contains { overlaps($0, m) } }
        var occupied = fixed + zip(movable, stays).filter(\.1).map(\.0)
        return zip(movable, stays).map { m, stay in
            if stay { return m.center }
            let c = clearCenter(start: m.center, radius: m.radius, occupied: occupied)
            occupied.append(Disc(center: c, radius: m.radius))
            return c
        }
    }

    /// A slab's rendered disc: its plate radius (the zone is a minimum; content can grow it) plus the plate's pad, by
    /// its corner when the plate is square.
    static func slabDisc(_ zone: SlabZone, files: [(path: String, loc: Int)], unitArea: Float) -> Disc {
        let r = BoardScene.slabPlateRadius(files, zone: zone.radius, unitArea: unitArea) + BoardScene.platePad
        return Disc(center: zone.center, radius: zone.square ? r * Float(2).squareRoot() : r)
    }

    /// Rule 1 over a model's slab zones: `order` is creation order, `filesOf` each slab's files (for its rendered
    /// size). The person's centres are inputs, never rewritten here — only the drawn centre of a slab that overlaps
    /// an earlier one moves.
    static func settleSlabs(_ zones: [String: SlabZone], order: [String], filesOf: [String: [(path: String, loc: Int)]],
                            unitArea: Float, placed: Set<String> = [], heights: [String: Float] = [:]) -> [String: SlabZone] {
        let ids = order.filter { zones[$0] != nil } + zones.keys.filter { !order.contains($0) }.sorted()
        let discs = ids.map { slabDisc(zones[$0]!, files: filesOf[$0] ?? [], unitArea: unitArea) }
        var out = zones
        let centers = settle3D(discs, heights: ids.map { heights[$0] ?? 0 }, fixed: ids.map { placed.contains($0) })
        for (id, c) in zip(ids, centers) { out[id]?.center = c }
        return out
    }

    /// Two islands this far apart in height don't collide: one floor above another is allowed (C2).
    static let stackGap: Float = 4

    /// Rule 1 in 3-D, with PLACED islands (C2): a placed island never moves — it is where the person or an assistant
    /// put it. The others, in order, move only off what they share a height with: the placed ones, and those before
    /// them. Two placed islands may collide; that is shown, never silently fixed (`collisions`).
    static func settle3D(_ discs: [Disc], heights: [Float], fixed: [Bool]) -> [SIMD2<Float>] {
        var occupied: [(Disc, Float)] = discs.indices.filter { fixed[$0] }.map { (discs[$0], heights[$0]) }
        return discs.indices.map { i in
            if fixed[i] { return discs[i].center }
            let near = occupied.filter { abs($0.1 - heights[i]) < stackGap }.map(\.0)
            let c = clearCenter(start: discs[i].center, radius: discs[i].radius, occupied: near)
            occupied.append((Disc(center: c, radius: discs[i].radius), heights[i]))
            return c
        }
    }

    /// Placed islands that collide — discs overlapping at a similar height — with how deep (C2: allowed, but said).
    static func collisions(_ islands: [(id: String, disc: Disc, y: Float)]) -> [(a: String, b: String, depth: Float)] {
        var out: [(String, String, Float)] = []
        for i in islands.indices { for j in islands.indices where j > i {
            let a = islands[i], b = islands[j]
            guard abs(a.y - b.y) < stackGap else { continue }
            let depth = a.disc.radius + b.disc.radius - simd_distance(a.disc.center, b.disc.center)
            if depth > 0.05 { out.append((a.id, b.id, depth)) }
        } }
        return out
    }
}
