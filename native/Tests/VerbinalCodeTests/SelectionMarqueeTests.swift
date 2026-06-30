import XCTest
@testable import VerbinalCode

/// Phase-2 RTS selection semantics: the marquee REPLACES by default (⇧/⌘ adds), clicking empty water cancels
/// tool modes (no stuck/invisible mode), and a replacing box resets the primary focus so the editor + Move
/// controls don't keep pointing at a now-deselected element.
@MainActor
final class SelectionMarqueeTests: XCTestCase {
    /// Save/restore the singleton's selection + focus + mode state so these tests don't leak into others.
    private func withModel(_ body: (AppModel) -> Void) {
        let m = AppModel.shared
        let sel = m.selection, path = m.selectedPath, fn = m.selectedFunction, focus = m.selectedFocusID
        let mv = m.moveMode, rt = m.rotateMode, rz = m.resizeMode
        defer { m.selection = sel; m.selectedPath = path; m.selectedFunction = fn; m.selectedFocusID = focus
                m.moveMode = mv; m.rotateMode = rt; m.resizeMode = rz }
        body(m)
    }

    func testMarqueeReplacesByDefaultAddsWithModifier() { withModel { m in
        m.selection = [NodeID.of(.file("a.ts"))]
        m.setMarqueeSelection([NodeID.of(.file("b.ts")), NodeID.of(.file("c.ts"))], additive: false)
        XCTAssertEqual(m.selection, [NodeID.of(.file("b.ts")), NodeID.of(.file("c.ts"))], "a plain box REPLACES the selection")
        m.setMarqueeSelection([NodeID.of(.file("d.ts"))], additive: true)
        XCTAssertEqual(m.selection, [NodeID.of(.file("b.ts")), NodeID.of(.file("c.ts")), NodeID.of(.file("d.ts"))], "⇧ box ADDS")
    } }

    func testReplacingMarqueeResetsPrimaryFocus() { withModel { m in
        m.selectedPath = "old.ts"; m.selectedFocusID = "old.ts"
        m.setMarqueeSelection([NodeID.of(.file("x.ts"))], additive: false)
        XCTAssertNil(m.selectedPath, "a replacing box clears the stale editor path")
        XCTAssertEqual(m.selectedFocusID, NodeID.of(.file("x.ts")), "primary focus becomes a box member")
    } }

    func testEmptyReplacingMarqueeDeselects() { withModel { m in
        m.selection = [NodeID.of(.file("a.ts"))]
        m.setMarqueeSelection([], additive: false)
        XCTAssertTrue(m.selection.isEmpty, "boxing empty space deselects (RTS)")
    } }

    func testClickEmptyCancelsToolModes() { withModel { m in
        m.selection = [NodeID.of(.file("a.ts"))]
        m.moveMode = true
        m.selectPicked(nil, additive: false)          // click empty water
        XCTAssertTrue(m.selection.isEmpty, "selection cleared")
        XCTAssertFalse(m.moveMode, "clicking empty cancels the tool mode — no stuck/invisible mode")
    } }

    func testAdditiveClickEmptyKeepsSelection() { withModel { m in
        m.selection = [NodeID.of(.file("a.ts"))]
        m.selectPicked(nil, additive: true)           // ⇧-click on empty = no-op, don't clear
        XCTAssertEqual(m.selection, [NodeID.of(.file("a.ts"))], "⇧-click on empty does not clear")
    } }
}
