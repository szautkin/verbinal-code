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
        let chrome = [statusColumnFrame, boardKeyFrame, walkThroughBarFrame, minimapFrame, fitButtonFrame, blueprintDockFrame,
                      bottomNoticesFrame, focusBreadcrumbFrame]
            .compactMap(local).filter { $0.width > 1 && $0.height > 1 }.map { $0.insetBy(dx: -6, dy: -6) }
        return (size, bounds, chrome)
    }

    /// The part of the board a fit should fill: `bounds` less a band along the top as deep as the chrome there (status
    /// column, key) and along the bottom as tall as the chrome there (minimap, bar, fit button).
    /// A tall narrow strip along a side edge (the viewport toolbar, bottom right) narrows the room from the sides instead:
    /// a band across the whole board for it left a strip ~190 pt tall to fit into, and every stage landed small (the
    /// user, 2026-12-10). Symmetric, so what is framed stays in the middle of the board.
    static func framingRect(_ room: (size: CGSize, bounds: CGRect, chrome: [CGRect])) -> CGRect {
        let h = room.size.height, w = room.size.width
        func isStrip(_ r: CGRect) -> Bool { r.width < w * 0.12 && r.height > 2 * r.width && (r.minX < w * 0.15 || r.maxX > w * 0.85) }
        let bands = room.chrome.filter { !isStrip($0) }
        let top = bands.filter { $0.minY < h * 0.3 }.map(\.maxY).max() ?? room.bounds.minY
        let bottom = bands.filter { $0.maxY > h * 0.7 }.map(\.minY).min() ?? room.bounds.maxY
        let minY = max(room.bounds.minY, top), maxY = min(room.bounds.maxY, bottom)
        guard maxY - minY > 80 else { return room.bounds }   // a board too short for bands: use it all
        var inset: CGFloat = 0
        for s in room.chrome where isStrip(s) && s.maxY > minY && s.minY < maxY {
            inset = max(inset, s.midX > w / 2 ? room.bounds.maxX - s.minX : s.maxX - room.bounds.minX)
        }
        let width = room.bounds.width - 2 * inset
        guard width > 120 else { return CGRect(x: room.bounds.minX, y: minY, width: room.bounds.width, height: maxY - minY) }
        return CGRect(x: room.bounds.minX + inset, y: minY, width: width, height: maxY - minY)
    }

    /// The box of what is drawn now — every pickable thing on the board (hidden islands aren't drawn; what the
    /// spotlight folded doesn't count).
    func shownBox() -> (min: SIMD3<Float>, max: SIMD3<Float>)? { boardRenderProxy?.shownBounds() }

    /// Gallery framing rect for Blueprint Mode: keeps clear of centered top HUD and bottom dock without letting
    /// narrow corner chrome (top-right KEY, bottom-left minimap, bottom-right viewport toolbar) crush the canvas vertically.
    static func blueprintFramingRect(_ room: (size: CGSize, bounds: CGRect, chrome: [CGRect])) -> CGRect {
        let h = room.size.height, w = room.size.width
        let topWide = room.chrome.filter { r in
            r.minY < h * 0.3 && !(r.minX > w * 0.55 && r.width < w * 0.42)
        }.map(\.maxY).max() ?? room.bounds.minY
        let bottom = room.chrome.filter { r in
            r.maxY > h * 0.7
                && !(r.minX > w * 0.78 && r.width < 96)
                && !(r.maxX < w * 0.24 && r.width < 220)
        }.map(\.minY).min() ?? (room.bounds.maxY - 84)
        let minY = max(room.bounds.minY + 12, min(topWide + 8, h * 0.20))
        let maxY = min(room.bounds.maxY - 12, max(bottom - 10, minY + 120))
        guard maxY - minY > 100 else { return framingRect(room) }
        return CGRect(x: room.bounds.minX + 18, y: minY, width: max(120, room.bounds.width - 36), height: maxY - minY)
    }

    /// Screen-aware fit margin for Blueprint Mode: calibrated to the reference 1920×1080 framing (`~0.79`, matching the
    /// exact ~942 zoom level with balanced gallery margins for pills and docks) and smoothly extrapolated across compact
    /// laptops (1280×800), 1440p, 4K (3840×2160), and 8K (7680×4320) displays so composition stays consistent everywhere.
    static func blueprintFitMargin(for viewport: CGSize) -> Float {
        let h = max(Float(viewport.height), 600)
        let scaled = 0.79 * pow(1000.0 / h, 0.16)
        return min(max(scaled, 0.64), 0.86)
    }

    /// True when a non-empty blueprint (parts or high-level containers) is visible on the board.
    var isBlueprintVisible: Bool {
        if let g = blueprint, (!g.nodes.isEmpty || !g.containers.isEmpty), blueprintLayer != .code { return true }
        return false
    }

    /// Camera direction for Center & Fit: respects the active projection preset (Top-Down stays straight overhead,
    /// Front stays side-on elevation, 3D uses Blueprint Mode's gallery 3/4 angle or the code repo's home angle).
    var fitDirection: (azimuth: Float, elevation: Float) {
        switch cameraProjection {
        case .topDown:
            return (0, .pi / 2 - 0.05)
        case .front:
            return (0, 0.14)
        case .isometric, .perspective:
            if isBlueprintVisible { return BlueprintLayout.heroDirection }
            return boardCamera?.homeDirection ?? (0.7, 0.5)
        }
    }

    /// Always-in-viewport guard for step-by-step blueprint authoring: projects the 8 corners of `shownBox()` through
    /// the live camera and eases out to `fitWhatIsShown()` whenever any corner falls outside the safe viewport band
    /// (so newly added parts or containers never spawn off-screen). Pure check helper exposed for unit testing.
    static func isBoxClipped(boxMin lo: SIMD3<Float>, boxMax hi: SIMD3<Float>, camera: Camera,
                             viewport: CGSize, safe: CGRect) -> Bool {
        guard viewport.width > 1, viewport.height > 1 else { return false }
        let vp = camera.viewProjection(aspect: Float(viewport.width / viewport.height))
        let xs = [lo.x, hi.x], ys = [lo.y, hi.y], zs = [lo.z, hi.z]
        let tol = safe.insetBy(dx: -8, dy: -8)
        for x in xs {
            for y in ys {
                for z in zs {
                    let c = vp * SIMD4<Float>(x, y, z, 1)
                    guard c.w > 0.01 else { return true }
                    let sx = CGFloat(c.x / c.w * 0.5 + 0.5) * viewport.width
                    let sy = CGFloat(0.5 - c.y / c.w * 0.5) * viewport.height
                    if !tol.contains(CGPoint(x: sx, y: sy)) { return true }
                }
            }
        }
        return false
    }

    func fitIfBlueprintClipped() {
        guard isBlueprintVisible, let cam = boardCamera, let room = boardRoom(), let box = shownBox() else { return }
        let safe = Self.blueprintFramingRect(room)
        if Self.isBoxClipped(boxMin: box.min, boxMax: box.max, camera: cam, viewport: room.size, safe: safe) {
            fitWhatIsShown()
        }
    }

    /// The pose that fits a district on the stage: into the part of the board its controls leave free, from where the
    /// camera looks now — as a dissected island is fitted. (An element's 60 % fit, centred in the view, left each level
    /// of a drill-down small in the middle of the board, under the pills.)
    func stageFitPose(boxMin: SIMD3<Float>, boxMax: SIMD3<Float>, camera cam: Camera) -> (target: SIMD3<Float>, distance: Float) {
        let hi = boxMax + SIMD3(0, 4, 0)
        if let room = boardRoom() {
            return cam.fitPose(boxMin: boxMin, boxMax: hi, inside: Self.framingRect(room), viewport: room.size,
                               azimuth: cam.azimuth, elevation: cam.elevation, margin: 0.9)
        }
        let vs = boardView?.bounds.size
        let aspect: Float = (vs.map { $0.height > 1 ? Float($0.width / $0.height) : 1.45 }) ?? 1.45
        return cam.elementFramePose(boxMin: boxMin, boxMax: hi, aspect: aspect)
    }

    /// Center & Fit (QA4-05): what is shown, framed in the part of the board its controls leave free, from the board's
    /// home angle — from wherever the camera is. Go ▸ Center & Fit (⌘0), F with nothing selected, `camera_reset` and
    /// the board's button all come here. Without a board to measure, the home framing.
    func fitWhatIsShown() {
        guard let cam = boardCamera else { return }
        let now = CACurrentMediaTime()
        guard let room = boardRoom(), let box = shownBox() else { cam.goHome(now: now); return }
        cam.sceneRadius = max(cam.sceneRadius, simd_length(box.max - box.min) + 20)
        let a = fitDirection
        let targetRect = isBlueprintVisible ? Self.blueprintFramingRect(room) : Self.framingRect(room)
        let fitMargin: Float = isBlueprintVisible ? Self.blueprintFitMargin(for: room.size) : 0.9
        let pose = cam.fitPose(boxMin: box.min, boxMax: box.max, inside: targetRect, viewport: room.size,
                               azimuth: a.azimuth, elevation: a.elevation, margin: fitMargin)
        cam.flyTo(target: pose.target, distance: pose.distance, azimuth: a.azimuth, elevation: a.elevation, duration: 0.5, now: now)
    }
}
