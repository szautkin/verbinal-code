import XCTest
@testable import VerbinalCode

final class SourceFormatterTests: XCTestCase {
    func testTrimsTrailingWhitespace() {
        XCTAssertEqual(SourceFormatter.normalize("a   \nb\t\n"), "a\nb\n")
    }
    func testEnsuresSingleFinalNewline() {
        XCTAssertEqual(SourceFormatter.normalize("a\nb"), "a\nb\n")        // adds missing
        XCTAssertEqual(SourceFormatter.normalize("a\nb\n\n\n"), "a\nb\n")  // collapses extra
    }
    func testEmptyStaysEmpty() {
        XCTAssertEqual(SourceFormatter.normalize(""), "")
    }
    func testPreservesIndentation() {
        XCTAssertEqual(SourceFormatter.normalize("func f() {\n    return 1\n}"),
                       "func f() {\n    return 1\n}\n")
    }
    func testIdempotent() {
        let once = SourceFormatter.normalize("  x = 1   \n\n\nfn()\t\n\n")
        XCTAssertEqual(SourceFormatter.normalize(once), once)
    }
}

@MainActor
final class EditorDocumentTests: XCTestCase {
    private func tempFile(_ contents: String) -> (root: String, path: String, url: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("a.swift")
        try! contents.write(to: url, atomically: true, encoding: .utf8)
        return (dir.path, "a.swift", url)
    }

    func testLoadIsCleanAndSetsPath() {
        let f = tempFile("let x = 1\n")
        let doc = EditorDocument()
        doc.load(path: f.path, root: f.root)
        XCTAssertEqual(doc.path, f.path)
        XCTAssertFalse(doc.isDirty)
        XCTAssertEqual(doc.text, "let x = 1\n")
    }

    func testEditDirtyThenBackToSavedClears() {
        let f = tempFile("let x = 1\n")
        let doc = EditorDocument()
        doc.load(path: f.path, root: f.root)
        let v0 = doc.bufferVersion
        doc.markEdited("let x = 2\n")
        XCTAssertTrue(doc.isDirty)
        XCTAssertEqual(doc.bufferVersion, v0, "editing must NOT bump bufferVersion (would clobber the typist)")
        doc.markEdited("let x = 1\n")             // undo back to the saved content
        XCTAssertFalse(doc.isDirty)
    }

    func testSaveWritesFormattedAndClearsDirty() throws {
        let f = tempFile("let x = 1\n")
        let doc = EditorDocument()
        doc.load(path: f.path, root: f.root)
        doc.markEdited("let y = 2   \n\n\n")      // trailing ws + extra blank lines
        XCTAssertEqual(doc.save(), .saved)
        XCTAssertFalse(doc.isDirty)
        XCTAssertEqual(try String(contentsOf: f.url, encoding: .utf8), "let y = 2\n")   // formatter applied
        XCTAssertEqual(doc.save(), .noChange)     // nothing left to save
    }

    func testExternalChangeBlocksSave() throws {
        let f = tempFile("let x = 1\n")
        let doc = EditorDocument()
        doc.load(path: f.path, root: f.root)
        doc.markEdited("let x = 9\n")
        try "EXTERNALLY CHANGED\n".write(to: f.url, atomically: true, encoding: .utf8)
        XCTAssertTrue(doc.hasExternalChange())
        XCTAssertEqual(doc.save(), .externalConflict)
        XCTAssertTrue(doc.isDirty, "a blocked save must NOT clear dirty — the edit isn't lost")
        XCTAssertEqual(doc.text, "let x = 9\n", "the in-editor edit survives the conflict")
        // The external content is preserved, not clobbered.
        XCTAssertEqual(try String(contentsOf: f.url, encoding: .utf8), "EXTERNALLY CHANGED\n")
    }
}
