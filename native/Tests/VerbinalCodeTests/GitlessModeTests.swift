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
        XCTAssertEqual(RepoLoader.trackedPaths(root: root, maxFiles: AppModel.defaultFileLimit).sorted(),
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
    /// The WATCHER's membership oracle must agree — a `.gitignore *` edit used to flip workingPaths
    /// into walk mode and resurrect every file the loader refused.
    func testEmptyGitRepoStillRefusesWalk() throws {
        struct EmptyGit: GitRunning { func run(_ args: [String]) -> String? { "" } }
        RepoLoader.git = EmptyGit()
        let root = try folder(["ignored.log": "x\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: root + "/.git", withIntermediateDirectories: true)
        XCTAssertNil(RepoLoader.loadOutcome(root: root),
                     "an all-ignored git repo must NOT silently fall back to showing ignored files")
        XCTAssertEqual(RepoLoader.workingPaths(root: root), [],
                       "the watcher's oracle mirrors the refusal — no walk resurrection")
    }

    /// The truncation slice is the LEXICOGRAPHICALLY-FIRST maxFiles — deterministic across
    /// relaunches, and adding UNRELATED later-sorting files must not swap out earlier ones
    /// (enumerator-order cuts picked a filesystem-hash-order subset that flapped).
    func testWalkTruncationSliceIsDeterministic() throws {
        var files: [String: String] = [:]
        for i in 0..<15 { files[String(format: "f%02d.py", i)] = "x\n" }
        let root = try folder(files)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let first = RepoLoader.walk(root: root, maxFiles: 10)
        XCTAssertEqual(first.paths, (0..<10).map { String(format: "f%02d.py", $0) },
                       "the first 10 by NAME, not by hash order")
        for i in 0..<10 {   // later-sorting arrivals must not displace the chosen slice
            try "y\n".write(toFile: root + "/zz-new-\(i).py", atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(RepoLoader.walk(root: root, maxFiles: 10).paths, first.paths,
                       "membership is stable when unrelated files appear")
    }

    /// Permission-denied subtrees are COUNTED (the UI announces them), never silently omitted.
    func testWalkCountsUnreadableDirs() throws {
        let root = try folder(["ok.py": "x\n", "locked/secret.py": "x\n"])
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root + "/locked")
            try? FileManager.default.removeItem(atPath: root)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root + "/locked")
        let walked = RepoLoader.walk(root: root)
        XCTAssertEqual(walked.paths, ["ok.py"])
        XCTAssertEqual(walked.unreadableDirs, 1, "the denied subtree is reported, not swallowed")
    }

    /// `bin/` and `vendor/` are real, tracked source in countless repos — the junk skip-list must
    /// not hide them (review catch: wrongly hiding code is worse than showing junk).
    func testWalkKeepsBinAndVendorSource() throws {
        let root = try folder(["bin/setup.sh": "x\n", "vendor/lib.go": "x\n", "node_modules/j/x.js": "junk\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        XCTAssertEqual(RepoLoader.walk(root: root).paths, ["bin/setup.sh", "vendor/lib.go"])
    }
}
