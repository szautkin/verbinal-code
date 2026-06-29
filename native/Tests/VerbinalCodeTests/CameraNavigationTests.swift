import XCTest
import simd
@testable import VerbinalCode

/// Device-free assertions for the orbit `Camera` — the 3D navigation primitive. Locks the clamps, the
/// pixel-drag vs programmatic azimuth sign, multiplicative zoom + its bounds, home framing, the `frameDistance`
/// curve, pan reversibility, and the glide-cancel policy. (PlateControlTests already covers the glide
/// mid/arrive + orbit-cancel and the frameDistance cap; these fill the rest.)
final class CameraNavigationTests: XCTestCase {
    private let lim = Float.pi / 2 - 0.05   // the elevation clamp in orbit / orbitRadians

    func testOrbitClampsElevationBothEnds() {
        let up = Camera(); up.orbit(dx: 0, dy: 100_000)
        XCTAssertEqual(up.elevation, lim, accuracy: 1e-5, "elevation can't pass +(π/2−0.05) — no gimbal flip over the top")
        let down = Camera(); down.orbit(dx: 0, dy: -100_000)
        XCTAssertEqual(down.elevation, -lim, accuracy: 1e-5, "…nor below −(π/2−0.05)")
    }

    func testOrbitVsOrbitRadiansAzimuthSign() {
        // Pixel-drag: dragging right (dx>0) turns the view one way (azimuth DECREASES, ×0.01/pt).
        let drag = Camera()   // azimuth starts 0.7
        drag.orbit(dx: 10, dy: 0)
        XCTAssertEqual(drag.azimuth, 0.6, accuracy: 1e-5, "drag dx=10 → azimuth 0.7 − 0.1")
        // Programmatic (MCP camera_orbit): positive daz INCREASES azimuth, in raw radians.
        let prog = Camera()
        prog.orbitRadians(daz: 0.1, del: 0)
        XCTAssertEqual(prog.azimuth, 0.8, accuracy: 1e-5, "orbitRadians daz=0.1 → azimuth 0.7 + 0.1 (opposite sign convention)")
        prog.orbitRadians(daz: 0, del: 100)
        XCTAssertEqual(prog.elevation, lim, accuracy: 1e-5, "orbitRadians clamps elevation too")
    }

    func testZoomIsMultiplicativeAndClamped() {
        let c = Camera()                      // distance 9
        c.zoom(50)
        XCTAssertEqual(c.distance, 4.5, accuracy: 1e-4, "zoom is multiplicative: 9 × (1 − 0.5)")
        let near = Camera(); near.zoom(1_000)
        XCTAssertEqual(near.distance, 1.5, accuracy: 1e-5, "zoom-in clamps at the 1.5 floor")
        let far = Camera(); far.zoom(-100_000)
        XCTAssertEqual(far.distance, Camera.maxDistance, accuracy: 1e-3, "zoom-out clamps at maxDistance (400)")
    }

    func testGoHomeRestoresSavedFraming() {
        let c = Camera()
        c.target = SIMD3<Float>(1, 2, 3); c.distance = 20; c.azimuth = 1.0; c.elevation = 0.3
        c.saveHome()
        c.orbit(dx: 5, dy: 5); c.zoom(30); c.pan(dx: 7, dy: -4)   // wander off
        XCTAssertNotEqual(c.distance, 20, accuracy: 0.001, "precondition: we actually moved")
        c.goHome()
        XCTAssertEqual(c.target, SIMD3<Float>(1, 2, 3))
        XCTAssertEqual(c.distance, 20, accuracy: 1e-5)
        XCTAssertEqual(c.azimuth, 1.0, accuracy: 1e-5)
        XCTAssertEqual(c.elevation, 0.3, accuracy: 1e-5)
    }

    func testFrameDistanceCurve() {
        XCTAssertEqual(Camera.frameDistance(forExtent: 1), 18, accuracy: 1e-5, "tiny repo floored to 18 so the strata still show")
        XCTAssertEqual(Camera.frameDistance(forExtent: 20), 52, accuracy: 1e-5, "mid-range tracks extent × 2.6")
        XCTAssertEqual(Camera.frameDistance(forExtent: 100_000), Camera.maxDistance, accuracy: 1e-3, "huge repo capped")
    }

    func testPanIsReversibleInTheViewBasis() {
        let c = Camera(); c.target = .zero
        XCTAssertEqual(c.target, .zero)
        c.pan(dx: 0, dy: 0)
        XCTAssertEqual(c.target, .zero, "a zero pan is a no-op")
        c.pan(dx: 12, dy: -7)
        XCTAssertGreaterThan(simd_distance(c.target, .zero), 0.001, "pan moves the orbit target")
        c.pan(dx: -12, dy: 7)
        XCTAssertEqual(simd_distance(c.target, .zero), 0, accuracy: 1e-4, "an equal-and-opposite pan returns to start (rotation basis is target-independent)")
    }

    func testPanCancelsGlideButZoomDoesNot() {
        // pan / orbit are MANUAL re-aims → they cancel an in-progress glide (never fight the user).
        let panned = Camera(); panned.target = .zero
        panned.glideTarget(to: SIMD3<Float>(5, 0, 0), now: 0)
        panned.pan(dx: 0, dy: 0)                                   // cancels (and a 0-pan doesn't move the target)
        XCTAssertFalse(panned.advanceAnimations(now: 0.2), "pan cancels the glide")
        XCTAssertEqual(simd_distance(panned.target, .zero), 0, accuracy: 1e-5, "…and the target stayed put")
        // zoom changes distance only → it leaves a glide running (you can zoom while it eases in).
        let zoomed = Camera(); zoomed.target = .zero
        zoomed.glideTarget(to: SIMD3<Float>(5, 0, 0), now: 0)
        zoomed.zoom(10)
        XCTAssertTrue(zoomed.advanceAnimations(now: 0.2), "zoom does NOT cancel the glide")
        XCTAssertGreaterThan(zoomed.target.x, 0.001, "…the glide kept easing toward the goal")
    }

    func testEyeFollowsSphericalConvention() {
        let c = Camera(); c.target = .zero; c.distance = 10; c.elevation = 0
        c.azimuth = 0
        XCTAssertEqual(simd_distance(c.eye, SIMD3<Float>(0, 0, 10)), 0, accuracy: 1e-4, "azimuth 0, elevation 0 → eye on +Z")
        c.azimuth = .pi / 2
        XCTAssertEqual(simd_distance(c.eye, SIMD3<Float>(10, 0, 0)), 0, accuracy: 1e-4, "azimuth π/2 → eye on +X")
    }
}
