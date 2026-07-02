import XCTest
@testable import VerbinalCode

/// The press-gesture DISPATCH — which gesture a mouse-down arms — extracted from `BoardMTKView.mouseDown` into
/// a pure function so its precedence is testable (this is exactly where the file-drag bug hid). The model
/// (first match wins):
///   resize-slab ▸ plate transform (move/rotate) ▸ ⌥ PAN ▸ ⇧/⌘ marquee ▸ MOVE-FILES (selected FILE → file-drag)
///   ▸ island PLATE → MOVE-SLAB ▸ PLAIN drag = ORBIT (3-D scene rotation).
/// Plain left-drag rotates the scene (natural 3-D nav); ⇧/⌘-drag box-selects; ⌥-drag pans; drag a slab to move
/// the island; flip MOVE-FILES on to drag selected files. Files only — `hitSelectedFile` is never a function.
final class GestureDispatchTests: XCTestCase {
    private typealias Intent = BoardMTKView.PressIntent
    private func intent(resize: Bool = false, move: Bool = false, rotate: Bool = false, moveFiles: Bool = false,
                        activeGroup: Bool = false, slabCenter: Bool = false,
                        shift: Bool = false, option: Bool = false, control: Bool = false,
                        onSlabPlate: Bool = false, hitSelectedFile: Bool = false) -> Intent {
        BoardMTKView.pressIntent(resizeMode: resize, moveMode: move, rotateMode: rotate, moveFilesMode: moveFiles,
                                 hasActiveGroup: activeGroup, hasSlabCenter: slabCenter,
                                 shift: shift, option: option, control: control,
                                 onSlabPlate: onSlabPlate, hitSelectedFile: hitSelectedFile)
    }

    func testPlainDragOrbitsTheScene() {
        XCTAssertEqual(intent(), .orbit, "a plain left-drag rotates the 3-D scene (the natural nav)")
        XCTAssertEqual(intent(hitSelectedFile: true), .fileDrag,
                       "grabbing a SELECTED file moves it in ANY mode — no toggle needed (the 'moving a file dragged the slab' report)")
    }

    func testCameraModifiersWinAboveDrags() {
        XCTAssertEqual(intent(option: true), .orbit, "⌥-drag is the camera (pans in the drag fallback)")
        XCTAssertEqual(intent(option: true, onSlabPlate: true), .orbit, "⌥ wins over move-slab")
        XCTAssertEqual(intent(moveFiles: true, option: true, hitSelectedFile: true), .orbit, "⌥ wins over file-drag")
        XCTAssertEqual(intent(shift: true), .marquee, "⇧/⌘-drag box-selects")
        XCTAssertEqual(intent(shift: true, onSlabPlate: true), .marquee, "⇧ wins over move-slab")
    }

    /// ⌃-drag = INSPECT: orbit around the island under the cursor. It must win over move-slab (a ⌃-press
    /// on a plate spins the camera around the island — it never relocates it) and over file-drag.
    func testControlDragInspectOrbitWinsOverPlateAndFileDrags() {
        XCTAssertEqual(intent(control: true), .orbit, "⌃-drag orbits")
        XCTAssertEqual(intent(control: true, onSlabPlate: true), .orbit, "⌃ on a plate INSPECTS the island, never moves it")
        XCTAssertEqual(intent(moveFiles: true, control: true, hitSelectedFile: true), .orbit, "⌃ wins over file-drag")
        XCTAssertEqual(intent(shift: true, control: true), .orbit, "⌃ outranks ⇧ (inspect over marquee)")
    }

    func testDragSlabPlateMovesTheIsland() {
        XCTAssertEqual(intent(onSlabPlate: true), .moveSlab, "drag an island's BARE plate → relocate it")
        XCTAssertEqual(intent(onSlabPlate: true, hitSelectedFile: true), .fileDrag,
                       "a press ON/NEAR a selected file wins over the plate under it — moving a file must never drag the island along")
    }

    func testMoveFilesMode() {
        XCTAssertEqual(intent(moveFiles: true, hitSelectedFile: true), .fileDrag, "move-files + a selected FILE under the cursor → drag the files")
        XCTAssertEqual(intent(moveFiles: true, hitSelectedFile: false), .orbit, "move-files on empty/unselected → orbit (⇧-drag to box-select more)")
        XCTAssertEqual(intent(moveFiles: true, onSlabPlate: true), .orbit, "move-files NEVER moves the slab — a plate press just orbits")
        XCTAssertEqual(intent(moveFiles: true, onSlabPlate: true, hitSelectedFile: true), .fileDrag, "…but a selected file on that plate drags the files")
    }

    func testNoFunctionOrUngatedFileDrag() {
        XCTAssertEqual(intent(hitSelectedFile: false), .orbit, "no selected file (e.g. a function) → no drag, just orbit")
        XCTAssertEqual(intent(moveFiles: true, hitSelectedFile: false), .orbit, "a function in move-files mode still doesn't drag")
    }

    func testPlateTransformRequiresActiveGroup() {
        XCTAssertEqual(intent(move: true, activeGroup: false), .orbit, "move mode with no active plate → plain orbit")
        XCTAssertEqual(intent(move: true, activeGroup: true), .movePlate)
        XCTAssertEqual(intent(rotate: true, activeGroup: true), .tumblePlate, "rotate mode always tumbles")
        XCTAssertEqual(intent(move: true, activeGroup: true, option: true), .tumblePlate, "⌥ in move mode tumbles the plate")
        XCTAssertEqual(intent(move: true, moveFiles: true, activeGroup: true, hitSelectedFile: true), .movePlate, "an active plate-transform wins over move-files")
    }

    func testResizeSlabHasHighestPrecedence() {
        XCTAssertEqual(intent(resize: true, activeGroup: true, slabCenter: true), .resizeSlab)
        XCTAssertEqual(intent(resize: true, activeGroup: true, slabCenter: false), .orbit, "resize needs an active slab centre, else plain orbit")
        XCTAssertEqual(intent(resize: true, move: true, rotate: true, moveFiles: true, activeGroup: true, slabCenter: true,
                              shift: true, option: true, onSlabPlate: true, hitSelectedFile: true), .resizeSlab,
                       "resize beats every other mode + modifier")
    }
}
