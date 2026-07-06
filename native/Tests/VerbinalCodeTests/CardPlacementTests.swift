import XCTest
import CoreGraphics
@testable import VerbinalCode

/// The pure card-placement solver: cards must sit fully inside the viewport, OFF the shape they
/// annotate, and — the "not a smart positioning" report — OFF the islands and the chrome (toolbar
/// strip, minimap): the card lands over open sea beside the shape, with hysteresis so it doesn't hop
/// slots as the camera drifts.
final class CardPlacementTests: XCTestCase {
    private let card = CGSize(width: 260, height: 420)
    private let viewport = CGSize(width: 1200, height: 900)

    private func rect(_ center: CGPoint, _ size: CGSize? = nil) -> CGRect {
        let s = size ?? card
        return CGRect(x: center.x - s.width / 2, y: center.y - s.height / 2, width: s.width, height: s.height)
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
        let c = CardPlacement.best(anchor: anchor, card: card, viewport: viewport).center
        XCTAssertEqual(c, CGPoint(x: 600, y: 464), "slot 0 (above): x=anchor.x, y=anchor.y-(gap+hh)=700-236")
        XCTAssertFalse(rect(c).contains(anchor), "the card never covers the shape it annotates")
        assertOnScreen(c)
    }

    func testFlipsBelowWhenTheAnchorIsNearTheTop() {
        let anchor = CGPoint(x: 600, y: 60)
        let c = CardPlacement.best(anchor: anchor, card: card, viewport: viewport).center
        XCTAssertEqual(c, CGPoint(x: 600, y: 296), "above (slot 0) would cover the anchor → slot 1 below wins: y=anchor.y+(gap+hh)=60+236")
        XCTAssertFalse(rect(c).contains(anchor))
        assertOnScreen(c)
    }

    /// The exact reported scene: the file sits on an island in the CENTRE-RIGHT, the toolbar strip runs
    /// across the top, and a vast empty sea lies to the LEFT. Above would cover both the toolbar and the
    /// island — the solver must put the card into the open sea instead.
    func testAvoidsIslandAndToolbarPicksOpenSea() {
        let anchor = CGPoint(x: 800, y: 500)
        let island = CGRect(x: 550, y: 330, width: 560, height: 480)   // the anchor's island footprint
        let toolbar = CGRect(x: 0, y: 0, width: viewport.width, height: 130)
        let (c, _) = CardPlacement.best(anchor: anchor, card: card, viewport: viewport,
                                        avoid: [toolbar, island])
        let r = rect(c)
        XCTAssertFalse(r.contains(anchor))
        XCTAssertLessThan(r.intersection(island).width * r.intersection(island).height, 2000,
                          "the card stays off the island (tiny slivers at most)")
        XCTAssertTrue(r.intersection(toolbar).isNull || r.intersection(toolbar).height < 2,
                      "…and never slides under the toolbar strip")
        XCTAssertEqual(c, CGPoint(x: 140, y: 500), "ring-1 slots all cover the anchor or overlap the island; the left-edge slot 8 (x=hw+margin=140, y=anchor.y) is the unique minimum at score 320")
        assertOnScreen(c)
    }

    /// Hysteresis: once a slot is chosen, a marginally-better rival doesn't steal it (no flapping while
    /// the camera drifts) — but a decisively better one does.
    func testStickySlotHoldsUntilDecisivelyBeaten() {
        let anchor = CGPoint(x: 600, y: 450)
        let (_, slot) = CardPlacement.best(anchor: anchor, card: card, viewport: viewport)
        // A small annoyance overlapping the held slot only slightly — the slot holds.
        let slightNuisance = CGRect(x: 500, y: 100, width: 80, height: 60)
        let held = CardPlacement.best(anchor: anchor, card: card, viewport: viewport,
                                      avoid: [slightNuisance], preferSlot: slot)
        XCTAssertEqual(held.slot, slot, "a marginal rival doesn't steal the slot (no flapping)")
        // A huge blocker fully covering the held slot — the card moves.
        let blocker = CGRect(x: 300, y: 0, width: 600, height: 460)
        let moved = CardPlacement.best(anchor: anchor, card: card, viewport: viewport,
                                       avoid: [blocker], preferSlot: slot)
        XCTAssertNotEqual(moved.slot, slot, "a decisive blocker evicts the held slot")
    }

    func testEdgeAnchorsClampFullyOnScreen() {
        for anchor in [CGPoint(x: 8, y: 8), CGPoint(x: 1192, y: 8),
                       CGPoint(x: 8, y: 892), CGPoint(x: 1192, y: 892), CGPoint(x: 600, y: 450)] {
            assertOnScreen(CardPlacement.best(anchor: anchor, card: card, viewport: viewport).center)
        }
    }

    func testHugeCardInTinyViewportStillReturnsSomethingSane() {
        let tiny = CGSize(width: 300, height: 300)
        let c = CardPlacement.best(anchor: CGPoint(x: 150, y: 150), card: card, viewport: tiny).center
        XCTAssertTrue(c.x.isFinite && c.y.isFinite, "degenerate input never NaNs")
    }
}
