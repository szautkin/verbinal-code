import XCTest
import TestSupport
@testable import VerbinalCode

/// The clean-Mac story: NO git (App Store machines ship without the Command Line Tools) — the app
/// must open any folder of code via the walk fallback, skip dependency junk, report walk-mode and
/// truncation, and keep the watcher's membership oracle working.
@MainActor
final class GitlessModeTests: XCTestCase {

    /// A GitRunning that answers like a Mac with no CLT: every invocation fails.
    private struct NoGit: GitRunning {
        func run(_ args: [String]) -> String? { nil }
    }

    private var savedGit: GitRunning!
    override func setUp() {
        super.setUp()
        savedGit = RepoLoader.git
        RepoLoader.git = NoGit()
    }
    override func tearDown() {
        RepoLoader.git = savedGit
        super.tearDown()
    }

    private func folder(_ files: [String: String]) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gitless-\(UUID().uuidString)")
        for (path, contents) in files {
            let url = dir.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
        }
        return dir.path
    }

    func testWalkLoadsAPlainFolderAndSkipsJunk() throws {
        let root = try folder([
            "src/app.py": "print(1)\n",
            "src/util.py": "x = 1\n",
            "README.md": "hi\n",
            "node_modules/lib/index.js": "junk\n",
            "build/out.o": "junk\n",
            ".hidden/secret.txt": "junk\n",
            "sub/__pycache__/a.pyc": "junk\n",
        ])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let outcome = try XCTUnwrap(RepoLoader.loadOutcome(root: root))
        XCTAssertTrue(outcome.viaWalk)
        XCTAssertFalse(outcome.truncated)
        XCTAssertEqual(outcome.model.files.map(\.path), ["README.md", "src/app.py", "src/util.py"],
                       "sorted; node_modules/build/__pycache__/dot-dirs all skipped")
        XCTAssertEqual(outcome.model.files.first { $0.path == "src/app.py" }?.loc, 1, "LOC still counted")

        // The watcher's membership oracle rides the same fallback.
        XCTAssertEqual(RepoLoader.trackedPaths(root: root).sorted(),
                       ["README.md", "src/app.py", "src/util.py"])
    }

    func testWalkTruncationIsReportedNotSilent() throws {
        var files: [String: String] = [:]
        for i in 0..<12 { files["f\(String(format: "%02d", i)).py"] = "x = \(i)\n" }
        let root = try folder(files)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let outcome = try XCTUnwrap(RepoLoader.loadOutcome(root: root, maxFiles: 10))
        XCTAssertTrue(outcome.truncated, "the folder has more than maxFiles — the UI must say so")
        XCTAssertEqual(outcome.model.files.count, 10)
        XCTAssertNil(RepoLoader.loadOutcome(root: root + "/does-not-exist"), "unreadable → nil, no crash")
    }

    func testExplicitRepoArgFallsBackToTheLiteralDirectory() throws {
        let root = try folder(["a.py": "x\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        // resolveRepoRoot reads CommandLine/env — test the underlying pieces instead:
        XCTAssertNil(RepoLoader.gitToplevel(of: root), "no git → no toplevel")
        let outcome = RepoLoader.loadOutcome(root: root)
        XCTAssertEqual(outcome?.viaWalk, true, "…but the folder still opens")
    }

    func testDroppedPlainFolderOpensInWalkMode() throws {
        let root = try folder(["main.swift": "let a = 1\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let m = AppModel(defaults: ephemeralDefaults("gitless-drop"))
        m.openDroppedFolder(URL(fileURLWithPath: root))
        // openRepoFromUI loads asynchronously; poll briefly for the repo to land.
        let deadline = Date().addingTimeInterval(5)
        while m.repo == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(m.repo?.files.map(\.path), ["main.swift"], "any folder of code is a valid drop")
    }

    /// Git present and the folder IS an empty git repo → refuse (walking would show ignored files).
    func testEmptyGitRepoStillRefusesWalk() throws {
        struct EmptyGit: GitRunning { func run(_ args: [String]) -> String? { "" } }
        RepoLoader.git = EmptyGit()
        let root = try folder(["ignored.log": "x\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: root + "/.git", withIntermediateDirectories: true)
        XCTAssertNil(RepoLoader.loadOutcome(root: root),
                     "an all-ignored git repo must NOT silently fall back to showing ignored files")
    }
}
