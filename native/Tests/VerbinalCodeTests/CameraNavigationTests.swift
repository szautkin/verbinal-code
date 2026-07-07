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
        var t = 0.0
        for _ in 0..<80 { t += 1.0 / 60; c.advanceAnimations(now: t) }   // the anchored shift rides the eased frames
        XCTAssertGreaterThan(c.target.x, 0.001, "zoom-toward-cursor pulls the orbit target toward the cursor point (XZ)")
        XCTAssertEqual(c.target.z, 0, accuracy: 1e-3, "the glide was cancelled (target shift would fight it) — target.z never eased toward the 9 goal")
    }

    /// The heart of the smarter zoom: the world point under the cursor stays EXACTLY under the cursor
    /// through the whole eased dive — so aiming at a lone far island and scrolling always reaches it (the
    /// old damped half-step let it drift away and the zoom bottomed out over empty sea).
    func testZoomTowardCursorLocksThePointThroughTheEase() {
        let c = Camera(); c.isOrthographic = true
        c.target = SIMD3<Float>(0, 0, 0); c.distance = 60; c.targetDistance = 60
        c.azimuth = 0.7; c.elevation = 0.5
        let island = SIMD3<Float>(25, 0, -18)                 // a lone island far from the view centre
        let before = ndc(c, island)
        var t = 0.0
        for _ in 0..<10 {                                     // ten wheel notches, eased frames in between
            c.zoom(20, towardCursor: island)
            for _ in 0..<12 { t += 1.0 / 60; c.advanceAnimations(now: t) }
        }
        for _ in 0..<120 { t += 1.0 / 60; c.advanceAnimations(now: t) }   // settle fully
        XCTAssertEqual(ndc(c, island).x, before.x, accuracy: 2e-3, "the point under the cursor never drifts (X)")
        XCTAssertLessThan(c.distance, 8, "…while the camera actually dives")
        // The island stays under the CURSOR (off-centre), so the target lands beside it scaled by the
        // dive ratio: |target−island| ≤ initialOffset · d_final/d_initial (~3.3 here) — i.e. the island
        // fills the final view instead of sliding out of it.
        XCTAssertEqual(simd_length(SIMD2<Float>(c.target.x - island.x, c.target.z - island.z)), 0, accuracy: 4,
                       "the dive converges onto the island's neighbourhood, never drifts off it")
    }

    // MARK: navigation history — B returns from any programmatic jump

    func testFlightPushesHistoryAndGoBackReturns() {
        let c = Camera(); c.target = SIMD3<Float>(1, 0.6, 2); c.distance = 30; c.targetDistance = 30
        c.azimuth = 0.7; c.elevation = 0.5
        let home = (c.target, c.distance, c.azimuth, c.elevation)
        c.flyTo(target: SIMD3<Float>(40, 0.6, -20), distance: 8, now: 0)      // an island click / F-frame
        var t = 0.0
        for _ in 0..<60 { t += 1.0 / 60; c.advanceAnimations(now: t) }
        XCTAssertEqual(c.target.x, 40, accuracy: 0.1, "flew to the island")
        XCTAssertTrue(c.goBack(now: t), "history recorded the pose the flight left")
        for _ in 0..<60 { t += 1.0 / 60; c.advanceAnimations(now: t) }
        XCTAssertEqual(simd_distance(c.target, home.0), 0, accuracy: 0.1, "B returns to where the user was")
        XCTAssertEqual(c.distance, home.1, accuracy: 0.1)
        XCTAssertFalse(c.goBack(now: t), "the back-flight itself pushed nothing — no ping-pong loop")
    }

    func testMinimapJumpRecordsHistoryButAScrubDoesNot() {
        let c = Camera(); c.target = .zero; c.distance = 30
        c.setTargetXZ(x: 50, z: -30)                          // a minimap TELEPORT — far → recorded
        XCTAssertTrue(c.goBack(now: 0), "a minimap jump is a navigation event")
        var t = 0.0
        for _ in 0..<60 { t += 1.0 / 60; c.advanceAnimations(now: t) }
        XCTAssertEqual(simd_length(c.target), 0, accuracy: 0.1, "back at the origin")
        c.setTargetXZ(x: 1, z: 1)                             // a scrub's tiny step — not history spam
        XCTAssertFalse(c.goBack(now: t))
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

    // MARK: the load-time frustum fit — corner-exact, both projections

    /// Every AABB corner must land inside the fitted frame (|ndc| ≤ margin, with slack for fp error) —
    /// AND some corner must land NEAR the frame edge (the fit is tight, not just safe). Containment alone
    /// let a 2× over-frame pass silently; tightness is what makes this the first-load contract: the affine
    /// curve failed containment for a spread archipelago (the near island rendered cut off on flask).
    private func assertCornersFit(_ c: Camera, box: (min: SIMD3<Float>, max: SIMD3<Float>),
                                  aspect: Float, margin: Float, _ label: String) {
        c.sceneRadius = 400   // clip range wide open — this test is about x/y framing, not depth
        let vp = c.viewProjection(aspect: aspect)
        var maxNDC: Float = 0
        for cx in [box.min.x, box.max.x] {
            for cy in [box.min.y, box.max.y] {
                for cz in [box.min.z, box.max.z] {
                    let h = vp * SIMD4<Float>(cx, cy, cz, 1)
                    XCTAssertGreaterThan(h.w, 0, "\(label): corner behind the eye")
                    XCTAssertLessThanOrEqual(abs(h.x / h.w), margin + 0.02, "\(label): corner x escapes the frame")
                    XCTAssertLessThanOrEqual(abs(h.y / h.w), margin + 0.02, "\(label): corner y escapes the frame")
                    maxNDC = max(maxNDC, abs(h.x / h.w), abs(h.y / h.w))
                }
            }
        }
        XCTAssertGreaterThan(maxNDC, margin - 0.12, "\(label): no corner near the edge — the fit over-framed")
    }

    func testFitDistanceFramesEveryCornerPerspective() {
        // A wide, off-centre archipelago with sky beacons (y up to 13) and an underground shelf (y −4) —
        // the flask-shaped case, exaggerated. Default load pose (az 0.7, el 0.5), landscape-ish aspect.
        let c = Camera(); c.isOrthographic = false
        c.azimuth = 0.7; c.elevation = 0.5
        let box = (min: SIMD3<Float>(-40, -4, -22), max: SIMD3<Float>(55, 13, 48))
        c.target = SIMD3<Float>((box.min.x + box.max.x) / 2, 1.5, (box.min.z + box.max.z) / 2)
        let aspect: Float = 1.45
        c.distance = c.fitDistance(boxMin: box.min, boxMax: box.max, target: c.target, aspect: aspect)
        c.targetDistance = c.distance
        assertCornersFit(c, box: box, aspect: aspect, margin: 0.90, "perspective")
    }

    func testFitDistanceFramesEveryCornerOrtho() {
        let c = Camera(); c.isOrthographic = true
        c.azimuth = 0; c.elevation = .pi / 2 - 0.05   // the top-down drafting view
        let box = (min: SIMD3<Float>(-30, 0, -18), max: SIMD3<Float>(26, 6, 35))
        c.target = SIMD3<Float>((box.min.x + box.max.x) / 2, 1.5, (box.min.z + box.max.z) / 2)
        let aspect: Float = 1.6
        c.distance = c.fitDistance(boxMin: box.min, boxMax: box.max, target: c.target, aspect: aspect)
        assertCornersFit(c, box: box, aspect: aspect, margin: 0.90, "ortho")
    }

    /// `fitPose` (the production framing) balances the projected verticals: the topmost and bottommost
    /// corners land symmetrically instead of the content sitting low under a band of empty sky — while
    /// still containing every corner and staying tight.
    func testFitPoseBalancesVerticalsAndStillFits() {
        let c = Camera(); c.isOrthographic = false
        c.azimuth = 0.7; c.elevation = 0.5
        let box = (min: SIMD3<Float>(-40, -4, -22), max: SIMD3<Float>(55, 13, 48))
        let centre = SIMD3<Float>((box.min.x + box.max.x) / 2, 1.5, (box.min.z + box.max.z) / 2)
        let aspect: Float = 1.45
        let pose = c.fitPose(boxMin: box.min, boxMax: box.max, around: centre, aspect: aspect)
        c.target = pose.target; c.distance = pose.distance; c.targetDistance = pose.distance
        assertCornersFit(c, box: box, aspect: aspect, margin: 0.90, "fitPose")
        // Balance: the extreme projected y's are symmetric to within a few percent of the frame.
        c.sceneRadius = 400
        let vp = c.viewProjection(aspect: aspect)
        var lo = Float.greatestFiniteMagnitude, hi = -Float.greatestFiniteMagnitude
        for cx in [box.min.x, box.max.x] {
            for cy in [box.min.y, box.max.y] {
                for cz in [box.min.z, box.max.z] {
                    let h = vp * SIMD4<Float>(cx, cy, cz, 1)
                    lo = min(lo, h.y / h.w); hi = max(hi, h.y / h.w)
                }
            }
        }
        XCTAssertLessThan(abs(hi + lo), 0.06, "top and bottom extremes are symmetric (was ~a third of a frame of sky)")
    }

    func testFitDistanceFloorsAndCaps() {
        let c = Camera(); c.isOrthographic = false
        c.azimuth = 0.7; c.elevation = 0.5
        XCTAssertEqual(c.fitDistance(boxMin: SIMD3<Float>(-0.5, 0, -0.5), boxMax: SIMD3<Float>(0.5, 1, 0.5),
                                     target: SIMD3<Float>(0, 0.5, 0), aspect: 1.5),
                       18, "a tiny world still frames from the strata-visible floor")
        XCTAssertEqual(c.fitDistance(boxMin: SIMD3<Float>(repeating: -5000), boxMax: SIMD3<Float>(repeating: 5000),
                                     target: .zero, aspect: 1.5),
                       Camera.maxDistance, "a huge world is capped at the zoom-out clamp")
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

    // MARK: pivot orbit — rotate around the spot the user GRABBED (zoom-toward-cursor parks it off-centre)

    /// Where a world point lands on screen (NDC) — the invariant the pivot orbit must preserve.
    private func ndc(_ c: Camera, _ w: SIMD3<Float>, aspect: Float = 1.7) -> SIMD2<Float> {
        let h = c.viewProjection(aspect: aspect) * SIMD4<Float>(w, 1)
        return SIMD2<Float>(h.x / h.w, h.y / h.w)
    }

    /// The heart of the feature: through an arbitrary combined yaw+tilt drag, the grabbed ground point
    /// keeps its EXACT screen position (so the slab you dove into never sweeps out of the viewport),
    /// while zoom stays untouched — in both projections.
    func testPivotOrbitKeepsTheGrabbedPointFixedOnScreen() {
        for ortho in [true, false] {
            let c = Camera(); c.isOrthographic = ortho
            c.target = SIMD3<Float>(3, 0.6, -2); c.distance = 8; c.targetDistance = 8
            c.azimuth = 0.7; c.elevation = 0.5
            let pivot = SIMD3<Float>(9, 0, -6)               // a corner slab, off screen-centre
            let before = ndc(c, pivot)
            c.beginOrbit(pivot: pivot)
            c.orbit(dx: 37, dy: -21)                          // one big diagonal drag…
            c.orbit(dx: -12, dy: 8)                           // …then a correction, same grab
            let after = ndc(c, pivot)
            XCTAssertEqual(simd_distance(before, after), 0, accuracy: 2e-3,
                           "the grabbed point must not move on screen (ortho=\(ortho))")
            XCTAssertEqual(c.distance, 8, accuracy: 1e-4, "orbit never zooms")
        }
    }

    /// A full 360° yaw drag about the pivot returns the whole pose (target and angles) to the start.
    func testPivotOrbitFull360ReturnsThePose() {
        let c = Camera(); c.target = SIMD3<Float>(3, 0.6, -2); c.distance = 8
        c.azimuth = 0.7; c.elevation = 0.5
        let pivot = SIMD3<Float>(6, 0, -4)
        c.beginOrbit(pivot: pivot)
        let t0 = c.target
        let steps = 72                                        // 5°/step, dx = daz/-0.01
        for _ in 0..<steps { c.orbit(dx: -(2 * .pi / Float(steps)) / 0.01, dy: 0) }
        XCTAssertEqual(simd_distance(c.target, t0), 0, accuracy: 1e-2, "360° brings the target home")
        XCTAssertEqual(Camera.wrappedAngleDelta(from: c.azimuth, to: 0.7), 0, accuracy: 1e-3)
    }

    /// No pivot (sky press) and a pivot at the target both reduce to the classic screen-centre orbit —
    /// the target must not move. A pivot beyond the frameable neighbourhood is rejected the same way.
    func testPivotFallbacksKeepClassicOrbit() {
        let c = Camera(); c.target = SIMD3<Float>(1, 0.6, 1); c.distance = 8
        let t0 = c.target
        c.beginOrbit(pivot: nil)
        c.orbit(dx: 30, dy: 10)
        XCTAssertEqual(c.target, t0, "no pivot → classic orbit, target fixed")
        c.beginOrbit(pivot: t0)                               // grabbed the screen centre itself
        c.orbit(dx: 30, dy: 10)
        XCTAssertEqual(c.target, t0, "pivot at target → classic orbit")
        c.beginOrbit(pivot: SIMD3<Float>(500, 0, 500))        // a shallow ray hit half a map away
        c.orbit(dx: 30, dy: 10)
        XCTAssertEqual(c.target, t0, "an absurdly far pivot is rejected (would whip the camera)")
        // …but an EXPLICIT pivot (⌃-drag "inspect this island") is honoured however far away it is.
        c.beginOrbit(pivot: SIMD3<Float>(500, 0, 500), force: true)
        c.orbit(dx: 30, dy: 10)
        XCTAssertNotEqual(c.target, t0, "a forced pivot orbits the far island (the ⌃-drag inspect intent)")
    }

    /// Elevation clamping still holds under a pivot, and the pivot survives into the flick coast so a
    /// released spin keeps revolving around the same spot.
    func testPivotOrbitClampsElevationAndCoastKeepsThePivot() {
        let c = Camera(); c.target = SIMD3<Float>(3, 0.6, -2); c.distance = 8; c.targetDistance = 8
        c.azimuth = 0.7; c.elevation = 0.5
        let pivot = SIMD3<Float>(6, 0, -4)
        c.beginOrbit(pivot: pivot)
        c.orbit(dx: 0, dy: 4000)                              // slam the tilt into the top clamp
        XCTAssertEqual(c.elevation, .pi / 2 - 0.05, accuracy: 1e-4)
        let before = ndc(c, pivot)
        c.flickOrbit(SIMD2<Float>(300, 0))                    // release with sideways momentum
        var now = 10.0
        _ = c.advanceAnimations(now: now)
        for _ in 0..<60 { now += 1.0 / 60; _ = c.advanceAnimations(now: now) }
        XCTAssertEqual(simd_distance(before, ndc(c, pivot)), 0, accuracy: 2e-3,
                       "the coast revolves around the same grabbed spot")
    }
}
