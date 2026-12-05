// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import simd

/// What a code-flow step's hops look like on the board (CF-02): an arc from one node to the next, and beads of light
/// travelling along it in the direction the data goes — so "A → B → C" reads as movement, not as one more line.
/// Pure geometry; the viewport feeds the arcs to one EdgePass and the beads, per frame, to a glowing one.
struct FlowHopPath: Equatable {
    let points: [SIMD3<Float>]   // the arc, from → to
    let color: SIMD3<Float>
    let label: String?
    var dashed = false           // a blueprint's feedback wire: a meant loop, drawn broken
    var edgeID: String? = nil    // set on blueprint wires so their midpoint pill opens the wire editor
}

enum FlowPaths {
    static let arcSegments = 32
    static let beadsPerHop = 3
    static let speed: Float = 0.42        // path lengths per second
    static let beadLength: Float = 0.06   // share of the path one bead covers

    /// An arc lifted over the gap — higher for a longer hop — so it clears the buildings between the two ends.
    static func arc(from a: SIMD3<Float>, to b: SIMD3<Float>, segments: Int = arcSegments) -> [SIMD3<Float>] {
        let lift = max(a.y, b.y) + 1.5 + simd_distance(SIMD2(a.x, a.z), SIMD2(b.x, b.z)) * 0.3
        let mid = (a + b) * 0.5
        let control = SIMD3<Float>(mid.x, lift * 1.6 - (a.y + b.y) * 0.3, mid.z)
        return (0...segments).map { i in
            let t = Float(i) / Float(segments), u = 1 - t
            return u * u * a + 2 * u * t * control + t * t * b
        }
    }

    /// The arc as line pieces (the hop's track).
    static func track(_ p: FlowHopPath) -> [LineSeg] {
        zip(p.points, p.points.dropFirst()).enumerated().compactMap { i, ab in
            p.dashed && i % 2 == 1 ? nil : LineSeg(a: ab.0, b: ab.1, color: p.color)
        }
    }

    /// The point `f` (0…1) of the way along a polyline, by length.
    static func point(on pts: [SIMD3<Float>], at f: Float) -> SIMD3<Float> {
        guard pts.count > 1 else { return pts.first ?? .zero }
        let lengths = zip(pts, pts.dropFirst()).map { simd_distance($0, $1) }
        var remaining = max(0, min(1, f)) * lengths.reduce(0, +)
        for (i, l) in lengths.enumerated() {
            if remaining <= l || i == lengths.count - 1 {
                let t = l > 0 ? min(1, remaining / l) : 0
                return pts[i] + (pts[i + 1] - pts[i]) * t
            }
            remaining -= l
        }
        return pts.last!
    }

    /// The beads at scene time `time`: evenly spaced, moving from → to. With Reduce Motion they hold still as markers
    /// pointing the way (half and four-fifths along), so the direction still reads without movement.
    static func beads(_ paths: [FlowHopPath], time: Float, reduceMotion: Bool) -> [LineSeg] {
        var out: [LineSeg] = []
        for p in paths where p.points.count > 1 {
            let spots: [Float] = reduceMotion ? [0.5, 0.8]
                : (0..<beadsPerHop).map { i in (time * speed + Float(i) / Float(beadsPerHop)).truncatingRemainder(dividingBy: 1) }
            for f in spots {
                let a = point(on: p.points, at: f), b = point(on: p.points, at: min(1, f + beadLength))
                out.append(LineSeg(a: a, b: b, color: p.color * 3))   // hot: the glow pass blooms it
            }
        }
        return out
    }

    /// The box a walk-through step needs on screen (B4, QA2-04): every part it names, and every hop's arc — drawn with
    /// the same `arc` the board uses, from the top of one end's box to the top of the other's — plus room above the
    /// arcs for the hop names. nil when nothing resolves.
    static func stepBox(parts: [(min: SIMD3<Float>, max: SIMD3<Float>)],
                        hops: [(from: (min: SIMD3<Float>, max: SIMD3<Float>), to: (min: SIMD3<Float>, max: SIMD3<Float>))])
        -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        var pts = parts.flatMap { [$0.min, $0.max] }
        func top(_ b: (min: SIMD3<Float>, max: SIMD3<Float>)) -> SIMD3<Float> { SIMD3((b.min.x + b.max.x) / 2, b.max.y, (b.min.z + b.max.z) / 2) }
        for h in hops {
            pts += [h.from.min, h.from.max, h.to.min, h.to.max]
            pts += arc(from: top(h.from), to: top(h.to)).map { $0 + SIMD3<Float>(0, labelRoom, 0) }
        }
        guard var lo = pts.first else { return nil }
        var hi = lo
        for p in pts { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        return (lo, hi)
    }
    /// Height kept above an arc for its floating hop name.
    static let labelRoom: Float = 1.5
}

