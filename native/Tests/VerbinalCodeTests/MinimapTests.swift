import XCTest
import SwiftUI
import AppKit
import simd
import TestSupport
@testable import VerbinalCode

/// The minimap's pure math (world-XZ ↔ map-point fit, the camera ground-frustum quad) + an offscreen
/// snapshot of the hosted SwiftUI overlay (→ /tmp/verbinal-minimap.png for eyeballing).
final class MinimapTests: XCTestCase {

    func testFitCentresAndScalesTheIslandUnion() {
        let islands = [Rect(x: 0, z: 0, w: 20, d: 10), Rect(x: 5, z: 2, w: 4, d: 4)]
        let proj = MinimapProjection.fit(islands: islands, side: 168, margin: 10)
        // The dominant axis (x: 0…20) fills side − 2·margin.
        XCTAssertEqual(proj.scale, (168 - 20) / 20, accuracy: 1e-6)
        // The union's centre lands on the map's centre.
        let c = proj.toMap(SIMD2<Float>(10, 5))
        XCTAssertEqual(c.x, 84, accuracy: 1e-4)
        XCTAssertEqual(c.y, 84, accuracy: 1e-4)
    }

    func testToWorldInvertsToMap() {
        let proj = MinimapProjection.fit(islands: [Rect(x: -30, z: 10, w: 60, d: 25)], side: 168)
        let p = SIMD2<Float>(-12.5, 22.75)
        let back = proj.toWorld(proj.toMap(p))
        XCTAssertEqual(back.x, p.x, accuracy: 1e-3)
        XCTAssertEqual(back.y, p.y, accuracy: 1e-3)
    }

    func testFitOnEmptyIslandsIsSane() {
        let proj = MinimapProjection.fit(islands: [], side: 168)
        XCTAssertEqual(proj.scale, 74, accuracy: 1e-4, "empty → unit extent (−1…1, span 2): scale = (side − 2·margin)/2 = (168 − 20)/2 = 74")
    }

    func testFrustumQuadTopDownAndHeading() {
        // Top-down (elevation π/2), azimuth 0: right = +X, forward = −Z; ortho half-height = distance/2.
        let q = MinimapProjection.frustumQuad(targetX: 0, targetZ: 0, distance: 20,
                                              azimuth: 0, elevation: .pi / 2, aspect: 1)
        XCTAssertEqual(q[0].x, 10, accuracy: 1e-3)   // +right +fwd corner
        XCTAssertEqual(q[0].y, -10, accuracy: 1e-3)
        XCTAssertEqual(q[2].x, -10, accuracy: 1e-3)  // −right −fwd corner
        XCTAssertEqual(q[2].y, +10, accuracy: 1e-3)
        // Quarter-turn: azimuth π/2 swings the forward axis onto −X.
        let r = MinimapProjection.frustumQuad(targetX: 0, targetZ: 0, distance: 20,
                                              azimuth: .pi / 2, elevation: .pi / 2, aspect: 1)
        XCTAssertEqual(r[0].x, -10, accuracy: 1e-3)  // fwd(−1,0)·halfD + right(0,−1)·halfW
        XCTAssertEqual(r[0].y, -10, accuracy: 1e-3)
        // A flatter camera sees DEEPER along the view axis (1/sin(elevation) stretch).
        let flat = MinimapProjection.frustumQuad(targetX: 0, targetZ: 0, distance: 20,
                                                 azimuth: 0, elevation: 0.6, aspect: 1)
        XCTAssertEqual(abs(flat[0].y), 10 / sin(Float(0.6)), accuracy: 1e-3, "footprint half-depth = (distance/2)/max(sin(elevation),0.35): at elev 0.6 that is 10/sin(0.6) ≈ 17.71")
    }

    @MainActor
    func testMinimapRendersOffscreen() throws {
        let m = AppModel(defaults: UserDefaults(suiteName: "minimap-\(UUID().uuidString)")!)
        m.minimapIslands = [
            MinimapIsland(key: "base:src/store", rect: Rect(x: -20, z: -14, w: 14, d: 12)),
            MinimapIsland(key: "base:src/roles", rect: Rect(x: 2, z: -10, w: 16, d: 10)),
            MinimapIsland(key: "base:src/shared", rect: Rect(x: -6, z: 4, w: 10, d: 10)),
        ]
        let cam = Camera()
        cam.target = SIMD3<Float>(-4, 1, -2); cam.distance = 24
        m.boardCamera = cam

        let size = NSSize(width: 200, height: 200)
        let host = NSHostingView(rootView:
            MinimapView(model: m)
                .frame(width: size.width, height: size.height)
                .background(Color(red: 0.11, green: 0.12, blue: 0.14))
                .preferredColorScheme(.dark))
        host.frame = NSRect(origin: .zero, size: size)
        host.wantsLayer = true
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
        host.displayIfNeeded()

        guard let rep = EditorRender.offscreenRep(for: host) else { throw XCTSkip("host cannot rasterize a bitmap") }
        XCTAssertGreaterThan(EditorRender.lightPixels(rep, stride: 4), 0, "the minimap actually drew islands + camera frustum, not a blank overlay")
        if let data = rep.representation(using: .png, properties: [:]) {
            try data.write(to: URL(fileURLWithPath: "/tmp/verbinal-minimap.png"))
            print("[minimap] wrote /tmp/verbinal-minimap.png  px=\(rep.pixelsWide)x\(rep.pixelsHigh)")
        }
    }
}
