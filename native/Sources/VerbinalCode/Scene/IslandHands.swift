// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

/// Building in 3-D by hand (C6): the pure parts of a drag, a nudge and a turn — so the hands and a tool land on the
/// same numbers, and each is tested without a window.
enum IslandHands {
    static let unit: Float = 1          // ground and height snap to whole units…
    static let reach: Float = 0.6       // …or to another island's line within this reach (it wins)

    /// Snaps a move (Norman: constraints that help, with feedback). The moving thing's centre lands on whole units —
    /// or, within `reach`, on another island's x, z or height, which is named so the board can draw the guide.
    static func snap(delta: SIMD3<Float>, from center: SIMD3<Float>, others: [(name: String, center: SIMD3<Float>)],
                     axes: SIMD3<Float> = SIMD3(1, 1, 1)) -> (delta: SIMD3<Float>, aligned: [(axis: Int, name: String, value: Float)]) {
        var target = center + delta
        var aligned: [(Int, String, Float)] = []
        for a in 0..<3 where axes[a] != 0 && delta[a] != 0 {
            let near = others.map { ($0.name, $0.center[a]) }.filter { abs($0.1 - target[a]) < reach }
                .min { abs($0.1 - target[a]) < abs($1.1 - target[a]) }
            if let (name, v) = near { target[a] = v; aligned.append((a, name, v)) }
            else { target[a] = (target[a] / unit).rounded() * unit }
        }
        return (target - center, aligned)
    }

    /// Moving several islands as ONE structure: turning them all about `pivot` by `rotation` is, island by island, a
    /// move round the pivot and the same turn about its own centre — which is how each is stored. Returns each move.
    static func structureMoves(centers: [SIMD3<Float>], pivot: SIMD3<Float>, rotation: simd_quatf,
                               translation: SIMD3<Float>) -> [SIMD3<Float>] {
        centers.map { c in rotation.act(c - pivot) + pivot - c + translation }
    }

    enum Arrow { case left, right, up, down }

    /// An arrow key's nudge, relative to the view (as in Keynote and Freeform): ← → along the screen, ↑ ↓ away from
    /// and toward the viewer on the ground; ⌥↑ / ⌥↓ raise and lower; ⇧ is ten times as far.
    static func nudge(_ key: Arrow, shift: Bool, option: Bool, cameraAzimuth az: Float) -> SIMD3<Float> {
        let step: Float = shift ? 10 : 1
        let right = SIMD3<Float>(cos(az), 0, -sin(az)), away = -SIMD3<Float>(sin(az), 0, cos(az))
        switch (key, option) {
        case (.up, true): return SIMD3(0, step, 0)
        case (.down, true): return SIMD3(0, -step, 0)
        case (.left, _): return -right * step
        case (.right, _): return right * step
        case (.up, false): return away * step
        case (.down, false): return -away * step
        }
    }
}
