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

    func testZoomIsEasedMultiplicativeAndClamped() {
        let c = Camera()                      // distance 9, targetDistance 9
        c.zoom(50)
        XCTAssertEqual(c.targetDistance, 4.5, accuracy: 1e-4, "zoom is multiplicative on the eased target: 9 × (1 − 0.5)")
        XCTAssertEqual(c.distance, 9, accuracy: 1e-4, "…distance hasn't jumped — it EASES toward the target (smooth wheel zoom)")
        for _ in 0..<200 { c.advanceAnimations(now: 0) }   // settle the ease
        XCTAssertEqual(c.distance, 4.5, accuracy: 1e-3, "after settling, distance reaches the target")
        let near = Camera(); near.zoom(1_000)
        XCTAssertEqual(near.targetDistance, 1.5, accuracy: 1e-5, "zoom-in clamps at the 1.5 floor")
        let far = Camera(); far.zoom(-100_000)
        XCTAssertEqual(far.targetDistance, Camera.maxDistance, accuracy: 1e-3, "zoom-out clamps at maxDistance (400)")
    }

    func testZoomTowardCursorShiftsTargetAndCancelsGlide() {
        let c = Camera(); c.target = .zero; c.distance = 10; c.targetDistance = 10
        c.glideTarget(to: SIMD3<Float>(0, 0, 9), now: 0)
        c.zoom(20, towardCursor: SIMD3<Float>(10, 0, 0))   // zoom IN toward the cursor's world point (10,0,0)
        XCTAssertGreaterThan(c.target.x, 0.001, "zoom-toward-cursor pulls the orbit target toward the cursor point (XZ)")
        for _ in 0..<50 { c.advanceAnimations(now: 1.0) }
        XCTAssertEqual(c.target.z, 0, accuracy: 1e-3, "the glide was cancelled (target shift would fight it) — target.z never eased toward the 9 goal")
    }

    func testGoHomeRestoresSavedFraming() {
        let c = Camera()
        c.target = SIMD3<Float>(1, 2, 3); c.distance = 20; c.azimuth = 1.0; c.elevation = 0.3
        c.saveHome()
        c.orbit(dx: 5, dy: 5); c.zoom(30); c.pan(dx: 7, dy: -4)   // wander off
        for _ in 0..<200 { c.advanceAnimations(now: 0) }          // let the eased zoom actually settle `distance`
        XCTAssertNotEqual(c.distance, 20, accuracy: 0.001, "precondition: we actually moved")
        c.goHome()
        XCTAssertEqual(c.target, SIMD3<Float>(1, 2, 3))
        XCTAssertEqual(c.distance, 20, accuracy: 1e-5)
        XCTAssertEqual(c.azimuth, 1.0, accuracy: 1e-5)
        XCTAssertEqual(c.elevation, 0.3, accuracy: 1e-5)
    }

    func testFrameDistanceCurve() {
        XCTAssertEqual(Camera.frameDistance(forExtent: 1), 18, accuracy: 1e-5, "tiny repo floored to 18 so the strata still show")
        XCTAssertEqual(Camera.frameDistance(forExtent: 20), 46, accuracy: 1e-5, "mid-range tracks extent × 1.7 + the fixed strata headroom")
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
        // a plain zoom (no cursor) changes the eased distance only → it leaves a glide running (you can zoom
        // while a focus-glide eases in). Only zoom-TOWARD-cursor cancels it (covered above).
        let zoomed = Camera(); zoomed.target = .zero
        zoomed.glideTarget(to: SIMD3<Float>(5, 0, 0), now: 0)
        zoomed.zoom(10)
        XCTAssertTrue(zoomed.advanceAnimations(now: 0.2), "a plain zoom does NOT cancel the glide")
        XCTAssertGreaterThan(zoomed.target.x, 0.001, "…the glide kept easing toward the goal")
    }

    // MARK: framerate independence — the same wall-clock span must land the ease in the same place
    // whether it renders at 30 or 120 fps (the eases are exp-decay over dt, not a fixed per-frame fraction).
    func testEasedZoomIsFramerateIndependent() {
        func settle(fps: Int, seconds: Double) -> Float {
            let c = Camera(); c.zoom(50)   // targetDistance 4.5, distance 9
            let dt = 1.0 / Double(fps)
            var t = 0.0
            while t < seconds { t += dt; c.advanceAnimations(now: t) }
            return c.distance
        }
        let slow = settle(fps: 30, seconds: 0.5)
        let fast = settle(fps: 120, seconds: 0.5)
        XCTAssertEqual(slow, fast, accuracy: 0.05, "30 fps and 120 fps reach the same distance after the same 0.5 s")
        XCTAssertLessThan(abs(slow - 4.5), 0.05, "…and both have essentially arrived")
    }

    // MARK: flick inertia
    func testFlickOrbitCoastsAndDecaysToAStop() {
        let c = Camera()
        let az0 = c.azimuth
        c.flickOrbit(SIMD2<Float>(300, 0))                    // a real flick (over the 60 pts/s gate)
        var t = 0.0
        c.advanceAnimations(now: t)
        for _ in 0..<30 { t += 1.0 / 60.0; c.advanceAnimations(now: t) }
        let azMid = c.azimuth
        XCTAssertNotEqual(azMid, az0, accuracy: 1e-4, "the flick carried the orbit after release")
        for _ in 0..<600 { t += 1.0 / 60.0; c.advanceAnimations(now: t) }
        XCTAssertFalse(c.isCoasting, "the coast damps out and STOPS (no endless crawl)")
        let azEnd = c.azimuth
        t += 1.0 / 60.0; c.advanceAnimations(now: t)
        XCTAssertEqual(c.azimuth, azEnd, accuracy: 1e-6, "…and stays stopped")
    }

    func testSlowReleaseDoesNotCoastAndInputCancelsACoast() {
        let slow = Camera()
        slow.flickOrbit(SIMD2<Float>(10, 0))                  // under the min-speed gate → deliberate drag, no coast
        XCTAssertFalse(slow.isCoasting, "a slow release doesn't coast")
        let c = Camera()
        c.flickPan(SIMD2<Float>(500, 0))
        XCTAssertTrue(c.isCoasting)
        c.orbit(dx: 1, dy: 0)                                 // any manual camera input kills the coast
        XCTAssertFalse(c.isCoasting, "manual input cancels a live coast — the user is never fought")
    }

    // MARK: fly-to (frame selection / eased home)
    func testFlyToFramesTargetAndDistanceTogether() {
        let c = Camera(); c.target = .zero; c.distance = 40; c.targetDistance = 40
        c.flyTo(target: SIMD3<Float>(10, 0, 0), distance: 8, duration: 0.4, now: 0)
        c.advanceAnimations(now: 0.2)
        XCTAssertGreaterThan(c.target.x, 0.1, "mid-flight: the target is on its way")
        XCTAssertLessThan(c.distance, 39, "…and the distance is descending WITH it (a true framing fly, not a re-pivot)")
        c.advanceAnimations(now: 0.5)
        XCTAssertEqual(c.target.x, 10, accuracy: 1e-3)
        XCTAssertEqual(c.distance, 8, accuracy: 1e-3)
        XCTAssertEqual(c.targetDistance, 8, accuracy: 1e-3, "the eased-zoom goal landed with it (no post-flight chase-back)")
    }

    func testGoHomeWithClockFliesShortWayAroundAndSnapsWithout() {
        let c = Camera()
        c.azimuth = 0.1; c.saveHome()
        c.azimuth = 2 * .pi - 0.1                              // 0.2 rad away the SHORT way, 6.08 the long way
        c.goHome(now: 0)
        c.advanceAnimations(now: 0.25)                         // mid-flight
        XCTAssertGreaterThan(c.azimuth, 2 * .pi - 0.2, "flies the short way (azimuth keeps INCREASING past 2π−0.1)")
        c.advanceAnimations(now: 0.6)
        XCTAssertEqual(Camera.wrappedAngleDelta(from: c.azimuth, to: 0.1), 0, accuracy: 1e-3, "arrives at home azimuth (mod 2π)")
    }

    func testPlainZoomTakesOverOnlyTheDistanceComponentOfAFlight() {
        let c = Camera(); c.target = .zero; c.distance = 40; c.targetDistance = 40
        c.flyTo(target: SIMD3<Float>(10, 0, 0), distance: 8, duration: 0.4, now: 0)
        c.zoom(10)                                             // wheel mid-flight
        c.advanceAnimations(now: 0.2)
        XCTAssertGreaterThan(c.target.x, 0.1, "the target glide keeps easing")
        c.advanceAnimations(now: 0.5)
        XCTAssertEqual(c.target.x, 10, accuracy: 1e-3)
        XCTAssertNotEqual(c.distance, 8, accuracy: 0.5, "the wheel owns the distance now — the flight's 8 was dropped")
    }

    func testFitDistanceCurve() {
        XCTAssertEqual(Camera.fitDistance(forHalfExtent: 0.5), 6, accuracy: 1e-5, "a single glyph flies in to the close floor")
        XCTAssertEqual(Camera.fitDistance(forHalfExtent: 10), 30, accuracy: 1e-5, "mid-range tracks extent × 3")
        XCTAssertEqual(Camera.fitDistance(forHalfExtent: 100_000), Camera.maxDistance, accuracy: 1e-3, "huge selection capped")
    }

    func testEyeFollowsSphericalConvention() {
        let c = Camera(); c.target = .zero; c.distance = 10; c.elevation = 0
        c.azimuth = 0
        XCTAssertEqual(simd_distance(c.eye, SIMD3<Float>(0, 0, 10)), 0, accuracy: 1e-4, "azimuth 0, elevation 0 → eye on +Z")
        c.azimuth = .pi / 2
        XCTAssertEqual(simd_distance(c.eye, SIMD3<Float>(10, 0, 0)), 0, accuracy: 1e-4, "azimuth π/2 → eye on +X")
    }
}
