// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

/// What a walk-through step's camera can see (QA3-05: stepping 1 → 6 → 1 left the camera behind an upper tier's
/// packages, the step's own files out of sight). Pure — the board's boxes and the camera's direction in, a share and
/// the names of what is in the way out — so it is measured and tested without a window, and the same numbers reach
/// the person (the walk-through bar) and an assistant (`get_current_view`, `code_flow_step`).
enum StepView {
    /// Something on the board that can stand in the way, named for the person ("Human UI Shell's packages").
    struct Box: Equatable {
        var min: SIMD3<Float>
        var max: SIMD3<Float>
        var name: String
    }

    /// Where the camera looks from: the orbit angles of `Camera` (radians).
    struct Direction: Equatable {
        var azimuth: Float
        var elevation: Float
    }

    /// How much of the step's subject has a clear line to the camera (0…1), and what blocks the rest, most first.
    struct Report: Equatable {
        var visible: Float
        var blockedBy: [String]
        static let clear = Report(visible: 1, blockedBy: [])
    }

    /// The unit vector from the orbit target toward the eye — `Camera.eye`'s formula.
    static func back(_ d: Direction) -> SIMD3<Float> {
        let ce = cos(d.elevation), se = sin(d.elevation)
        return SIMD3(ce * sin(d.azimuth), se, ce * cos(d.azimuth))
    }

    /// At most `cap` of `points`, evenly picked, so a step about a 900-file island costs what a 96-file one does.
    static func samples(_ points: [SIMD3<Float>], cap: Int = 96) -> [SIMD3<Float>] {
        guard points.count > cap, cap > 0 else { return points }
        let stride = Double(points.count) / Double(cap)
        return (0..<cap).map { points[Int(Double($0) * stride)] }
    }

    /// The share of `samples` with a clear line to the camera. Orthographic (`eye` nil): the line runs from the
    /// point along `back` out of the scene. Perspective: from the point to `eye`. A line starts a hair above its
    /// point, so the box a point sits on never blocks it.
    static func visibility(_ samples: [SIMD3<Float>], back: SIMD3<Float>, eye: SIMD3<Float>?, occluders: [Box]) -> Report {
        guard !samples.isEmpty else { return .clear }
        var blocked = 0
        var counts: [String: Int] = [:]
        for p in samples {
            let dir: SIMD3<Float>, far: Float
            if let eye {
                let v = eye - p
                far = simd_length(v)
                guard far > 0.001 else { continue }
                dir = v / far
            } else {
                dir = simd_normalize(back)
                far = .greatestFiniteMagnitude
            }
            // The nearest box in the way names the block (what the person sees in front of the point).
            var nearest: (t: Float, name: String)?
            for b in occluders {
                if let t = hit(origin: p, dir: dir, from: 0.05, to: far, b), t < (nearest?.t ?? .greatestFiniteMagnitude) {
                    nearest = (t, b.name)
                }
            }
            if let n = nearest { blocked += 1; counts[n.name, default: 0] += 1 }
        }
        let names = counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
        return Report(visible: Float(samples.count - blocked) / Float(samples.count), blockedBy: Array(names.prefix(3)))
    }

    // MARK: choosing a direction (C2)

    /// The directions tried, in order, when the first one is blocked: turned 20°, 40°, 60° either way, then the same
    /// 10° and 20° higher — the nearest turn first, so the walk-through's view changes as little as it can.
    static func candidates(around d: Direction) -> [Direction] {
        let deg = Float.pi / 180
        var out: [Direction] = []
        for lift: Float in [0, 10, 20] {
            let el = min(d.elevation + lift * deg, 85 * deg)
            for turn: Float in [0, 20, -20, 40, -40, 60, -60] {
                let c = Direction(azimuth: d.azimuth + turn * deg, elevation: el)
                if !out.contains(c) { out.append(c) }
            }
        }
        return out
    }

    /// The first direction that sees everything; failing that, the one that sees the most (the earlier on a tie).
    static func choose(_ candidates: [Direction], see: (Direction) -> Report) -> (direction: Direction, report: Report)? {
        var best: (Direction, Report)?
        for c in candidates {
            let r = see(c)
            if r.visible >= 0.999 { return (c, r) }
            if r.visible > (best?.1.visible ?? -1) { best = (c, r) }
        }
        return best.map { (direction: $0.0, report: $0.1) }
    }

    /// Only what can stand in a line that RISES from the subject: a box wholly below the lowest point can't (every
    /// view looks down, 5° at least) — the cheap cut that keeps the search to a few milliseconds on a big board.
    static func relevant(_ occluders: [Box], above samples: [SIMD3<Float>]) -> [Box] {
        guard let low = samples.map(\.y).min() else { return [] }
        return occluders.filter { $0.max.y > low }
    }

    /// The entry distance of the ray `origin + t·dir` into box `b` within [from, to] (the slab test), or nil.
    static func hit(origin o: SIMD3<Float>, dir d: SIMD3<Float>, from: Float, to: Float, _ b: Box) -> Float? {
        var lo = from, hi = to
        for a in 0..<3 {
            if abs(d[a]) < 1e-7 {
                if o[a] < b.min[a] || o[a] > b.max[a] { return nil }
                continue
            }
            var t0 = (b.min[a] - o[a]) / d[a], t1 = (b.max[a] - o[a]) / d[a]
            if t0 > t1 { swap(&t0, &t1) }
            lo = Swift.max(lo, t0); hi = Swift.min(hi, t1)
            if lo > hi { return nil }
        }
        return lo
    }
}
