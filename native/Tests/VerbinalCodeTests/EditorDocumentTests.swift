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

    /// A file that EXISTS but isn't UTF-8 must load as a NEVER-SAVABLE placeholder — the old
    /// `?? ""` fallback put an empty buffer over a real file, one keystroke + autosave away from
    /// clobbering it (total data loss on Latin-1/legacy sources).
    func testNonUTF8FileIsPlaceholderAndNeverWritten() throws {
        let f = tempFile("placeholder")
        let latin1 = Data([0x63, 0x61, 0x66, 0xE9, 0x0A])   // "café\n" in Latin-1 — invalid UTF-8
        try latin1.write(to: f.url)
        let doc = EditorDocument()
        doc.load(path: f.path, root: f.root)
        XCTAssertTrue(doc.isUnreadable)
        XCTAssertTrue(doc.isPlaceholder)
        XCTAssertTrue(doc.text.contains("isn't valid UTF-8"))
        XCTAssertFalse(doc.isDirty)

        doc.markEdited(doc.text + "typed")   // the worst case: user types into the placeholder
        doc.autosaveNow()
        XCTAssertEqual(doc.save(), .noChange, "explicit save refuses a placeholder")
        XCTAssertEqual(try Data(contentsOf: f.url), latin1, "the original bytes are untouched")

        doc.replaceEntireText("refactor output")   // refactors must refuse too
        XCTAssertTrue(doc.text.contains("isn't valid UTF-8"), "replaceEntireText no-ops on a placeholder")
    }

    // MARK: - auto-save (idle raw writes; ⌘S stays the format-and-save)

    /// Auto-save writes the RAW buffer (no formatter — normalizing mid-thought would eat the trailing
    /// space just typed), clears dirty, and does NOT bump bufferVersion (the view must not resync).
    func testAutosaveWritesRawWithoutBufferBump() throws {
        let f = tempFile("let x = 1\n")
        let doc = EditorDocument()
        doc.load(path: f.path, root: f.root)
        let v0 = doc.bufferVersion
        doc.markEdited("let y = 2   \n")          // note the trailing spaces — autosave must keep them
        doc.autosaveNow()
        XCTAssertFalse(doc.isDirty)
        XCTAssertEqual(doc.bufferVersion, v0, "an autosave never disturbs the text view")
        XCTAssertEqual(try String(contentsOf: f.url, encoding: .utf8), "let y = 2   \n", "raw, unformatted")
        XCTAssertEqual(doc.save(), .noChange, "nothing left for the explicit save")
    }

    /// The idle timer path end-to-end: an edit schedules; after the (test-shortened) delay the file is
    /// written without any explicit call.
    func testAutosaveFiresAfterIdleDelay() throws {
        let f = tempFile("a\n")
        let doc = EditorDocument()
        doc.autosaveDelay = 0.05
        doc.load(path: f.path, root: f.root)
        doc.markEdited("b\n")
        let deadline = Date(timeIntervalSinceNow: 2)
        while doc.isDirty, Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        XCTAssertFalse(doc.isDirty, "the idle save fired")
        XCTAssertEqual(try String(contentsOf: f.url, encoding: .utf8), "b\n")
    }

    /// A conflicting on-disk change makes autosave a SILENT no-op (stays dirty, disk preserved) —
    /// an idle timer must never clobber external work or alert-spam; ⌘S surfaces the conflict.
    func testAutosaveSkipsSilentlyOnExternalConflict() throws {
        let f = tempFile("let x = 1\n")
        let doc = EditorDocument()
        doc.load(path: f.path, root: f.root)
        doc.markEdited("let x = 9\n")
        try "EXTERNALLY CHANGED\n".write(to: f.url, atomically: true, encoding: .utf8)
        doc.autosaveNow()
        XCTAssertTrue(doc.isDirty, "the edit is not lost")
        XCTAssertEqual(try String(contentsOf: f.url, encoding: .utf8), "EXTERNALLY CHANGED\n", "disk preserved")
    }

    /// The pref gate: disabled → neither the direct call nor the idle path writes.
    func testAutosaveRespectsDisabledFlag() throws {
        let f = tempFile("a\n")
        let doc = EditorDocument()
        doc.autosaveEnabled = false
        doc.autosaveDelay = 0.05
        doc.load(path: f.path, root: f.root)
        doc.markEdited("b\n")
        doc.autosaveNow()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertTrue(doc.isDirty)
        XCTAssertEqual(try String(contentsOf: f.url, encoding: .utf8), "a\n")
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
