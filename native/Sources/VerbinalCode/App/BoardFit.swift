// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import QuartzCore
import simd

/// "Center & Fit" (QA4-05) and the board's room for what floats over it (QA4-04): ONE notion of where the board's own
/// controls are, shared by the island cards and the camera.
extension AppModel {
    /// The board in its own points: a margin in from its edges, stopping above the activity bar (`bounds`); and its own
    /// controls at their real frames — the status column, the key, the walk-through bar, the minimap, the fit button —
    /// nothing should cover (`chrome`). nil until the board has reported its frame.
    /// The board's frame in SwiftUI's global space, read from the live board view — AppKit's truth. The SwiftUI geometry
    /// callback inside the split view can miss a window's resize and keep the first layout (480 × 400 at a negative
    /// origin, seen live), and then Center & Fit framed into a phantom corner of the board. Else the reported frame.
    var liveBoardFrame: CGRect? {
        if let v = boardView, let content = v.window?.contentView, v.bounds.width > 1, v.bounds.height > 1 {
            let r = v.convert(v.bounds, to: content)
            return content.isFlipped ? r : CGRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height)
        }
        return boardFrame
    }

    func boardRoom(origin: CGPoint? = nil, size: CGSize? = nil) -> (size: CGSize, bounds: CGRect, chrome: [CGRect])? {
        let frame = (origin == nil || size == nil) ? liveBoardFrame : nil
        guard let size = size ?? frame?.size, let origin = origin ?? frame?.origin, size.width > 1, size.height > 1
        else { return nil }
        func local(_ r: CGRect?) -> CGRect? { r.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) } }
        var bounds = CGRect(origin: .zero, size: size).insetBy(dx: 10, dy: 10)
        if let bar = local(activityBarFrame), bar.minY < bounds.maxY, bar.maxY > bounds.minY {
            bounds.size.height = max(120, bar.minY - 6 - bounds.minY)
        }
        let chrome = [statusColumnFrame, boardKeyFrame, walkThroughBarFrame, minimapFrame, fitButtonFrame, blueprintDockFrame]
            .compactMap(local).filter { $0.width > 1 && $0.height > 1 }.map { $0.insetBy(dx: -6, dy: -6) }
        return (size, bounds, chrome)
    }

    /// The part of the board a fit should fill: `bounds` less a band along the top as deep as the chrome there (status
    /// column, key) and along the bottom as tall as the chrome there (minimap, bar, fit button).
    static func framingRect(_ room: (size: CGSize, bounds: CGRect, chrome: [CGRect])) -> CGRect {
        let h = room.size.height
        let top = room.chrome.filter { $0.minY < h * 0.3 }.map(\.maxY).max() ?? room.bounds.minY
        let bottom = room.chrome.filter { $0.maxY > h * 0.7 }.map(\.minY).min() ?? room.bounds.maxY
        let minY = max(room.bounds.minY, top), maxY = min(room.bounds.maxY, bottom)
        guard maxY - minY > 80 else { return room.bounds }   // a board too short for bands: use it all
        return CGRect(x: room.bounds.minX, y: minY, width: room.bounds.width, height: maxY - minY)
    }

    /// The box of what is drawn now — every pickable thing on the board (hidden islands aren't drawn; what the
    /// spotlight folded doesn't count).
    func shownBox() -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        guard let boxes = boardRenderProxy?.pickBoxes(), !boxes.isEmpty else { return nil }
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for b in boxes { lo = simd_min(lo, b.mn); hi = simd_max(hi, b.mx) }
        return lo.x <= hi.x ? (lo, hi) : nil
    }

    /// Center & Fit (QA4-05): what is shown, framed in the part of the board its controls leave free, from the board's
    /// home angle — from wherever the camera is. Go ▸ Center & Fit (⌘0), F with nothing selected, `camera_reset` and
    /// the board's button all come here. Without a board to measure, the home framing.
    func fitWhatIsShown() {
        guard let cam = boardCamera else { return }
        let now = CACurrentMediaTime()
        guard let room = boardRoom(), let box = shownBox() else { cam.goHome(now: now); return }
        let a = cam.homeDirection
        let pose = cam.fitPose(boxMin: box.min, boxMax: box.max, inside: Self.framingRect(room), viewport: room.size,
                               azimuth: a.azimuth, elevation: a.elevation)
        cam.flyTo(target: pose.target, distance: pose.distance, azimuth: a.azimuth, elevation: a.elevation, duration: 0.5, now: now)
    }
}
