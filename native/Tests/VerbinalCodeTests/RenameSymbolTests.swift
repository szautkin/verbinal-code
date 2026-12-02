import XCTest
import TestSupport
@testable import VerbinalCode

/// Scoped rename: whole-word plans with string/comment protection, back-to-front application, the
/// same-file fast path (immediate buffer replacement) vs the cross-file preview+Apply flow.
@MainActor
final class RenameSymbolTests: XCTestCase {

    func testIdentifierValidation() {
        XCTAssertTrue(RenameSymbol.isValidIdentifier("run_2"))
        XCTAssertTrue(RenameSymbol.isValidIdentifier("_private"))
        XCTAssertFalse(RenameSymbol.isValidIdentifier("2fast"))
        XCTAssertFalse(RenameSymbol.isValidIdentifier("has space"))
        XCTAssertFalse(RenameSymbol.isValidIdentifier(""))
    }

    func testPlanProtectsStringsAndWholeWords() throws {
        let texts = [
            "a.py": "run()\nrunner()\nprint(\"run\")  # run comments too\n",
            "b.py": "x = run\n",
            "c.py": "nothing\n",
        ]
        let plan = try RenameSymbol.plan(name: "run", to: "launch", paths: Array(texts.keys)) { texts[$0] }.get()
        XCTAssertEqual(plan.files.map(\.path), ["a.py", "b.py"], "sorted; no-hit files dropped")
        XCTAssertEqual(plan.files[0].occurrences.count, 1,
                       "runner (not whole-word), the string literal, and the comment are all protected")
        XCTAssertEqual(plan.files[0].newText, "launch()\nrunner()\nprint(\"run\")  # run comments too\n")
        XCTAssertEqual(plan.totalOccurrences, 2)
    }

    func testPlanFailures() {
        XCTAssertEqual(unwrapFailure(RenameSymbol.plan(name: "a", to: "2x", paths: []) { _ in nil }),
                       .invalidIdentifier("2x"))
        XCTAssertEqual(unwrapFailure(RenameSymbol.plan(name: "a", to: "a", paths: []) { _ in nil }), .sameName)
        XCTAssertEqual(unwrapFailure(RenameSymbol.plan(name: "zz", to: "yy", paths: ["a.py"]) { _ in "none here\n" }),
                       .nothingFound)
    }

    func testApplyBackToFrontWithLengthChange() {
        let occ = [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)]
        XCTAssertEqual(RenameSymbol.apply(occ, to: "launch", in: "run and run"), "launch and launch")
    }

    // MARK: model orchestration

    private func repoModel(_ files: [String: String]) throws -> (AppModel, String) {
        try makeRepoModel(files, defaultsKey: "rename")
    }

    func testSameFileRenameAppliesImmediatelyToTheBuffer() throws {
        let (m, root) = try repoModel(["only.py": "def work():\n    return work\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        m.document.load(path: "only.py", root: root)
        let v0 = m.document.bufferVersion
        let reply = m.renameSymbol("work", to: "labor")
        XCTAssertTrue(reply.hasPrefix("renamed work → labor: 2 occurrence(s) in 1 file(s)"), reply)
        XCTAssertEqual(m.document.text, "def labor():\n    return labor\n", "the buffer transformed in place")
        XCTAssertGreaterThan(m.document.bufferVersion, v0, "the view resyncs")
        XCTAssertNil(m.pendingRename)
    }

    func testCrossFileRenamePreviewsThenApplies() throws {
        let (m, root) = try repoModel(["a.py": "work()\n", "b.py": "work()\nwork()\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let reply = m.renameSymbol("work", to: "labor")
        XCTAssertTrue(reply.hasPrefix("preview shown"), reply)
        XCTAssertNotNil(m.pendingRename)
        XCTAssertEqual(m.rightTab, .search)
        XCTAssertEqual(m.searchLabel, "Rename work → labor · 3 in 2 file(s)")
        // Nothing on disk changed yet.
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/a.py"), encoding: .utf8), "work()\n")

        let applied = m.applyPendingRename()
        XCTAssertTrue(applied.hasPrefix("renamed work → labor: 3 occurrence(s) in 2 file(s)"), applied)
        XCTAssertNil(m.pendingRename)
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/a.py"), encoding: .utf8), "labor()\n")
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/b.py"), encoding: .utf8), "labor()\nlabor()\n")
    }

    // MARK: safety net — stale plans, repo switches, previews that must not write

    /// Editing a planned file between preview and Apply must ABORT the rename, not silently revert
    /// the edit by writing the plan-time snapshot.
    func testStalePlanAbortsInsteadOfReverting() throws {
        let (m, root) = try repoModel(["a.py": "work()\n", "b.py": "work()\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        _ = m.renameSymbol("work", to: "labor")
        XCTAssertNotNil(m.pendingRename)
        try "work()\nfresh_edit()\n".write(to: URL(fileURLWithPath: root + "/b.py"),
                                           atomically: true, encoding: .utf8)   // drift!
        let reply = m.applyPendingRename()
        XCTAssertTrue(reply.hasPrefix("rename aborted: files changed since the preview"), reply)
        XCTAssertNil(m.pendingRename)
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/a.py"), encoding: .utf8),
                       "work()\n", "NOTHING was written — including the un-drifted file")
        XCTAssertTrue(try String(contentsOf: URL(fileURLWithPath: root + "/b.py"), encoding: .utf8)
            .contains("fresh_edit"), "the drifted edit survives")
    }

    /// A pending preview must not survive a repo switch — Apply in repo B would write repo A's text.
    func testRepoSwitchClearsPendingRename() throws {
        let (m, root) = try repoModel(["a.py": "work()\n", "b.py": "work()\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        _ = m.renameSymbol("work", to: "labor")
        XCTAssertNotNil(m.pendingRename)
        m.setRepo(RepoModel(root: root, files: [FileEntry(path: "a.py", loc: 1, bytes: 10)]))
        XCTAssertNil(m.pendingRename, "setRepo tears the preview down")
    }

    /// The MCP preview (apply=false) must not write EVEN on the fast paths ⇧F6 applies immediately:
    /// the scope-safe local and the same-file-only rename both park as pendingRename instead.
    func testMCPPreviewNeverWritesOnFastPaths() throws {
        let (m, root) = try repoModel(["m.py": "limit = 10\n\ndef first(limit):\n    return limit + 1\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        m.functionsByFile = ["m.py": [fnSymbol("first", path: "m.py", lines: 3...4)]]
        let a = AppActions(model: m)
        let scoped = a.renameSymbol("limit", to: "cap", apply: false, path: "m.py", line: 4)
        XCTAssertTrue(scoped.contains("scope-safe"), scoped)
        XCTAssertNotNil(m.pendingRename, "scoped preview parks a plan instead of writing")
        XCTAssertEqual(m.pendingRename?.files.first?.occurrences.count, 2, "…scoped to the function")
        XCTAssertTrue(try String(contentsOf: URL(fileURLWithPath: root + "/m.py"), encoding: .utf8)
            .hasPrefix("limit = 10"), "disk untouched")

        m.cancelPendingRename()
        let sameFile = a.renameSymbol("limit", to: "cap", apply: false, path: nil, line: nil)
        XCTAssertTrue(sameFile.hasPrefix("{"), "same-file-only preview returns the JSON envelope: \(sameFile)")
        XCTAssertNotNil(m.pendingRename)
        XCTAssertTrue(try String(contentsOf: URL(fileURLWithPath: root + "/m.py"), encoding: .utf8)
            .hasPrefix("limit = 10"), "still untouched")

        _ = a.renameSymbol("limit", to: "cap", apply: true, path: "m.py", line: 4)
        XCTAssertTrue(try String(contentsOf: URL(fileURLWithPath: root + "/m.py"), encoding: .utf8)
            .contains("def first(cap):"), "apply=true performs the scoped rename")
    }

    /// edit_lines on the open CLEAN buffer with autosave OFF edits the buffer (dirty), not disk —
    /// the buffer/disk/dirty triangle an agent must be able to reason about via save_file.
    func testEditLinesOnOpenCleanBufferRespectsAutosaveOff() throws {
        let (m, root) = try repoModel(["f.py": "one\ntwo\nthree\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let a = AppActions(model: m)
        _ = a.setAutosave(false)
        m.document.load(path: "f.py", root: root)
        XCTAssertTrue(a.editLines("f.py", "delete", 1, nil).hasSuffix("(open buffer)"))
        XCTAssertTrue(m.document.isDirty)
        XCTAssertEqual(m.document.text, "two\nthree\n")
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/f.py"), encoding: .utf8),
                       "one\ntwo\nthree\n", "disk untouched until save when autosave is off")
        XCTAssertEqual(a.saveFile(), "saved", "…and save_file persists it in prose, not a raw enum")
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/f.py"), encoding: .utf8),
                       "two\nthree\n")
        XCTAssertTrue(a.saveFile().hasPrefix("nothing to save"), "clean → the no-change prose")
    }

    func testEditLinesRefusesPastEOFAndBackwardsRanges() throws {
        let (m, root) = try repoModel(["f.py": "one\ntwo\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let a = AppActions(model: m)
        XCTAssertEqual(a.editLines("f.py", "delete", 9999, nil),
                       ToolOutcome.fail("start 9999 is past the end of the file (3 line(s))"),
                       "a destructive op must not clamp onto the last line")
        XCTAssertEqual(a.editLines("f.py", "delete", 2, 1), ToolOutcome.fail("start/end must be 1-based with end ≥ start"))
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/f.py"), encoding: .utf8),
                       "one\ntwo\n", "nothing was touched")
    }

    // MARK: the MCP surface (edit-gated) — same AppModel funnel as ⇧F6

    func testRenameToolPreviewsThenApplies() throws {
        let (m, root) = try repoModel(["a.py": "work()\n", "b.py": "work()\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let a = AppActions(model: m)
        let preview = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(a.renameSymbol("work", to: "labor", apply: false).utf8)) as? [String: Any])
        XCTAssertEqual(preview["status"] as? String, "preview")
        XCTAssertEqual(preview["total"] as? Int, 2)
        XCTAssertNotNil(m.pendingRename, "the app shows the SAME preview a ⇧F6 user gets")
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/a.py"), encoding: .utf8), "work()\n")

        let applied = a.renameSymbol("work", to: "labor", apply: true)
        XCTAssertTrue(applied.hasPrefix("renamed work → labor"), applied)
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/b.py"), encoding: .utf8), "labor()\n")
    }

    func testEditLinesRidesTheSameEngineAsTheKeys() throws {
        let (m, root) = try repoModel(["f.py": "one\ntwo\nthree\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let a = AppActions(model: m)
        XCTAssertEqual(a.editLines("f.py", "toggle_comment", 1, 2), "applied toggle_comment to lines 1–2 of f.py")
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/f.py"), encoding: .utf8),
                       "# one\n# two\nthree\n")
        XCTAssertEqual(a.editLines("f.py", "duplicate", 3, nil), "applied duplicate to lines 3–3 of f.py")
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/f.py"), encoding: .utf8),
                       "# one\n# two\nthree\nthree\n")
        XCTAssertTrue(a.editLines("f.py", "bogus", 1, nil).hasPrefix(ToolOutcome.fail("unknown op")))
        XCTAssertTrue(a.editLines("../evil.py", "delete", 1, nil).contains("cannot read"), "confined to the repo")

        // The OPEN buffer variant transforms in place (dirty-safe), not via disk.
        m.document.load(path: "f.py", root: root)
        m.document.markEdited("# one\n# two\nthree\nthree\nUNSAVED\n")   // dirty buffer differs from disk
        XCTAssertEqual(a.editLines("f.py", "delete", 5, nil), "applied delete to lines 5–5 of f.py (open buffer)")
        XCTAssertTrue(m.document.text.hasSuffix("three\nthree\n"), "the dirty buffer was edited, not clobbered")
    }

    func testCancelPendingRenameChangesNothing() throws {
        let (m, root) = try repoModel(["a.py": "work()\n", "b.py": "work()\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        _ = m.renameSymbol("work", to: "labor")
        XCTAssertNotNil(m.pendingRename)
        m.cancelPendingRename()
        XCTAssertNil(m.pendingRename)
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/a.py"), encoding: .utf8), "work()\n")
    }
}
