import XCTest
import CoreGraphics
@testable import VerbinalCode

/// The pure card-placement solver: cards must sit fully inside the viewport and OFF the shape they
/// annotate (the report: "the popover overlaps the items and the file").
final class CardPlacementTests: XCTestCase {
    private let card = CGSize(width: 260, height: 420)
    private let viewport = CGSize(width: 1200, height: 900)

    private func rect(_ center: CGPoint) -> CGRect {
        CGRect(x: center.x - card.width / 2, y: center.y - card.height / 2, width: card.width, height: card.height)
    }
    private func assertOnScreen(_ center: CGPoint, file: StaticString = #filePath, line: UInt = #line) {
        let r = rect(center)
        XCTAssertGreaterThanOrEqual(r.minX, 0, file: file, line: line)
        XCTAssertGreaterThanOrEqual(r.minY, 0, file: file, line: line)
        XCTAssertLessThanOrEqual(r.maxX, viewport.width, file: file, line: line)
        XCTAssertLessThanOrEqual(r.maxY, viewport.height, file: file, line: line)
    }

    func testPrefersAboveAndNeverCoversTheAnchor() {
        let anchor = CGPoint(x: 600, y: 700)
        let c = CardPlacement.best(anchor: anchor, card: card, viewport: viewport)
        XCTAssertLessThan(c.y, anchor.y, "with room, the card sits ABOVE the anchor (a callout)")
        XCTAssertFalse(rect(c).contains(anchor), "the card never covers the shape it annotates")
        assertOnScreen(c)
    }

    func testFlipsBelowWhenTheAnchorIsNearTheTop() {
        let anchor = CGPoint(x: 600, y: 60)                    // the shape is at the top of the viewport
        let c = CardPlacement.best(anchor: anchor, card: card, viewport: viewport)
        XCTAssertGreaterThan(c.y, anchor.y, "no room above → the card flips BELOW")
        XCTAssertFalse(rect(c).contains(anchor))
        assertOnScreen(c)
    }

    func testGoesBesideWhenNeitherAboveNorBelowFits() {
        let tall = CGSize(width: 260, height: 860)             // a card nearly as tall as the viewport
        let anchor = CGPoint(x: 300, y: 450)
        let c = CardPlacement.best(anchor: anchor, card: tall, viewport: viewport)
        XCTAssertGreaterThan(abs(c.x - anchor.x), tall.width / 2, "vertical slots covered the anchor → beside it")
        let r = CGRect(x: c.x - tall.width / 2, y: c.y - tall.height / 2, width: tall.width, height: tall.height)
        XCTAssertFalse(r.contains(anchor))
    }

    func testEdgeAnchorsClampFullyOnScreen() {
        for anchor in [CGPoint(x: 8, y: 8), CGPoint(x: 1192, y: 8),
                       CGPoint(x: 8, y: 892), CGPoint(x: 1192, y: 892), CGPoint(x: 600, y: 450)] {
            assertOnScreen(CardPlacement.best(anchor: anchor, card: card, viewport: viewport))
        }
    }

    func testHugeCardInTinyViewportStillReturnsSomethingSane() {
        let tiny = CGSize(width: 300, height: 300)
        let c = CardPlacement.best(anchor: CGPoint(x: 150, y: 150), card: card, viewport: tiny)
        XCTAssertTrue(c.x.isFinite && c.y.isFinite, "degenerate input never NaNs")
    }
}
