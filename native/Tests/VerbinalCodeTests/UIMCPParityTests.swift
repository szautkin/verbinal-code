import XCTest
@testable import VerbinalCode

/// UI↔MCP parity regressions from the 2026-07-06 audit: the fixes ensure a human control and its MCP tool
/// funnel through the SAME AppModel method so behaviour can't drift, plus the newly-exposed tools.
@MainActor
final class UIMCPParityTests: XCTestCase {
    private func model() -> AppModel {
        let m = AppModel(defaults: UserDefaults(suiteName: "uimcp-\(UUID().uuidString)")!)
        m.repo = RepoModel(root: "/r", files: [
            FileEntry(path: "src/a.ts", loc: 10, bytes: 100),
            FileEntry(path: "src/b.ts", loc: 10, bytes: 100),
        ])
        return m
    }

    /// The Files-tree click and MCP select_file both call AppModel.selectFile → the SAME fan-out
    /// (selection set + focus + path), not just selectedPath (the old tree-click bug left the board dark).
    func testSelectFileFansOutIdenticallyForTreeAndMCP() {
        let m = model()
        m.selectFile("src/a.ts")               // the tree-click path
        XCTAssertEqual(m.selectedPath, "src/a.ts")
        XCTAssertEqual(m.selectedFocusID, "src/a.ts")
        XCTAssertNil(m.selectedFunction)
        XCTAssertEqual(m.selection, ["file:src/a.ts"], "the board box glows, not just the editor opening")

        let out = AppActions(model: m).selectFile("src/b.ts")   // the MCP path
        XCTAssertEqual(out, "selected src/b.ts")
        XCTAssertEqual(m.selectedPath, "src/b.ts")
        XCTAssertEqual(m.selection, ["file:src/b.ts"], "MCP select_file produces the identical state")
    }

    /// The Selection panel's Clear button and MCP clear_selection both clear selection AND focus (the
    /// button used to clear only the selection set, stranding the focused item + its Notes).
    func testClearSelectionClearsSelectionAndFocus() {
        let m = model()
        m.selectFile("src/a.ts")
        m.clearSelection()                     // the button path
        XCTAssertTrue(m.selection.isEmpty)
        XCTAssertNil(m.selectedPath); XCTAssertNil(m.selectedFocusID); XCTAssertNil(m.selectedFunction)

        m.selectFile("src/a.ts")
        XCTAssertEqual(AppActions(model: m).clearSelection(), "cleared")   // the MCP path
        XCTAssertTrue(m.selection.isEmpty && m.selectedFocusID == nil)
    }

    /// Agent repo-switch (load_repo / open_project) must SAVE a dirty editor buffer before tearing down
    /// the session — the UI prompts, the agent can't, so it auto-saves rather than silently orphaning edits.
    func testAgentRepoCloseSavesDirtyBufferFirst() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("edit.ts")
        try "old\n".write(to: file, atomically: true, encoding: .utf8)

        let m = model()
        m.document.load(path: "edit.ts", root: dir.path)
        m.document.markEdited("new content\n")
        XCTAssertTrue(m.document.isDirty)

        m.closeRepositoryForAgent()            // agent-safe close: no modal, saves first
        XCTAssertNil(m.repo, "session torn down")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new content\n",
                       "the dirty buffer was saved to disk before close — not silently discarded")
    }

    /// The new tools resolve to real handlers and return sensible, non-empty results.
    func testNewParityToolsRespond() {
        let m = model()
        let a = AppActions(model: m)
        XCTAssertTrue(a.frameSelection().contains("framed"))
        XCTAssertEqual(a.setInspectorVisible(false), "inspector hidden"); XCTAssertFalse(m.inspectorVisible)
        XCTAssertEqual(a.setInspectorVisible(true), "inspector shown"); XCTAssertTrue(m.inspectorVisible)
        XCTAssertTrue(a.setBundlesOnly(true).contains("bundles only")); XCTAssertTrue(m.declutterBaseLinks)
        XCTAssertEqual(a.listDiagnostics(), "[]", "no open file → no diagnostics, not a crash")
        XCTAssertEqual(a.revealDiagnostic(), "no diagnostics in the open file")
        XCTAssertEqual(a.closeRepository(), "closed the repository"); XCTAssertNil(m.repo)
    }
}
