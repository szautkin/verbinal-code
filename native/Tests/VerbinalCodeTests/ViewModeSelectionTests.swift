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

/// QA-11: two islands never share a name on screen.
final class IslandNameTests: XCTestCase {
    private func base(_ dir: String?, name: String? = nil) -> Base {
        Base(id: "base:" + (dir ?? "·root"), name: name ?? dir.map { String($0.split(separator: "/").last!) } ?? "·root",
             rootPath: dir, files: [], loc: 1, isHub: false, origin: .topLevel)
    }

    func testSameFolderNamesAreToldApartByTheirPath() {
        let p = BasePartition(bases: [base("native/ParserKit/Sources"), base("native/Sources"), base("native/Tests"),
                                      base("native/ParserKit/Tests"), base("docs"), base(nil)],
                              links: [], baseByFile: [:])
        XCTAssertEqual(p.bases.map(\.name), ["ParserKit/Sources", "native/Sources", "native/Tests", "ParserKit/Tests", "docs", "·root"])
        XCTAssertEqual(p.bases.map(\.id), ["base:native/ParserKit/Sources", "base:native/Sources", "base:native/Tests",
                                           "base:native/ParserKit/Tests", "base:docs", "base:·root"], "ids never change")
        XCTAssertEqual(Set(p.bases.map(\.name)).count, p.bases.count)
    }

    func testADeeperCollisionReachesFurtherBack() {
        let p = BasePartition(bases: [base("a/x/src"), base("b/x/src"), base("c/y/src")], links: [], baseByFile: [:])
        XCTAssertEqual(p.bases.map(\.name), ["a/x/src", "b/x/src", "y/src"])
    }
}
