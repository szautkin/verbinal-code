import XCTest
@testable import VerbinalCode

/// The press-gesture DISPATCH — which gesture a mouse-down arms — extracted from `BoardMTKView.mouseDown` into
/// a pure function so its precedence is testable (this is exactly where the file-drag bug hid). The model
/// (first match wins):
///   resize-slab ▸ plate transform (move/rotate) ▸ ⌥ ORBIT ▸ ⇧/⌘ additive-marquee
///   ▸ MOVE-FILES mode: selected FILE → file-drag, else box-select (NEVER the slab)
///   ▸ default: island PLATE → MOVE-SLAB ▸ plain drag = MARQUEE.
/// Two separate worlds: by DEFAULT you drag a slab to move the island; in MOVE-FILES mode you drag selected
/// files between islands and the slab can't be dragged. Files only — `hitSelectedFile` is never a function.
final class GestureDispatchTests: XCTestCase {
    private typealias Intent = BoardMTKView.PressIntent
    private func intent(resize: Bool = false, move: Bool = false, rotate: Bool = false, moveFiles: Bool = false,
                        activeGroup: Bool = false, slabCenter: Bool = false,
                        shift: Bool = false, option: Bool = false,
                        onSlabPlate: Bool = false, hitSelectedFile: Bool = false) -> Intent {
        BoardMTKView.pressIntent(resizeMode: resize, moveMode: move, rotateMode: rotate, moveFilesMode: moveFiles,
                                 hasActiveGroup: activeGroup, hasSlabCenter: slabCenter,
                                 shift: shift, option: option, onSlabPlate: onSlabPlate, hitSelectedFile: hitSelectedFile)
    }

    func testPlainDragIsMarquee() {
        XCTAssertEqual(intent(), .marquee, "a plain left-drag on empty space box-selects")
        XCTAssertEqual(intent(hitSelectedFile: true), .marquee, "a selected FILE does NOT drag without move-files mode — plain drag still box-selects")
    }

    func testDefaultDragOnSlabPlateMovesTheIsland() {
        XCTAssertEqual(intent(onSlabPlate: true), .moveSlab, "default: drag an island's plate → relocate it")
        XCTAssertEqual(intent(onSlabPlate: true, hitSelectedFile: true), .moveSlab, "a plate press relocates the island (file-drag needs move-files mode)")
    }

    func testMoveFilesMode() {
        XCTAssertEqual(intent(moveFiles: true, hitSelectedFile: true), .fileDrag, "move-files + a selected FILE under the cursor → drag the files")
        XCTAssertEqual(intent(moveFiles: true, hitSelectedFile: false), .marquee, "move-files on empty/unselected → box-select more files")
        XCTAssertEqual(intent(moveFiles: true, onSlabPlate: true), .marquee, "move-files NEVER moves the slab — a plate press box-selects")
        XCTAssertEqual(intent(moveFiles: true, onSlabPlate: true, hitSelectedFile: true), .fileDrag, "…but a selected file on that plate still drags the files")
    }

    func testNoFunctionOrUngatedFileDrag() {
        // hitSelectedFile is FILE-only (pickArmsFileDrag rejects functions), and file-drag is gated on move-files
        // mode — so a function (hitSelectedFile=false) never drags, and a file never drags outside move-files mode.
        XCTAssertEqual(intent(hitSelectedFile: false), .marquee, "no selected file (e.g. a function) → no drag")
        XCTAssertEqual(intent(moveFiles: true, hitSelectedFile: false), .marquee, "a function in move-files mode still doesn't drag")
    }

    func testOptionOrbitsAndShiftAddsAboveEverything() {
        XCTAssertEqual(intent(option: true), .orbit, "⌥-drag is the camera orbit")
        XCTAssertEqual(intent(moveFiles: true, option: true, hitSelectedFile: true), .orbit, "⌥ wins over file-drag")
        XCTAssertEqual(intent(option: true, onSlabPlate: true), .orbit, "⌥ wins over move-slab")
        XCTAssertEqual(intent(shift: true), .marquee, "⇧-drag = additive box-select")
        XCTAssertEqual(intent(moveFiles: true, shift: true, hitSelectedFile: true), .marquee, "⇧ wins over file-drag (extend the selection)")
        XCTAssertEqual(intent(shift: true, onSlabPlate: true), .marquee, "⇧ wins over move-slab")
    }

    func testPlateTransformRequiresActiveGroup() {
        XCTAssertEqual(intent(move: true, activeGroup: false), .marquee, "move mode with no active plate → plain marquee")
        XCTAssertEqual(intent(move: true, activeGroup: true), .movePlate)
        XCTAssertEqual(intent(rotate: true, activeGroup: true), .tumblePlate, "rotate mode always tumbles")
        XCTAssertEqual(intent(move: true, activeGroup: true, option: true), .tumblePlate, "⌥ in move mode tumbles the plate")
        XCTAssertEqual(intent(move: true, moveFiles: true, activeGroup: true, hitSelectedFile: true), .movePlate, "an active plate-transform wins over move-files")
    }

    func testResizeSlabHasHighestPrecedence() {
        XCTAssertEqual(intent(resize: true, activeGroup: true, slabCenter: true), .resizeSlab)
        XCTAssertEqual(intent(resize: true, activeGroup: true, slabCenter: false), .marquee, "resize needs an active slab centre, else plain marquee")
        XCTAssertEqual(intent(resize: true, move: true, rotate: true, moveFiles: true, activeGroup: true, slabCenter: true,
                              shift: true, option: true, onSlabPlate: true, hitSelectedFile: true), .resizeSlab,
                       "resize beats every other mode + modifier")
    }
}
