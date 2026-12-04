import XCTest
import simd
@testable import VerbinalCode

/// CF-02: a hop reads as movement from → to — an arc over the buildings, beads travelling it in the data's direction,
/// and still markers when the person asked for less motion.
final class FlowPathsTests: XCTestCase {
    private let a = SIMD3<Float>(0, 1, 0), b = SIMD3<Float>(20, 2, 0)

    func testTheArcRunsFromToAndClearsWhatIsBetween() {
        let arc = FlowPaths.arc(from: a, to: b)
        XCTAssertEqual(arc.first, a); XCTAssertEqual(arc.last, b)
        XCTAssertGreaterThan(arc.map(\.y).max()!, max(a.y, b.y) + 1.5, "lifted over the gap")
    }

    func testBeadsTravelTowardTheTarget() {
        let hop = FlowHopPath(points: FlowPaths.arc(from: a, to: b), color: SIMD3(0, 1, 0), label: "CodeGraph")
        let now = FlowPaths.beads([hop], time: 0.10, reduceMotion: false)
        let later = FlowPaths.beads([hop], time: 0.30, reduceMotion: false)
        XCTAssertEqual(now.count, FlowPaths.beadsPerHop)
        XCTAssertGreaterThan(later[0].a.x, now[0].a.x, "a bead moves from → to (x grows toward b)")
        XCTAssertGreaterThan(now[0].b.x, now[0].a.x, "each bead points the way")
    }

    func testReduceMotionHoldsTheBeadsStill() {
        let hop = FlowHopPath(points: FlowPaths.arc(from: a, to: b), color: .one, label: nil)
        let x = FlowPaths.beads([hop], time: 0.1, reduceMotion: true).map(\.a)
        let y = FlowPaths.beads([hop], time: 7.3, reduceMotion: true).map(\.a)
        XCTAssertEqual(x, y, "no movement")
        XCTAssertEqual(x.count, 2, "markers at half and four-fifths still show the direction")
    }

    /// B4 (QA2-04): a step framed by its box shows both ends of each hop, the top of its arc and the name above it.
    func testAStepsFrameHoldsItsHopsArcsAndNames() {
        let model = (min: SIMD3<Float>(-30, 0, -4), max: SIMD3<Float>(-22, 3, 4))
        let view = (min: SIMD3<Float>(22, 0, -4), max: SIMD3<Float>(30, 6, 4))
        let b = FlowPaths.stepBox(parts: [model], hops: [(from: model, to: view)])!
        let arc = FlowPaths.arc(from: SIMD3(-26, 3, 0), to: SIMD3(26, 6, 0))
        let apex = arc.max { $0.y < $1.y }!
        XCTAssertGreaterThanOrEqual(b.max.y, apex.y + FlowPaths.labelRoom - 0.001, "room for the hop's name above the arc")
        XCTAssertLessThanOrEqual(b.min.x, -30); XCTAssertGreaterThanOrEqual(b.max.x, 30, "both ends")

        let cam = Camera(); cam.elevation = 0.7; cam.azimuth = 0.3
        let aspect: Float = 1.45
        let pose = cam.elementFramePose(boxMin: b.min, boxMax: b.max, aspect: aspect)
        cam.target = pose.target; cam.distance = pose.distance
        let vp = cam.viewProjection(aspect: aspect)
        for p in arc + [apex + SIMD3(0, FlowPaths.labelRoom, 0), SIMD3(-30, 0, 0), SIMD3(30, 6, 0)] {
            let c = vp * SIMD4<Float>(p, 1)
            XCTAssertLessThanOrEqual(abs(c.x / c.w), 1, "on screen: \(p)")
            XCTAssertLessThanOrEqual(abs(c.y / c.w), 1, "on screen: \(p)")
        }
        XCTAssertNil(FlowPaths.stepBox(parts: [], hops: []))
    }
}

