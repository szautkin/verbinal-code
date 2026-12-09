// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import simd

/// Ambient links share a light budget instead of adding up. They blend ADDITIVELY (energy beams), so a hundred beams
/// converging on one sky channel, or twenty thousand call arcs over an archipelago, summed to a white fog that hid
/// every glyph, colour and selection rim (QA-01). Two rules, both pure:
///
/// - **Fan:** a beam that shares an end with `n` others is dimmed by 1/√n — a converging fan stays a fan. A polyline
///   arc's own joints (two pieces meeting) don't count.
/// - **Budget:** the whole set is dimmed by √(budget / count) once it is larger than `budget` pieces, so the board's
///   total link light grows like √count, not count.
///
/// Both have a floor, so a link that is shown can still be seen. A selected element's own links are drawn by the focus
/// pass at full strength — this only quiets the ambient wiring.
enum LinkDensity {
    static let budget = 2_000          // segments drawn at full strength before the budget starts to dim
    static let floor: Float = 0.12     // never dimmer than this, per rule

    static func attenuate(_ segs: [LineSeg]) -> [LineSeg] {
        guard segs.count > 1 else { return segs }
        var ends: [SIMD3<Int32>: Int] = [:]
        ends.reserveCapacity(segs.count * 2)
        for s in segs { ends[key(s.a), default: 0] += 1; ends[key(s.b), default: 0] += 1 }
        let global = segs.count > budget ? max(floor, (Float(budget) / Float(segs.count)).squareRoot()) : 1
        return segs.map { s in
            let shared = max(ends[key(s.a)] ?? 1, ends[key(s.b)] ?? 1) - 1   // a joint of one arc (2) counts as 1
            let fan = shared > 1 ? max(floor, 1 / Float(shared).squareRoot()) : 1
            let k = fan * global
            return k == 1 ? s : LineSeg(a: s.a, b: s.b, color: s.color * k, joinsNext: s.joinsNext)
        }
    }

    /// Ends closer than ~2 cm are the same anchor.
    private static func key(_ p: SIMD3<Float>) -> SIMD3<Int32> {
        SIMD3<Int32>(Int32((p.x * 50).rounded()), Int32((p.y * 50).rounded()), Int32((p.z * 50).rounded()))
    }
}
