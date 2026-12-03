import XCTest
import simd
@testable import VerbinalCode

/// QA-07: framing one element shows it whole, centred, with room around it — a big file no longer fills the window
/// and runs under the top HUD. Measured by projecting the box through the camera at the framed pose.
final class ElementFramingTests: XCTestCase {
    /// The box's projected height and width as shares of the view, and its top edge (NDC y, +1 = the top).
    private func projected(_ mn: SIMD3<Float>, _ mx: SIMD3<Float>, aspect: Float) -> (h: Float, w: Float, top: Float) {
        let cam = Camera()
        cam.elevation = 0.5; cam.azimuth = 0.7
        let pose = cam.elementFramePose(boxMin: mn, boxMax: mx, aspect: aspect)
        cam.target = pose.target; cam.distance = pose.distance
        let vp = cam.viewProjection(aspect: aspect)
        var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for x in [mn.x, mx.x] { for y in [mn.y, mx.y] { for z in [mn.z, mx.z] {
            let c = vp * SIMD4<Float>(x, y, z, 1)
            let n = SIMD2<Float>(c.x, c.y) / c.w
            lo = simd_min(lo, n); hi = simd_max(hi, n)
        } } }
        return ((hi.y - lo.y) / 2, (hi.x - lo.x) / 2, hi.y)
    }

    func testABigFileIsFramedWholeWithRoomForTheHUD() {
        // AppModel.swift's glyph: a 3,368-line file is a tall, wide tower.
        let f = projected(SIMD3<Float>(-2.2, 0, -2.2), SIMD3<Float>(2.2, 9, 2.2), aspect: 1.6)
        XCTAssertLessThanOrEqual(max(f.h, f.w), Camera.elementFill + 0.02, "never more than ~60% of the view")
        XCTAssertGreaterThanOrEqual(max(f.h, f.w), 0.45, "and still big enough to read")
        XCTAssertLessThan(f.top, 0.75, "its top stays below the board's top band (the status column)")
    }

    func testASmallFileIsNeverBlownUpPastTheSameShare() {
        let f = projected(SIMD3<Float>(-0.3, 0, -0.3), SIMD3<Float>(0.3, 0.4, 0.3), aspect: 1.6)
        XCTAssertLessThanOrEqual(max(f.h, f.w), Camera.elementFill + 0.02)
    }
}
