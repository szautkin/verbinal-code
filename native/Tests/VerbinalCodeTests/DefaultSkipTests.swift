import XCTest
@testable import VerbinalCode

/// The built-in DEFAULT skip-list: non-source dirs (every dot-dir, plus vendored / build / cache names) are
/// hidden from the board + code graph + bases by default — matched on the TOP-LEVEL path component only, so a
/// legitimately-named nested dir is never touched — and any of them can be shown again per-repo via an
/// `includedDirs` override. See AppModel.defaultSkipDirs / isDefaultSkipName / isFileExcluded.
final class DefaultSkipTests: XCTestCase {
    @MainActor private func makeModel(_ paths: [String]) -> AppModel {
        let m = AppModel(defaults: UserDefaults(suiteName: "defskip-\(UUID().uuidString)")!)
        m.repo = RepoModel(root: "/r", files: paths.map { FileEntry(path: $0, loc: 100, bytes: 2000) })
        m.functionsByFile = Dictionary(grouping: paths.map {
            FunctionSymbol(name: "fn", filePath: $0, startLine: 1, endLine: 20, kind: .impure, isAsync: false, isExported: true)
        }, by: { $0.filePath })
        return m
    }

    @MainActor func testIsDefaultSkipNamePolicy() {
        for d in [".github", ".husky", ".claude", ".venv", ".idea", "node_modules", "dist", "build",
                  "target", "vendor", "Pods", "__pycache__", "coverage"] {
            XCTAssertTrue(AppModel.isDefaultSkipName(d), "\(d) should be a default-skip")
        }
        for d in ["src", "lib", "app", "components", "docs", "tests", "test", "examples", "store", "public"] {
            XCTAssertFalse(AppModel.isDefaultSkipName(d), "\(d) should NOT be a default-skip (it can be real code)")
        }
    }

    @MainActor func testDefaultsDropDotDirsAndJunkFromAnalysis() {
        let m = makeModel(["src/a.ts", "src/b.ts", ".github/ci.yml", "node_modules/dep.js", "dist/out.js"])
        XCTAssertTrue(m.isFileExcluded(".github/ci.yml"))
        XCTAssertTrue(m.isFileExcluded("node_modules/dep.js"))
        XCTAssertTrue(m.isFileExcluded("dist/out.js"))
        XCTAssertFalse(m.isFileExcluded("src/a.ts"))
        XCTAssertEqual(m.analysisRepo?.files.count, 2, "only src/* survive the default skip-list")
        XCTAssertNil(m.codeGraph.node("dir:.github"))
        XCTAssertNil(m.codeGraph.node("dir:node_modules"))
        XCTAssertNotNil(m.codeGraph.node("dir:src"))
        XCTAssertFalse(m.basePartition.bases.contains { $0.id == "base:.github" || $0.id == "base:node_modules" },
                       "default-skipped dirs never become islands")
    }

    @MainActor func testMatchingIsTopLevelOnly() {
        // A legitimately-named NESTED dir is never touched — only the first path component is policed.
        let m = makeModel(["src/build/Button.tsx", "app/node_modules/x.js", "lib/dist/y.ts"])
        XCTAssertFalse(m.isFileExcluded("src/build/Button.tsx"), "nested 'build' is real source, kept")
        XCTAssertFalse(m.isFileExcluded("app/node_modules/x.js"), "nested node_modules kept (top-level only)")
        XCTAssertFalse(m.isFileExcluded("lib/dist/y.ts"))
        XCTAssertEqual(m.analysisRepo?.files.count, 3)
    }

    @MainActor func testRootLevelDotFileKept() {
        // A root dotFILE (no directory) is not an island — it stays. Only dot-DIRECTORIES are skipped.
        let m = makeModel(["src/a.ts", ".gitignore", ".env"])
        XCTAssertFalse(m.isFileExcluded(".gitignore"))
        XCTAssertFalse(m.isFileExcluded(".env"))
        XCTAssertEqual(m.analysisRepo?.files.count, 3)
    }

    @MainActor func testIncludedDirsOverrideShowsAndRehides() {
        let m = makeModel(["src/a.ts", ".github/ci.yml"])
        XCTAssertTrue(m.isFileExcluded(".github/ci.yml"), "hidden by default")
        XCTAssertEqual(m.analysisRepo?.files.count, 1)

        m.setDirExcluded(".github", false)                 // SHOW it (records an includedDirs override)
        XCTAssertFalse(m.isFileExcluded(".github/ci.yml"))
        XCTAssertTrue(m.overlay.includedDirs.contains(".github"))
        XCTAssertEqual(m.analysisRepo?.files.count, 2)
        XCTAssertNotNil(m.codeGraph.node("dir:.github"))
        XCTAssertFalse(m.isEffectivelySkipped(".github"))

        m.setDirExcluded(".github", true)                  // re-hide → override dropped, default applies again
        XCTAssertTrue(m.isFileExcluded(".github/ci.yml"))
        XCTAssertFalse(m.overlay.includedDirs.contains(".github"), "no leftover override")
        XCTAssertEqual(m.analysisRepo?.files.count, 1)
        XCTAssertTrue(m.isEffectivelySkipped(".github"))
    }

    @MainActor func testIncludedDirsRoundTrips() throws {
        let m = makeModel(["src/a.ts", ".github/ci.yml"])
        m.setDirExcluded(".github", false)
        let back = try JSONDecoder().decode(SceneOverlay.self, from: JSONEncoder().encode(m.overlay))
        XCTAssertEqual(back.includedDirs, [".github"], "includedDirs survives the overlay Codable round-trip")
    }
}
