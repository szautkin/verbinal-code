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
        XCTAssertEqual(m.document.revealTarget, .init(line: 3, match: "needle"))
    }

    // MARK: the MCP surface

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
                       "query too short — pass at least 2 characters")
    }
}
