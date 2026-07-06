import XCTest
@testable import VerbinalCode

/// "Skip directories": a user-chosen excluded dir is dropped from the code graph, the analysis repo, and the
/// bases clustering (so non-code dirs don't become islands) — persisted per-repo, and recoverable.
final class ExcludeDirsTests: XCTestCase {
    @MainActor private func makeModel() -> AppModel {
        let m = AppModel(defaults: UserDefaults(suiteName: "exclude-\(UUID().uuidString)")!)
        let paths = ["src/a", "src/b", "docs/x", "docs/y", ".agents/t1", ".agents/t2"]
        m.repo = RepoModel(root: "/r", files: paths.map { FileEntry(path: $0 + ".ts", loc: 100, bytes: 2000) })
        m.functionsByFile = Dictionary(grouping: paths.map {
            FunctionSymbol(name: "fn", filePath: $0 + ".ts", startLine: 1, endLine: 20, kind: .impure, isAsync: false, isExported: true)
        }, by: { $0.filePath })
        m.callEdges = [CallEdge(fromID: "src/a.ts#fn#0", toID: "src/b.ts#fn#0")]
        return m
    }

    @MainActor func testExcludeDropsDirFromGraph() {
        let m = makeModel()
        XCTAssertNotNil(m.codeGraph.node("dir:docs"), "docs present before skipping (not a default-skip)")
        XCTAssertNil(m.codeGraph.node("dir:.agents"), "dot-dirs are hidden by the built-in default skip-list")

        m.setDirExcluded("docs", true)
        XCTAssertNil(m.codeGraph.node("dir:docs"), "skipped dir is dropped from the code graph")
        XCTAssertNil(m.codeGraph.node("file:docs/x.ts"))
        XCTAssertTrue(m.isFileExcluded("docs/x.ts"), "user-skipped")
        XCTAssertTrue(m.isFileExcluded(".agents/t1.ts"), "default-skipped")
        XCTAssertFalse(m.isFileExcluded("src/a.ts"))
        XCTAssertEqual(Set((m.analysisRepo?.files ?? []).map(\.path)), ["src/a.ts", "src/b.ts"], "exactly src/a and src/b remain (docs skipped by user, .agents by default)")
        XCTAssertEqual(m.displayRepo?.files.count, 2, "and on the board")

        m.setDirExcluded("docs", false)                       // un-skip restores it
        XCTAssertNotNil(m.codeGraph.node("dir:docs"))
        XCTAssertEqual(m.analysisRepo?.files.count, 4, ".agents stays hidden (still a default)")
    }

    @MainActor func testSkippableDirsListsTopLevelPlusExcludedState() {
        let m = makeModel()
        let before = m.skippableDirs()
        XCTAssertEqual(Set(before.map { $0.dir }), [".agents", "docs", "src"])
        XCTAssertEqual(before.first { $0.dir == ".agents" }?.excluded, true, "dot-dir hidden by default")
        XCTAssertEqual(before.first { $0.dir == "docs" }?.excluded, false)
        XCTAssertEqual(before.first { $0.dir == "src" }?.excluded, false)
        m.setDirExcluded("docs", true)
        XCTAssertTrue(m.skippableDirs().first { $0.dir == "docs" }?.excluded ?? false)
    }

    @MainActor func testExcludePersistsAndRoundTrips() throws {
        let m = makeModel()
        m.setDirExcluded("docs", true)
        XCTAssertTrue(m.overlay.excludedDirs.contains("docs"))
        let back = try JSONDecoder().decode(SceneOverlay.self, from: JSONEncoder().encode(m.overlay))
        XCTAssertEqual(back.excludedDirs, ["docs"], "excludedDirs survives the overlay Codable round-trip")
    }
}
