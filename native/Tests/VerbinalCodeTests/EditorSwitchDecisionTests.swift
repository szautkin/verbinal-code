import XCTest
@testable import VerbinalCode

/// The Code-editor file-switch DECISION, lifted off SourceView onto AppModel (`syncEditor` +
/// `editorFilePath`) so it's testable without showing the NSAlert. The view now only supplies the
/// alert presentation; every branch of the policy is exercised here with a stub `confirmUnsaved`.
@MainActor
final class EditorSwitchDecisionTests: XCTestCase {

    /// A throwaway repo with two real files on disk (the document reads contents on load).
    private func twoFileRepo() -> (model: AppModel, root: String, a: String, b: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try! "let a = 1\n".write(to: dir.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)
        try! "let b = 2\n".write(to: dir.appendingPathComponent("b.swift"), atomically: true, encoding: .utf8)
        let m = AppModel.shared
        m.repo = RepoModel(root: dir.path, files: [
            FileEntry(path: "a.swift", loc: 1, bytes: 1),
            FileEntry(path: "b.swift", loc: 1, bytes: 1),
        ])
        return (m, dir.path, "a.swift", "b.swift")
    }

    private func restore(_ m: AppModel, _ savedRepo: RepoModel?, _ savedPath: String?) {
        m.document.close()
        m.repo = savedRepo
        m.selectedPath = savedPath
    }

    func testEditorFilePathOnlyResolvesRealRepoFiles() {
        let f = twoFileRepo()
        let savedRepo = f.model.repo, savedPath = f.model.selectedPath
        defer { restore(f.model, savedRepo, savedPath) }

        f.model.selectedPath = "a.swift"
        XCTAssertEqual(f.model.editorFilePath, "a.swift")
        f.model.selectedPath = "does-not-exist.swift"
        XCTAssertNil(f.model.editorFilePath, "a path that isn't a repo file resolves to nil")
        f.model.selectedPath = nil
        XCTAssertNil(f.model.editorFilePath)
    }

    func testCleanSwitchLoadsWithoutPrompting() {
        let f = twoFileRepo()
        let savedRepo = f.model.repo, savedPath = f.model.selectedPath
        defer { restore(f.model, savedRepo, savedPath) }

        f.model.selectedPath = f.a
        f.model.document.load(path: f.a, root: f.root)   // open A, clean
        f.model.selectedPath = f.b
        var prompted = false
        f.model.syncEditor { prompted = true; return .discard }
        XCTAssertFalse(prompted, "a clean document must switch without asking")
        XCTAssertEqual(f.model.document.path, f.b)
    }

    func testNoSelectionClosesTheDocument() {
        let f = twoFileRepo()
        let savedRepo = f.model.repo, savedPath = f.model.selectedPath
        defer { restore(f.model, savedRepo, savedPath) }

        f.model.document.load(path: f.a, root: f.root)
        f.model.selectedPath = nil
        f.model.syncEditor { .discard }
        XCTAssertNil(f.model.document.path, "no selection → editor closes")
    }

    func testDirtySaveWritesThenLoadsTarget() throws {
        let f = twoFileRepo()
        let savedRepo = f.model.repo, savedPath = f.model.selectedPath
        defer { restore(f.model, savedRepo, savedPath) }

        f.model.selectedPath = f.a
        f.model.document.load(path: f.a, root: f.root)
        f.model.document.markEdited("let a = 99\n")
        f.model.selectedPath = f.b
        f.model.syncEditor { .save }
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: f.root + "/" + f.a), encoding: .utf8),
                       "let a = 99\n", "Save wrote A's edits to disk")
        XCTAssertEqual(f.model.document.path, f.b, "then switched to B")
    }

    func testDirtyDiscardSwitchesWithoutSaving() throws {
        let f = twoFileRepo()
        let savedRepo = f.model.repo, savedPath = f.model.selectedPath
        defer { restore(f.model, savedRepo, savedPath) }

        f.model.selectedPath = f.a
        f.model.document.load(path: f.a, root: f.root)
        f.model.document.markEdited("let a = 99\n")
        f.model.selectedPath = f.b
        f.model.syncEditor { .discard }
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: f.root + "/" + f.a), encoding: .utf8),
                       "let a = 1\n", "Discard left A's file untouched on disk")
        XCTAssertEqual(f.model.document.path, f.b)
    }

    func testDirtyCancelRevertsSelectionAndKeepsDocument() {
        let f = twoFileRepo()
        let savedRepo = f.model.repo, savedPath = f.model.selectedPath
        defer { restore(f.model, savedRepo, savedPath) }

        f.model.selectedPath = f.a
        f.model.document.load(path: f.a, root: f.root)
        f.model.document.markEdited("let a = 99\n")
        f.model.selectedPath = f.b
        f.model.syncEditor { .cancel }
        XCTAssertEqual(f.model.document.path, f.a, "Cancel keeps the dirty document open")
        XCTAssertEqual(f.model.selectedPath, f.a, "Cancel reverts the selection back to the open file")
        XCTAssertTrue(f.model.document.isDirty, "edits are preserved")
    }
}
