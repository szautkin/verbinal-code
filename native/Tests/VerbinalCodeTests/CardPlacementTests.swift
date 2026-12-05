import XCTest
import CoreGraphics
@testable import VerbinalCode

/// The pure card-placement solver (QA4-04): a card sits beside what it is about — below, else above, else to a side
/// — inside the board's safe area on both axes, never on the board's chrome or the anchor, and would rather cover a
/// little of another island than cross the board on a long tether. Hysteresis keeps it from hopping.
final class CardPlacementTests: XCTestCase {
    private let card = CGSize(width: 260, height: 420)
    private let viewport = CGSize(width: 1200, height: 900)

    private func rect(_ center: CGPoint, _ size: CGSize? = nil) -> CGRect {
        let s = size ?? card
        return CGRect(x: center.x - s.width / 2, y: center.y - s.height / 2, width: s.width, height: s.height)
    }
    private func distance(_ r: CGRect, _ p: CGPoint) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
    private func assertInside(_ center: CGPoint, _ bounds: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(bounds.insetBy(dx: -0.5, dy: -0.5).contains(rect(center)), "\(rect(center)) outside \(bounds)", file: file, line: line)
    }

    func testBelowFirstAndNeverOnTheAnchor() {
        let anchor = CGPoint(x: 600, y: 300)
        let c = CardPlacement.best(anchor: anchor, card: card, viewport: viewport).center
        XCTAssertEqual(c, CGPoint(x: 600, y: 300 + 18 + 210), "below, 18 pt clear")
        XCTAssertFalse(rect(c).contains(anchor))
    }

    func testATallCardWithNoRoomBelowFlipsAbove() {
        let anchor = CGPoint(x: 600, y: 760)
        let c = CardPlacement.best(anchor: anchor, card: card, viewport: viewport).center
        XCTAssertEqual(c, CGPoint(x: 600, y: 760 - 18 - 210), "above, as close")
        XCTAssertFalse(rect(c).contains(anchor))
    }

    // QA4-04: every card of the pass-4 capture sat 12 pt under the walk-through bar.
    func testTheBoardsChromeIsNeverCovered() {
        let bar = CGRect(x: 265, y: 755, width: 624, height: 93), pills = CGRect(x: 380, y: 50, width: 440, height: 70)
        let key = CGRect(x: 900, y: 60, width: 280, height: 160)
        for anchor in [CGPoint(x: 560, y: 300), CGPoint(x: 560, y: 520), CGPoint(x: 1000, y: 260), CGPoint(x: 600, y: 140)] {
            let c = CardPlacement.best(anchor: anchor, card: card, viewport: viewport, chrome: [bar, pills, key]).center
            for ch in [bar, pills, key] { XCTAssertFalse(rect(c).intersects(ch), "at \(anchor): \(rect(c)) on \(ch)") }
            XCTAssertFalse(rect(c).contains(anchor))
        }
    }

    // QA4-04: a long thin tether across the board, because every near slot covered some island.
    func testNearBeatsCrossingTheBoard() {
        let anchor = CGPoint(x: 600, y: 450)
        let islands = (0..<8).map { i -> CGRect in   // islands all round the anchor, 220 pt away
            let a = CGFloat(i) * .pi / 4
            return CGRect(x: 600 + cos(a) * 220 - 90, y: 450 + sin(a) * 220 - 90, width: 180, height: 180)
        }
        let c = CardPlacement.best(anchor: anchor, card: card, viewport: viewport, avoid: islands).center
        XCTAssertLessThanOrEqual(distance(rect(c), anchor), 40, "beside it, covering a little of a neighbour: \(rect(c))")
    }

    func testItsOwnIslandIsAvoidedBeforeAnother() {
        let anchor = CGPoint(x: 600, y: 450)
        let own = CGRect(x: 420, y: 455, width: 360, height: 330)      // the island it is about lies below the anchor
        let other = CGRect(x: 470, y: 150, width: 260, height: 200)    // another, above
        let c = CardPlacement.best(anchor: anchor, card: card, viewport: viewport, own: own, avoid: [other]).center
        XCTAssertLessThan(c.y, anchor.y, "above, over the neighbour, rather than over its own island")
    }

    func testTheSafeAreaIsAHardLimitOnBothAxes() {
        let bounds = CGRect(x: 10, y: 60, width: 1180, height: 760)   // the board less the status column strip and the activity bar
        for anchor in [CGPoint(x: 8, y: 8), CGPoint(x: 1192, y: 8), CGPoint(x: 8, y: 892), CGPoint(x: 1192, y: 892),
                       CGPoint(x: 600, y: 450), CGPoint(x: 600, y: 840)] {
            assertInside(CardPlacement.best(anchor: anchor, card: card, viewport: viewport, bounds: bounds).center, bounds)
        }
    }

    /// Hysteresis: a marginal rival doesn't steal the slot; a decisive one does.
    func testStickySlotHoldsUntilDecisivelyBeaten() {
        let anchor = CGPoint(x: 600, y: 300)
        let first = CardPlacement.best(anchor: anchor, card: card, viewport: viewport)
        let nuisance = CGRect(x: 560, y: 600, width: 60, height: 60)   // a sliver of another island under the held slot
        let held = CardPlacement.best(anchor: anchor, card: card, viewport: viewport, avoid: [nuisance], preferSlot: first.slot)
        XCTAssertEqual(held.slot, first.slot, "no flapping")
        let blocker = CGRect(x: 380, y: 310, width: 440, height: 430)  // chrome right where it sits
        let moved = CardPlacement.best(anchor: anchor, card: card, viewport: viewport, chrome: [blocker], preferSlot: first.slot)
        XCTAssertNotEqual(moved.slot, first.slot, "a decisive blocker evicts it")
    }

    func testHugeCardInTinyViewportStillReturnsSomethingSane() {
        let tiny = CGSize(width: 300, height: 300)
        let c = CardPlacement.best(anchor: CGPoint(x: 150, y: 150), card: card, viewport: tiny).center
        XCTAssertTrue(c.x.isFinite && c.y.isFinite, "degenerate input never NaNs")
    }
}
