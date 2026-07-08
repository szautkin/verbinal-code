import XCTest
@testable import VerbinalCode

/// Pins the PlateFootprint membership contract after the disc→ellipse change (sweep finding [1]).
/// The ellipse must (a) still behave exactly like the old inscribed CIRCLE for square plates,
/// (b) INCLUDE a rect plate's long-axis end files (the detach bug), and (c) still EXCLUDE the
/// corners (the anti-neighbour-grab guard the disc was introduced for).
final class PlateFootprintEllipseTests: XCTestCase {

    /// Square plate: the ellipse degenerates to the old circle — a point at the mid-edge is on the
    /// boundary (inside), a corner is outside.
    func testSquarePlateMatchesCircle() {
        let f = PlateFootprint(rect: Rect(x: -10, z: -10, w: 20, d: 20))   // padded footprint is square
        let cx: Float = 0, cz: Float = 0
        // Mid-edge (on the inscribed circle) → inside.
        XCTAssertTrue(f.contains(f.bounds.maxX, cz), "mid-edge +x is inside a square footprint")
        XCTAssertTrue(f.contains(cx, f.bounds.maxZ), "mid-edge +z is inside")
        // Corner → outside (distance = r·√2).
        XCTAssertFalse(f.contains(f.bounds.maxX, f.bounds.maxZ), "a square plate's corner is NOT owned")
    }

    /// Rect plate elongated in X: the OLD circle (radius = min-side/2) excluded the long-axis ends;
    /// the ellipse includes them. The corners stay excluded.
    func testRectPlateIncludesEndsExcludesCorners() {
        // Padded footprint: 40 wide (x), 12 deep (z). Old circle radius = 6 (min/2), so any point with
        // |dx| > 6 on the centre line was wrongly excluded.
        let f = PlateFootprint(rect: Rect(x: -20, z: -6, w: 40, d: 12))
        let midEast: Float = 14   // well past the old radius 6, still inside the padded rect (maxX 20)
        XCTAssertTrue(f.contains(midEast, 0),
                      "a long-axis end file (|dx|=14 > old radius 6) must ride the plate now")
        XCTAssertTrue(f.contains(f.bounds.maxX - 0.1, 0), "the far end of the long axis is owned")
        // A corner of the padded rect pokes diagonally into a neighbour's gap → must stay EXCLUDED.
        XCTAssertFalse(f.contains(f.bounds.maxX, f.bounds.maxZ),
                       "the rect corner must NOT be owned (anti-neighbour-grab)")
        XCTAssertFalse(f.contains(f.bounds.minX, f.bounds.maxZ), "the opposite corner too")
    }

    /// The ellipse is a SUPERSET of the old inscribed circle (never drops a glyph the disc owned).
    func testEllipseSupersetsOldCircle() {
        let f = PlateFootprint(rect: Rect(x: -20, z: -6, w: 40, d: 12))
        let cx = (f.bounds.minX + f.bounds.maxX) * 0.5, cz = (f.bounds.minZ + f.bounds.maxZ) * 0.5
        let r = min(f.bounds.maxX - f.bounds.minX, f.bounds.maxZ - f.bounds.minZ) * 0.5   // old circle radius
        for deg in stride(from: 0, to: 360, by: 15) {
            let a = Float(deg) * .pi / 180
            let x = cx + r * 0.999 * cos(a), z = cz + r * 0.999 * sin(a)   // just inside the old circle
            XCTAssertTrue(f.contains(x, z), "every point the old disc owned is still owned (deg=\(deg))")
        }
    }
}
