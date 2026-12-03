import XCTest
import simd
@testable import VerbinalCode

/// QA-01: ambient links share a light budget — a converging fan or a sea of call arcs no longer sums to white.
final class LinkDensityTests: XCTestCase {
    private let white = SIMD3<Float>(1, 1, 1)

    func testAFanIntoOneChannelIsDimmedByItsSize() {
        let anchor = SIMD3<Float>(0, 8, 0)
        let fan = (0..<100).map { i in LineSeg(a: SIMD3<Float>(Float(i), 0, 0), b: anchor, color: white) }
        let out = LinkDensity.attenuate(fan)
        let total = out.reduce(Float(0)) { $0 + $1.color.x }
        XCTAssertLessThan(total, 15, "a hundred beams light their anchor like ~√100, not 100 (\(total))")
        XCTAssertGreaterThanOrEqual(out.map(\.color.x).min() ?? 0, LinkDensity.floor, "each beam still shows")
    }

    func testAnArcsOwnJointsAreNotAFan() {
        let pts = (0...12).map { i in SIMD3<Float>(Float(i), sin(Float(i) / 4) * 3, 0) }
        let arc = zip(pts, pts.dropFirst()).map { LineSeg(a: $0, b: $1, color: white) }
        XCTAssertEqual(LinkDensity.attenuate(arc).map(\.color), arc.map(\.color), "one arc, drawn at full strength")
    }

    func testASeaOfArcsKeepsToTheBudget() {
        let n = 20_000
        let sea = (0..<n).map { i in LineSeg(a: SIMD3<Float>(Float(i % 200), 0, Float(i / 200)),
                                             b: SIMD3<Float>(Float(i % 200) + 0.5, 1, Float(i / 200) + 0.5), color: white) }
        let out = LinkDensity.attenuate(sea)
        let k = out[0].color.x
        XCTAssertEqual(k, (Float(LinkDensity.budget) / Float(n)).squareRoot(), accuracy: 1e-4)
        XCTAssertLessThan(out.reduce(Float(0)) { $0 + $1.color.x }, Float(n) * 0.35, "total light grows like √count")
        let few = Array(sea.prefix(LinkDensity.budget))
        XCTAssertEqual(LinkDensity.attenuate(few).map(\.color), few.map(\.color), "a normal board is untouched")
    }
}
