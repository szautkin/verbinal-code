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
}
