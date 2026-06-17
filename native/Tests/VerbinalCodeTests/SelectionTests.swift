import XCTest
@testable import VerbinalCode

/// Phase 1a multi-selection funnel: `AppModel.selectPicked` replace / shift-add / shift-toggle / clear,
/// keeping the canonical `selection` set and the primary focus in sync.
final class SelectionTests: XCTestCase {

    @MainActor
    func testSelectPickedReplaceAddToggleClear() {
        let m = AppModel.shared
        let savedSel = m.selection, savedFocus = m.selectedFocusID, savedFn = m.selectedFunction, savedPath = m.selectedPath
        defer { m.selection = savedSel; m.selectedFocusID = savedFocus; m.selectedFunction = savedFn; m.selectedPath = savedPath }

        // Plain click replaces + sets primary focus (raw key, for link/editor).
        m.selectPicked(.file("a/b.swift"), additive: false)
        XCTAssertEqual(m.selection, ["file:a/b.swift"])
        XCTAssertEqual(m.selectedFocusID, "a/b.swift")

        // Shift-click adds.
        m.selectPicked(.file("c/d.swift"), additive: true)
        XCTAssertEqual(m.selection, ["file:a/b.swift", "file:c/d.swift"])

        // Shift-click an already-selected element toggles it off.
        m.selectPicked(.file("a/b.swift"), additive: true)
        XCTAssertEqual(m.selection, ["file:c/d.swift"])

        // Plain click on empty space clears; additive on empty space does not.
        m.selectPicked(nil, additive: true)
        XCTAssertEqual(m.selection, ["file:c/d.swift"])
        m.selectPicked(nil, additive: false)
        XCTAssertTrue(m.selection.isEmpty)
        XCTAssertNil(m.selectedFocusID)
    }

    @MainActor
    func testPackageAndChannelUseCanonicalIDs() {
        let m = AppModel.shared
        let savedSel = m.selection, savedFocus = m.selectedFocusID
        defer { m.selection = savedSel; m.selectedFocusID = savedFocus }
        m.selectPicked(.package(module: "Foundation", external: true, importers: 4), additive: false)
        XCTAssertEqual(m.selection, ["pkg:Foundation"])
        XCTAssertEqual(m.selectedFocusID, "pkg:Foundation")   // link focus key matches linksBySelectable
    }
}
