import XCTest
@testable import VerbinalCode

/// QA-08: switching Files ⇄ Functions keeps what the person selected.
@MainActor
final class ViewModeSelectionTests: XCTestCase {
    func testFilesStayAndFunctionsBecomeTheirFiles() {
        let files: Set<String> = ["file:a.swift", "file:b.swift", "file:c.swift", "file:d.swift", "file:e.swift"]
        XCTAssertEqual(AppModel.selection(files, carriedTo: .function), files)
        XCTAssertEqual(AppModel.selection(files, carriedTo: .file), files)
        let mixed: Set<String> = ["fn:a.swift#foo", "fn:a.swift#bar", "file:b.swift", "base:native/Sources", "pkg:Metal"]
        XCTAssertEqual(AppModel.selection(mixed, carriedTo: .file),
                       ["file:a.swift", "file:b.swift", "base:native/Sources", "pkg:Metal"],
                       "two functions of one file become that one file; islands and packages are on both boards")
    }

    func testTheSwitchItselfKeepsTheCount() {
        let m = AppModel.shared
        let savedSel = m.selection, savedMode = m.viewMode
        defer { if m.viewMode != savedMode { m.toggleViewMode() }; m.selection = savedSel }
        m.selection = ["file:a.swift", "file:b.swift", "file:c.swift", "file:d.swift", "file:e.swift"]
        m.toggleViewMode()
        XCTAssertEqual(m.selection.count, 5)
        m.toggleViewMode()
        XCTAssertEqual(m.selection.count, 5, "and back again")
    }
}
