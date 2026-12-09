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

    /// An arc lifted over the gap — sleek and low-profile inside a container (`lowProfile: true`), taut and graceful
    /// across container boundaries, or soaring cleanly above the tallest tier in a back-bowed architectural skybridge
    /// when `elevated` is true (feedback / return loops so they never slash across forward labels or silhouettes).
    static func arc(from a: SIMD3<Float>, to b: SIMD3<Float>, segments: Int = arcSegments,
                    elevated: Bool = false, lowProfile: Bool = false, bowZ: Float? = nil) -> [SIMD3<Float>] {
        let dist = simd_distance(SIMD2(a.x, a.z), SIMD2(b.x, b.z))
        let lift: Float
        if elevated {
            lift = max(max(a.y, b.y) + 18, 34) + min(dist * 0.22, 24)
        } else if lowProfile {
            lift = max(a.y, b.y) + 0.8 + min(dist * 0.08, 4.5)
        } else {
            lift = max(a.y, b.y) + 1.5 + min(dist * 0.24, 16)
        }
        let mid = (a + b) * 0.5
        let zBow: Float = bowZ ?? (elevated ? -14 : 0)
        let control = SIMD3<Float>(mid.x, lift * 1.6 - (a.y + b.y) * 0.3, mid.z + zBow)
        return (0...segments).map { i in
            let t = Float(i) / Float(segments), u = 1 - t
            return u * u * a + 2 * u * t * control + t * t * b
        }
    }

    /// Snapshot of one blueprint wire captured at the start of a live slab drag so wires re-arc smoothly at 60fps
    /// instead of detaching from dragged silhouettes.
    struct WireDragSpec: Equatable {
        let fromSlab: String
        let toSlab: String
        let baseFrom: SIMD3<Float>
        let baseTo: SIMD3<Float>
        let color: SIMD3<Float>
        let label: String
        let dashed: Bool
        let elevated: Bool
        var lowProfile: Bool = false
        let edgeID: String
    }

    /// Re-arcs blueprint wires live for the slabs in `moving` transformed by `transform`. Pure & unit-tested.
    static func rubberBanded(_ specs: [WireDragSpec], moving: Set<String>, by transform: simd_float4x4) -> [FlowHopPath] {
        func xform(_ p: SIMD3<Float>) -> SIMD3<Float> {
            let v = transform * SIMD4<Float>(p.x, p.y, p.z, 1)
            return SIMD3<Float>(v.x, v.y, v.z)
        }
        return specs.map { s in
            let a = moving.contains(s.fromSlab) ? xform(s.baseFrom) : s.baseFrom
            let b = moving.contains(s.toSlab) ? xform(s.baseTo) : s.baseTo
            return FlowHopPath(points: arc(from: a, to: b, elevated: s.elevated, lowProfile: s.lowProfile),
                               color: s.color, label: s.label, dashed: s.dashed, edgeID: s.edgeID)
        }
    }

    /// The arc as line pieces (the hop's track).
    static func track(_ p: FlowHopPath) -> [LineSeg] {
        zip(p.points, p.points.dropFirst()).enumerated().compactMap { i, ab in
            p.dashed && i % 2 == 1 ? nil : LineSeg(a: ab.0, b: ab.1, color: p.color)
        }.joined()   // one hop, one line (dashes and all)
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

