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
}
