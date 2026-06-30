import XCTest
@testable import VerbinalCode

/// The press-gesture DISPATCH — which gesture a mouse-down arms — extracted from `BoardMTKView.mouseDown` into
/// a pure function so its precedence is testable (this is exactly where the file-drag bug hid: the arm silently
/// never fired). Locks the full RTS ladder (first match wins):
///   resize-slab ▸ plate transform (move-mode) ▸ ⌥ ORBIT ▸ ⇧/⌘ additive-marquee ▸ move-slab ▸ file-drag ▸ MARQUEE.
/// The defining RTS change: a PLAIN left-drag box-selects (marquee); the camera orbit lives on ⌥-drag.
final class GestureDispatchTests: XCTestCase {
    private typealias Intent = BoardMTKView.PressIntent
    private func intent(resize: Bool = false, move: Bool = false, rotate: Bool = false,
                        activeGroup: Bool = false, slabCenter: Bool = false,
                        shift: Bool = false, option: Bool = false,
                        onSlabPlate: Bool = false, hitSelected: Bool = false) -> Intent {
        BoardMTKView.pressIntent(resizeMode: resize, moveMode: move, rotateMode: rotate,
                                 hasActiveGroup: activeGroup, hasSlabCenter: slabCenter,
                                 shift: shift, option: option, onSlabPlate: onSlabPlate, hitSelected: hitSelected)
    }

    func testPlainDragIsMarquee() {
        XCTAssertEqual(intent(), .marquee, "a plain left-drag on empty space box-selects (the RTS default)")
        XCTAssertEqual(intent(hitSelected: false), .marquee, "a plain drag on an UNSELECTED glyph also box-selects")
    }

    func testOptionDragOrbitsTheCamera() {
        XCTAssertEqual(intent(option: true), .orbit, "⌥-drag is the camera orbit (off the plain drag)")
        XCTAssertEqual(intent(option: true, onSlabPlate: true), .orbit, "⌥ wins over move-slab — ⌥ is always the camera")
        XCTAssertEqual(intent(option: true, hitSelected: true), .orbit, "⌥ wins over file-drag too")
        XCTAssertEqual(intent(shift: true, option: true), .orbit, "⌥ even wins over ⇧-marquee")
    }

    func testMoveSlabFromSlabPlate() {
        XCTAssertEqual(intent(onSlabPlate: true), .moveSlab, "a plain drag on an island's plate relocates it")
        XCTAssertEqual(intent(onSlabPlate: true, hitSelected: true), .moveSlab, "the plate WINS over file-drag")
        XCTAssertEqual(intent(shift: true, onSlabPlate: true), .marquee, "⇧ adds to the box-select — wins over move-slab")
        XCTAssertEqual(intent(move: true, activeGroup: true, onSlabPlate: true), .movePlate, "explicit move-mode wins")
        XCTAssertEqual(intent(onSlabPlate: false, hitSelected: true), .fileDrag, "a selected GLYPH (not a plate) → file-drag")
    }

    func testFileDragOnlyOnSelectedGlyphPlainPress() {
        XCTAssertEqual(intent(hitSelected: true), .fileDrag, "grab an already-selected glyph → direct file-move")
        XCTAssertEqual(intent(shift: true, hitSelected: true), .marquee, "⇧ extends the selection — wins over file-drag")
    }

    func testAdditiveMarqueeOnShift() {
        XCTAssertEqual(intent(shift: true), .marquee, "⇧-drag is an ADDITIVE box-select")
    }

    func testPlateTransformRequiresActiveGroup() {
        XCTAssertEqual(intent(move: true, activeGroup: false), .marquee, "move mode with no active plate → plain marquee")
        XCTAssertEqual(intent(rotate: true, activeGroup: false), .marquee, "rotate mode with no active plate → plain marquee")
        XCTAssertEqual(intent(move: true, activeGroup: true), .movePlate)
        XCTAssertEqual(intent(rotate: true, activeGroup: true), .tumblePlate, "rotate mode always tumbles")
        XCTAssertEqual(intent(move: true, activeGroup: true, option: true), .tumblePlate, "⌥ in move mode tumbles the plate")
    }

    func testResizeSlabHasHighestPrecedence() {
        XCTAssertEqual(intent(resize: true, activeGroup: true, slabCenter: true), .resizeSlab)
        // …but needs BOTH an active group AND a slab centre, else it's not a slab edge-drag (falls to plain marquee):
        XCTAssertEqual(intent(resize: true, activeGroup: true, slabCenter: false), .marquee)
        XCTAssertEqual(intent(resize: true, activeGroup: false, slabCenter: true), .marquee)
        // …and when armed it beats every other mode + modifier:
        XCTAssertEqual(intent(resize: true, move: true, rotate: true, activeGroup: true, slabCenter: true,
                              shift: true, option: true, hitSelected: true), .resizeSlab)
    }

    func testPlateTransformBeatsMarqueeAndFileDrag() {
        XCTAssertEqual(intent(move: true, activeGroup: true, shift: true), .movePlate, "plate move wins over ⇧-marquee")
        XCTAssertEqual(intent(move: true, activeGroup: true, hitSelected: true), .movePlate, "…and over file-drag")
        XCTAssertEqual(intent(rotate: true, activeGroup: true, shift: true, hitSelected: true), .tumblePlate)
    }
}
