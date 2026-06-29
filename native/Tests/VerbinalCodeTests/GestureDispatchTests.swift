import XCTest
@testable import VerbinalCode

/// The press-gesture DISPATCH — which gesture a mouse-down arms — extracted from `BoardMTKView.mouseDown` into
/// a pure function so its precedence is testable (this is exactly where the file-drag bug hid: the arm silently
/// never fired). Locks the full precedence: resize-slab ▸ plate transform ▸ marquee ▸ file-drag ▸ orbit.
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

    func testMoveSlabFromSlabPlate() {
        XCTAssertEqual(intent(onSlabPlate: true), .moveSlab, "a plain drag on a slab's plate relocates the island")
        XCTAssertEqual(intent(onSlabPlate: true, hitSelected: true), .moveSlab, "the slab plate WINS over file-drag")
        XCTAssertEqual(intent(shift: true, onSlabPlate: true), .marquee, "⇧ still area-selects")
        XCTAssertEqual(intent(move: true, activeGroup: true, onSlabPlate: true), .movePlate, "explicit move-mode wins")
        XCTAssertEqual(intent(onSlabPlate: false, hitSelected: true), .fileDrag, "a selected GLYPH (not a plate) → file-drag")
    }

    func testDefaultIsOrbit() {
        XCTAssertEqual(intent(), .orbit)
        XCTAssertEqual(intent(option: true), .orbit, "⌥ alone (no mode, no selection) still orbits/pans")
    }

    func testFileDragOnlyOnSelectedGlyphWithNoModeNoShift() {
        XCTAssertEqual(intent(hitSelected: true), .fileDrag, "grab an already-selected glyph → move files")
        XCTAssertEqual(intent(hitSelected: false), .orbit, "press on empty space / an unselected glyph → orbit")
        XCTAssertEqual(intent(shift: true, hitSelected: true), .marquee, "⇧ extends the selection — wins over file-drag")
    }

    func testMarqueeOnShiftWhenNoMode() {
        XCTAssertEqual(intent(shift: true), .marquee)
    }

    func testPlateTransformRequiresActiveGroup() {
        XCTAssertEqual(intent(move: true, activeGroup: false), .orbit, "move mode with no active plate → orbit")
        XCTAssertEqual(intent(rotate: true, activeGroup: false), .orbit, "rotate mode with no active plate → orbit")
        XCTAssertEqual(intent(move: true, activeGroup: true), .movePlate)
        XCTAssertEqual(intent(rotate: true, activeGroup: true), .tumblePlate, "rotate mode always tumbles")
        XCTAssertEqual(intent(move: true, activeGroup: true, option: true), .tumblePlate, "⌥ in move mode tumbles")
    }

    func testResizeSlabHasHighestPrecedence() {
        XCTAssertEqual(intent(resize: true, activeGroup: true, slabCenter: true), .resizeSlab)
        // …but needs BOTH an active group AND a slab centre, else it's not a slab edge-drag:
        XCTAssertEqual(intent(resize: true, activeGroup: true, slabCenter: false), .orbit)
        XCTAssertEqual(intent(resize: true, activeGroup: false, slabCenter: true), .orbit)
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
