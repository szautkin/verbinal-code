import XCTest
import TestSupport
@testable import VerbinalCode

/// The project-wide search engine: deterministic hits with 1-based line/column, one hit per line,
/// case handling, the truncation cap, and the binary/oversize skips — plus the reveal plumbing that
/// carries a hit into the editor, and the `search_text` MCP surface.
@MainActor
final class ProjectSearchTests: XCTestCase {

    private func repoDir(_ files: [String: String]) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, contents) in files {
            try contents.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        return dir.path
    }

    func testHitsLinesColumnsAndPerLineDedup() throws {
        let root = try repoDir([
            "a.py": "alpha\nbeta gamma beta\ndelta\n",     // 'beta' twice on line 2 → ONE hit
            "b.py": "nothing here\n",
            "c.py": "  beta\n",
        ])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let r = ProjectSearch.run(root: root, paths: ["a.py", "b.py", "c.py"], query: "beta")
        XCTAssertEqual(r.totalHits, 2)
        XCTAssertEqual(r.files.map(\.path), ["a.py", "c.py"], "paths sorted, empty files dropped")
        XCTAssertEqual(r.files[0].hits, [ProjectSearch.Hit(line: 2, column: 1, lineText: "beta gamma beta")],
                       "line 2, column 1, one hit per line")
        XCTAssertEqual(r.files[1].hits.first?.column, 3, "column counts from the line start (after the indent)")
        XCTAssertFalse(r.truncated)
    }

    func testCaseSensitivityAndTruncation() throws {
        let root = try repoDir(["a.txt": (1...20).map { _ in "Needle needle\n" }.joined()])
        defer { try? FileManager.default.removeItem(atPath: root) }
        XCTAssertEqual(ProjectSearch.run(root: root, paths: ["a.txt"], query: "needle").totalHits, 20,
                       "case-insensitive by default (per-line dedup keeps it at one per line)")
        let strict = ProjectSearch.run(root: root, paths: ["a.txt"], query: "Needle", caseSensitive: true)
        XCTAssertEqual(strict.totalHits, 20)
        let capped = ProjectSearch.run(root: root, paths: ["a.txt"], query: "needle", maxHits: 5)
        XCTAssertEqual(capped.totalHits, 5)
        XCTAssertTrue(capped.truncated)
    }

    func testSkipsBinaryFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("search-bin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var blob = Data("needle".utf8); blob.append(0); blob.append(Data("needle".utf8))
        try blob.write(to: dir.appendingPathComponent("bin.dat"))
        try "needle\n".write(to: dir.appendingPathComponent("ok.txt"), atomically: true, encoding: .utf8)
        let r = ProjectSearch.run(root: dir.path, paths: ["bin.dat", "ok.txt"], query: "needle")
        XCTAssertEqual(r.files.map(\.path), ["ok.txt"], "the NUL-sniffed binary is skipped")
    }

    // MARK: reveal plumbing (a hit → the editor's scroll/select target)

    func testRequestRevealCarriesLineAndMatchAcrossLoad() throws {
        let root = try repoDir(["f.py": "one\ntwo needle two\nthree\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let doc = EditorDocument()
        let req0 = doc.revealRequest
        doc.requestReveal(line: 2, match: "needle")     // set BEFORE load — the coordinator reads it after
        doc.load(path: "f.py", root: root)
        XCTAssertEqual(doc.revealTarget, .init(line: 2, match: "needle"), "the target survives the load")
        XCTAssertEqual(doc.revealRequest, req0 + 1)
        doc.revealFirstDiagnostic()
        XCTAssertEqual(doc.revealTarget, .init(line: 2, match: "needle"),
                       "no diagnostics → the badge path no-ops and the pending target is untouched")
    }

    func testRevealInCodeOpensFileAndTargetsLine() throws {
        let root = try repoDir(["m.py": "a\nb\nc needle\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let m = AppModel(defaults: ephemeralDefaults("search-reveal"))
        m.repo = RepoModel(root: root, files: [FileEntry(path: "m.py", loc: 3, bytes: 20)])
        m.searchQuery = "needle"
        m.openSearchHit(path: "m.py", hit: .init(line: 3, column: 3, lineText: "c needle"))
        XCTAssertEqual(m.rightTab, .code)
        XCTAssertEqual(m.selectedPath, "m.py")
        XCTAssertEqual(m.document.revealTarget, .init(line: 3, match: "needle", path: "m.py"), "it names its file (QA2-05b)")
    }

    // MARK: identifier at caret (the definition/caller commands' anchor)

    func testIdentifierAt() {
        let t = "foo(bar_2, 34)"
        XCTAssertEqual(IndentEngine.identifierAt(text: t, caret: 1)?.name, "foo", "inside the word")
        XCTAssertEqual(IndentEngine.identifierAt(text: t, caret: 3)?.name, "foo", "caret just AFTER it")
        XCTAssertEqual(IndentEngine.identifierAt(text: t, caret: 6)?.name, "bar_2", "underscores + digits")
        XCTAssertEqual(IndentEngine.identifierAt(text: t, caret: 9)?.name, "bar_2")
        XCTAssertNil(IndentEngine.identifierAt(text: t, caret: 12), "a bare number isn't an identifier")
        XCTAssertNil(IndentEngine.identifierAt(text: "  ", caret: 1), "whitespace")
        XCTAssertNil(IndentEngine.identifierAt(text: "", caret: 0))
    }

    // MARK: definitions & callers (the analyzer graph answering editor questions)

    private func seededModel() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("defs"))
        m.repo = RepoModel(root: "/r", files: [FileEntry(path: "a.py", loc: 30, bytes: 300),
                                               FileEntry(path: "b.py", loc: 30, bytes: 300)])
        func fn(_ name: String, _ path: String, _ start: Int) -> FunctionSymbol {
            FunctionSymbol(name: name, filePath: path, startLine: start, endLine: start + 5,
                           kind: .impure, isAsync: false, isExported: false)
        }
        let runA = fn("run", "a.py", 10), helper = fn("helper", "a.py", 20)
        let runB = fn("run", "b.py", 3), other = fn("other", "b.py", 12)
        m.functionsByFile = ["a.py": [runA, helper], "b.py": [runB, other]]
        m.callEdges = [CallEdge(fromID: helper.id, toID: runA.id),
                       CallEdge(fromID: other.id, toID: runA.id)]
        return m
    }

    func testJumpToDefinitionPrefersSameFileAndReveals() {
        let m = seededModel()
        XCTAssertTrue(m.jumpToDefinition(named: "run", from: "a.py"))
        XCTAssertEqual(m.rightTab, .code)
        XCTAssertEqual(m.selectedPath, "a.py", "the same-file candidate wins over b.py's run")
        XCTAssertEqual(m.document.revealTarget, .init(line: 10, match: "run", path: "a.py"))
        XCTAssertEqual(m.selectedFunction?.id, m.functionsByFile["a.py"]?.first?.id, "spotlight re-armed")
    }

    func testJumpToDefinitionAmbiguousListsAllAndUnknownExplains() {
        let m = seededModel()
        XCTAssertTrue(m.jumpToDefinition(named: "run", from: nil))   // no home file → jump to first, list both
        XCTAssertEqual(m.searchLabel, "Definitions of run (2)")
        XCTAssertEqual(m.searchResults.totalHits, 2)
        XCTAssertFalse(m.jumpToDefinition(named: "nope", from: "a.py"))
        XCTAssertTrue(m.mcpInfo?.contains("No definition of “nope”") ?? false)
    }

    func testFindCallersListsCallSites() {
        let m = seededModel()
        m.findCallers(named: "run", from: "a.py")
        XCTAssertEqual(m.rightTab, .search)
        XCTAssertEqual(m.searchLabel, "Callers of run (2)")
        XCTAssertEqual(m.searchResults.files.map(\.path), ["a.py", "b.py"], "helper (a.py) + other (b.py)")
        m.findCallers(named: "helper", from: "a.py")
        XCTAssertTrue(m.mcpInfo?.contains("No callers of “helper”") ?? false)
    }

    // MARK: the panel, eyeballable

    func testSearchPanelRendersResults() throws {
        let m = seededModel()
        m.searchQuery = "run"
        m.showSearchResults(.init(files: [.init(path: "a.py", hits: [.init(line: 10, column: 5, lineText: "def run(self):"),
                                                                     .init(line: 42, column: 9, lineText: "self.run()")]),
                                          .init(path: "b.py", hits: [.init(line: 3, column: 5, lineText: "def run(self):")])],
                                  totalHits: 3, truncated: false),
                            label: "Callers of run (3)")
        guard SnapshotHost.renderPNG(SearchPanel(model: m), size: NSSize(width: 340, height: 480),
                                     to: "/tmp/verbinal-search-panel.png") != nil
        else { throw XCTSkip("host cannot rasterize a bitmap") }
    }

    // MARK: the MCP surface

    /// open_file {line, match} lands exactly like a search-hit click (same revealInCode funnel).
    func testOpenFileWithLineRevealsLikeASearchHit() throws {
        let root = try repoDir(["m.py": "a\nb needle\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let m = AppModel(defaults: ephemeralDefaults("openfile-line"))
        m.repo = RepoModel(root: root, files: [FileEntry(path: "m.py", loc: 2, bytes: 12)])
        let reply = AppActions(model: m).openFile("m.py", line: 2, match: "needle")
        XCTAssertEqual(reply, "opened m.py at line 2, selecting “needle”")
        XCTAssertEqual(m.rightTab, .code)
        XCTAssertEqual(m.document.revealTarget, .init(line: 2, match: "needle", path: "m.py"))
    }

    /// find_definitions / find_callers: the ⌃⌘J/⌃⌘K data as JSON queries.
    func testDefinitionAndCallerTools() throws {
        let m = seededModel()
        let a = AppActions(model: m)
        let defs = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(a.findDefinitions("run").utf8)) as? [String: Any])
        XCTAssertEqual((defs["definitions"] as? [[String: Any]])?.count, 2)
        let callers = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(a.findCallersOf("run", from: "a.py").utf8)) as? [String: Any])
        XCTAssertEqual((callers["callers"] as? [[String: Any]])?.count, 2, "helper + other call a.py's run")
        XCTAssertEqual(a.findDefinitions("nope"), "no definition of nope in the analyzed repo")
    }

    /// set_autosave funnels to the SAME persisted pref the File menu toggles (and the document mirror).
    func testSetAutosaveParity() {
        let m = AppModel(defaults: ephemeralDefaults("autosave-mcp"))
        let a = AppActions(model: m)
        XCTAssertTrue(a.setAutosave(false).contains("OFF"))
        XCTAssertFalse(m.autosaveCodeEdits)
        XCTAssertFalse(m.document.autosaveEnabled, "the document mirror follows, exactly like the menu path")
        _ = a.setAutosave(true)
        XCTAssertTrue(m.document.autosaveEnabled)
    }

    func testSearchTextToolReturnsHitsJSON() throws {
        let root = try repoDir(["x.py": "alpha\nBETA\n", "y.py": "beta beta\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let m = AppModel(defaults: ephemeralDefaults("search-mcp"))
        m.repo = RepoModel(root: root, files: [FileEntry(path: "x.py", loc: 2, bytes: 12),
                                               FileEntry(path: "y.py", loc: 1, bytes: 10)])
        let a = AppActions(model: m)
        let reply = a.searchText("beta", caseSensitive: false, limit: nil)
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
        XCTAssertEqual(obj["totalHits"] as? Int, 2)
        let files = try XCTUnwrap(obj["files"] as? [[String: Any]])
        XCTAssertEqual(files.map { $0["path"] as? String }, ["x.py", "y.py"], "case-insensitive finds BETA too")
        XCTAssertEqual(a.searchText("x", caseSensitive: false, limit: nil),
                       ToolOutcome.fail("query too short — pass at least 2 characters"))
    }
}
