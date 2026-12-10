// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import AppKit
import simd
import TestSupport
@testable import VerbinalCode

/// QA4-05: "Center & Fit" frames what is shown, in the part of the board its controls leave free, from the home angle —
/// one fit for Go ▸ Center & Fit (⌘0), F with nothing selected, camera_reset and the board's button.
@MainActor
final class CenterFitTests: XCTestCase {
    private let viewport = CGSize(width: 1000, height: 800)
    private let safe = CGRect(x: 10, y: 130, width: 980, height: 520)   // under the status column, over the bar

    private func corners(_ mn: SIMD3<Float>, _ mx: SIMD3<Float>) -> [SIMD3<Float>] {
        [mn.x, mx.x].flatMap { x in [mn.y, mx.y].flatMap { y in [mn.z, mx.z].map { SIMD3(x, y, $0) } } }
    }
    /// Where `cam` draws each corner, in the view's points (y down).
    private func onScreen(_ cam: Camera, _ pts: [SIMD3<Float>]) -> [CGPoint] {
        let vp = cam.viewProjection(aspect: Float(viewport.width / viewport.height))
        return pts.map { p in
            let c = vp * SIMD4<Float>(p.x, p.y, p.z, 1)
            return CGPoint(x: CGFloat(c.x / c.w * 0.5 + 0.5) * viewport.width, y: CGFloat(0.5 - c.y / c.w * 0.5) * viewport.height)
        }
    }

    func testTheBoxLandsInsideTheFreePartOfTheView() {
        let mn = SIMD3<Float>(-40, -6, -25), mx = SIMD3<Float>(60, 20, 35)
        for ortho in [true, false] {
            let cam = Camera(); cam.isOrthographic = ortho
            let pose = cam.fitPose(boxMin: mn, boxMax: mx, inside: safe, viewport: viewport, azimuth: 0.7, elevation: 0.5)
            cam.target = pose.target; cam.distance = pose.distance; cam.azimuth = 0.7; cam.elevation = 0.5
            let pts = onScreen(cam, corners(mn, mx))
            for p in pts { XCTAssertTrue(safe.insetBy(dx: -2, dy: -2).contains(p), "\(ortho ? "ortho" : "persp"): \(p) outside \(safe)") }
            let ys = pts.map(\.y), xs = pts.map(\.x)
            XCTAssertGreaterThan(max(ys.max()! - ys.min()!, (xs.max()! - xs.min()!) * safe.height / safe.width), safe.height * 0.6,
                                 "it fills the free part, not a corner of it")
        }
    }

    func testTheFreePartIsBetweenTheChromeBands() {
        let room = (size: viewport, bounds: CGRect(x: 10, y: 10, width: 980, height: 760),
                    chrome: [CGRect(x: 300, y: 4, width: 400, height: 120), CGRect(x: 760, y: 4, width: 230, height: 150),   // status column, key
                             CGRect(x: 4, y: 600, width: 200, height: 180), CGRect(x: 250, y: 680, width: 600, height: 100)])  // minimap, bar
        XCTAssertEqual(AppModel.framingRect(room), CGRect(x: 10, y: 154, width: 980, height: 446))
    }

    /// The viewport toolbar is a tall strip in the bottom-right corner: it narrows the room from both sides, never cuts a
    /// band across the whole board (a stage fitted into what was left looked small, 2026-12-10).
    func testASideStripNarrowsTheRoomInsteadOfCuttingABand() {
        let strip = CGRect(x: 940, y: 520, width: 52, height: 250)
        let room = (size: viewport, bounds: CGRect(x: 10, y: 10, width: 980, height: 760),
                    chrome: [CGRect(x: 300, y: 4, width: 400, height: 120), strip])
        let free = AppModel.framingRect(room)
        XCTAssertEqual(free.minY, 124); XCTAssertEqual(free.maxY, 770, "the full height below the status column")
        XCTAssertEqual(free.maxX, strip.minX, accuracy: 0.01, "clear of the strip…")
        XCTAssertEqual(free.midX, room.bounds.midX, accuracy: 0.01, "…and still centred on the board")
    }

    // MARK: one fit, everywhere

    private final class BoxesProxy: BoardRenderProxy {
        var boxes: [BoardPickBox] = []
        func snapshotPNG(width: Int, height: Int) -> Data? { nil }
        func focusPoint(forID id: String) -> SIMD3<Float>? { nil }
        func focusBox(forID id: String) -> (mn: SIMD3<Float>, mx: SIMD3<Float>)? { nil }
        func walkerVisit(forID id: String) {}
        func viewportCenterOnBoard() -> SIMD2<Float> { .zero }
        func occupiedFootprints() -> [(center: SIMD2<Float>, radius: Float)] { [] }
        func setPlateColor(_ module: String, _ baseColor: SIMD3<Float>) -> Bool { false }
        func setPlateRadius(_ module: String, _ radius: Float) -> Bool { false }
        func flashIsland(_ key: String) {}
        func flashNode(_ id: String) {}
        func boundingBox(ofIDs ids: Set<String>) -> (min: SIMD3<Float>, max: SIMD3<Float>)? { nil }
        func pickBoxes() -> [BoardPickBox] { boxes }
    }
    private let proxy = BoxesProxy()
    private let camera = Camera()

    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("fit"), autoLoadOnInit: false, liveWatcher: false)
        m.boardCamera = camera; m.boardRenderProxy = proxy
        m.boardFrame = CGRect(x: 0, y: 52, width: viewport.width, height: viewport.height)
        m.statusColumnFrame = CGRect(x: 300, y: 60, width: 400, height: 90)          // global: the board starts at y 52
        m.walkThroughBarFrame = CGRect(x: 250, y: 52 + 690, width: 600, height: 90)
        proxy.boxes = [BoardPickBox(mn: SIMD3(-30, 0, -20), mx: SIMD3(-10, 8, 0), target: .base("base:a"), island: "base:a"),
                       BoardPickBox(mn: SIMD3(20, 12, 10), mx: SIMD3(50, 30, 40), target: .base("base:b"), island: "base:b")]
        return m
    }
    private func landed() -> Camera.Pose {
        camera.advanceAnimations(now: CACurrentMediaTime() + 5)
        return Camera.Pose(target: camera.target, distance: camera.distance, azimuth: camera.azimuth, elevation: camera.elevation)
    }

    func testHomeFAndCameraResetAreOneFitOfWhatIsShown() throws {
        let m = model()
        camera.azimuth = 2.8; camera.elevation = 1.3; camera.distance = 300; camera.target = SIMD3(500, 0, -400)   // far away
        m.fitWhatIsShown()
        let fit = landed()
        XCTAssertEqual(fit.azimuth, camera.homeDirection.azimuth, accuracy: 1e-4, "from the home angle")
        let room = try XCTUnwrap(m.boardRoom())
        let free = AppModel.framingRect(room)
        let pts = onScreen(camera, corners(SIMD3(-30, 0, -20), SIMD3(50, 30, 40)))
        for p in pts { XCTAssertTrue(free.insetBy(dx: -2, dy: -2).contains(p), "\(p) outside \(free)") }

        for (name, act) in [("F with nothing selected", { m.frameSelectionOrHome() }),
                            ("camera_reset", { _ = AppActions(model: m).resetCamera() })] as [(String, () -> Void)] {
            camera.azimuth = 0.1; camera.distance = 12; camera.target = .zero
            act()
            let p = landed()
            XCTAssertLessThan(simd_distance(p.target, fit.target), 1e-3, name)
            XCTAssertEqual(p.distance, fit.distance, accuracy: 1e-3, name)
        }
    }

    /// Seen live (Blueprint Phase 5): the SwiftUI geometry callback kept the window's FIRST layout (480 × 400 at a negative
    /// origin) after the window grew, and the fit framed into a phantom corner. The board's frame is read from its view.
    func testTheBoardsFrameComesFromItsLiveViewNotAStaleReport() throws {
        let m = model()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: true)
        let board = NSView(frame: NSRect(x: 100, y: 50, width: 900, height: 700))   // content is not flipped: y from the bottom
        window.contentView?.addSubview(board)
        m.boardView = board
        m.boardFrame = CGRect(x: -190, y: -98, width: 480, height: 400)   // the stale report
        XCTAssertEqual(m.liveBoardFrame, CGRect(x: 100, y: 50, width: 900, height: 700), "top-left space: 800 − (50 + 700) = 50")
        XCTAssertEqual(try XCTUnwrap(m.boardRoom()).size, CGSize(width: 900, height: 700))
        m.boardView = nil
        XCTAssertEqual(m.liveBoardFrame, m.boardFrame, "no live view (tests, early launch): the reported frame")
    }

    func testItFramesTheBoardAsItIsNowNotAsItLoaded() {
        let m = model()
        m.fitWhatIsShown()
        let before = landed()
        proxy.boxes = proxy.boxes.map { BoardPickBox(mn: $0.mn + SIMD3(200, 0, 0), mx: $0.mx + SIMD3(200, 0, 0), target: $0.target, island: $0.island) }
        m.fitWhatIsShown()
        XCTAssertEqual(landed().target.x - before.target.x, 200, accuracy: 0.01, "the islands moved: the fit follows them")
    }

    func testProjectionPresetsTopDownOrthoPerspectiveFrontAndZoom() {
        let m = model()
        // 1. Default 3D Perspective
        XCTAssertEqual(m.cameraProjection, .perspective)
        XCTAssertFalse(camera.isOrthographic)
        XCTAssertTrue(m.is3D)

        // 2. Top (2D Plan): switches to overhead orthographic and keeps Top-Down on Center & Fit.
        m.applyCameraProjection(.topDown)
        let top = landed()
        XCTAssertEqual(m.cameraProjection, .topDown)
        XCTAssertTrue(camera.isOrthographic)
        XCTAssertFalse(m.is3D)
        XCTAssertEqual(top.azimuth, 0, accuracy: 1e-4)
        XCTAssertEqual(top.elevation, .pi / 2 - 0.05, accuracy: 1e-4)
        // Center & Fit while in Top-Down preserves the overhead angle.
        camera.azimuth = 1.2
        m.fitWhatIsShown()
        XCTAssertEqual(landed().elevation, .pi / 2 - 0.05, accuracy: 1e-4, "Center & Fit respects Top-Down projection")

        // 3. 3D Isometric (Orthographic 3/4 view)
        m.applyCameraProjection(.isometric)
        let iso = landed()
        XCTAssertEqual(m.cameraProjection, .isometric)
        XCTAssertTrue(camera.isOrthographic)
        XCTAssertTrue(m.is3D)
        XCTAssertEqual(iso.elevation, camera.homeDirection.elevation, accuracy: 1e-4)

        // 4. Front Elevation (Orthographic side-on vertical tiers)
        m.applyCameraProjection(.front)
        let front = landed()
        XCTAssertEqual(m.cameraProjection, .front)
        XCTAssertTrue(camera.isOrthographic)
        XCTAssertEqual(front.azimuth, 0, accuracy: 1e-4)
        XCTAssertEqual(front.elevation, 0.14, accuracy: 1e-4)

        // 5. Lens flip in place & MCP `camera_set_projection` preset parity
        m.setCameraOrthographic(false)
        XCTAssertEqual(m.cameraProjection, .perspective)
        XCTAssertFalse(camera.isOrthographic)
        let r = AppActions(model: m).setProjection(nil, preset: "top")
        XCTAssertFalse(ToolOutcome.isFailure(r), r)
        XCTAssertEqual(m.cameraProjection, .topDown)

        // 6. Quick Zoom In / Zoom Out buttons drive the eased targetDistance cleanly
        let d0 = camera.targetDistance
        m.zoomCamera(stepIn: true)
        XCTAssertLessThan(camera.targetDistance, d0)
        m.zoomCamera(stepIn: false)
        XCTAssertGreaterThan(camera.targetDistance, d0 * 0.8)
    }

    func testBlueprintFitZoomCalibratedFor1080pAndExtrapolatedTo4KAnd8K() {
        // Reference 1920×1080 board geometry (998pt tall board, matching live 1080p capture).
        let vp1080 = CGSize(width: 1920, height: 998)
        let room1080 = (
            size: vp1080,
            bounds: CGRect(origin: .zero, size: vp1080).insetBy(dx: 10, dy: 10),
            chrome: [
                CGRect(x: 787, y: 2, width: 345, height: 72),      // top status HUD
                CGRect(x: 1562, y: 2, width: 352, height: 175),    // narrow top-right KEY
                CGRect(x: 6, y: 812, width: 168, height: 168),     // narrow bottom-left minimap (must not crush center band!)
                CGRect(x: 1858, y: 823, width: 54, height: 157),   // narrow bottom-right viewport toolbar
                CGRect(x: 178, y: 916, width: 1680, height: 64),   // centered bottom dock
            ]
        )
        let safe1080 = AppModel.blueprintFramingRect(room1080)
        XCTAssertGreaterThan(safe1080.maxY, 880, "narrow bottom-left minimap must not push the safe band up")
        let margin1080 = AppModel.blueprintFitMargin(for: vp1080)
        XCTAssertEqual(margin1080, 0.79, accuracy: 0.01)

        // Exact glaciarius 1080p Top-Down fit distance matches the calibrated ~942 reference closely.
        let lo = SIMD3<Float>(-441, 0.8, -371), hi = SIMD3<Float>(366, 28.5, 241)
        let cam = Camera(); cam.isOrthographic = true
        cam.sceneRadius = simd_length(hi - lo) + 20
        let pose1080 = cam.fitPose(boxMin: lo, boxMax: hi,
                                   inside: safe1080, viewport: vp1080, azimuth: 0, elevation: .pi / 2 - 0.05,
                                   margin: margin1080)
        XCTAssertEqual(pose1080.distance, 942, accuracy: 20, "1080p fit distance stays calibrated near the 942 reference")

        // Smooth monotonic extrapolation to 4K (3840×2160) and 8K (7680×4320): breathing room grows cleanly on huge displays.
        let marginLaptop = AppModel.blueprintFitMargin(for: CGSize(width: 1280, height: 720))
        let margin4K = AppModel.blueprintFitMargin(for: CGSize(width: 3840, height: 2080))
        let margin8K = AppModel.blueprintFitMargin(for: CGSize(width: 7680, height: 4200))
        XCTAssertGreaterThan(marginLaptop, margin1080)
        XCTAssertLessThan(margin4K, margin1080)
        XCTAssertLessThanOrEqual(margin8K, margin4K)
        XCTAssertGreaterThanOrEqual(margin8K, 0.64)
    }
}
