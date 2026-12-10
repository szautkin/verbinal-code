// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import TestSupport
@testable import VerbinalCode

/// Optimization plan Phase C — git in proportion to what changed: a big repo lists from its index and finds untracked
/// files after the board is up; the watcher never walks the tree; the git glow diffs only what it lights.
final class GitProportionTests: XCTestCase {
    private var dir: String!
    override func setUpWithError() throws {
        dir = try TempDir.make("verbinal-gitprop-")
        addTeardownBlock { [dir] in try? FileManager.default.removeItem(atPath: dir!) }
        XCTAssertEqual(TestGit.git(["init", "-q"], in: dir), 0, "git must be available")
        for f in ["a.swift", "b.swift", "c.swift"] { try write(f, "func \(f.dropLast(6))() {}\n") }
        try write(".gitignore", "build/\n")
        XCTAssertEqual(TestGit.git(["add", "."], in: dir), 0)
        TestGit.git(["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "init"], in: dir)
        try write("new.swift", "func new() {}\n")        // untracked, not ignored
        try write("build/out.swift", "func out() {}\n")  // ignored
    }
    private func write(_ rel: String, _ text: String) throws {
        let full = dir + "/" + rel
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: full, atomically: true, encoding: .utf8)
    }

    /// C1: past the threshold, the open lists the index alone and says untracked files are still to come; they are
    /// found after, and an ignored file never is.
    func testABigRepoOpensFromItsIndexAndFindsUntrackedFilesAfter() throws {
        let big = try XCTUnwrap(RepoLoader.loadOutcome(root: dir, maxFiles: 100, deferAbove: 1))
        XCTAssertTrue(big.untrackedPending)
        XCTAssertEqual(Set(big.model.files.map(\.path)), [".gitignore", "a.swift", "b.swift", "c.swift"])
        XCTAssertEqual(RepoLoader.untrackedPaths(root: dir), ["new.swift"])
        let small = try XCTUnwrap(RepoLoader.loadOutcome(root: dir, maxFiles: 100))
        XCTAssertFalse(small.untrackedPending, "a small repo lists everything at once, as ever")
        XCTAssertTrue(small.model.files.contains { $0.path == "new.swift" })
        XCTAssertFalse(small.model.files.contains { $0.path.hasPrefix("build/") })
    }

    /// C1: the watcher's set for a big repo — the index, the untracked files already shown that are still there, and
    /// changed paths that exist and aren't ignored — without walking the tree.
    func testTheWatcherKnowsABigReposFilesWithoutWalkingTheTree() throws {
        try write("later.swift", "func later() {}\n")
        try write("build/also.swift", "x\n")
        try FileManager.default.removeItem(atPath: dir + "/new.swift")
        let paths = try XCTUnwrap(RepoLoader.watcherPaths(root: dir, maxFiles: 100,
                                                          known: [".gitignore", "a.swift", "b.swift", "c.swift", "new.swift"],
                                                          changed: ["later.swift", "build/also.swift", "new.swift"], deferAbove: 1))
        XCTAssertEqual(Set(paths), [".gitignore", "a.swift", "b.swift", "c.swift", "later.swift"],
                       "a deleted untracked file goes, a new one comes, an ignored one never does")
        XCTAssertNil(RepoLoader.watcherPaths(root: dir, maxFiles: 100, known: [], changed: []), "a small repo lists in full")
    }

    /// C3: the glow's diff runs for changed files with functions only — and not at all for a clean tree.
    func testTheGitGlowDiffsOnlyWhatItLights() {
        final class Recorder: GitRunning, @unchecked Sendable {
            var calls: [[String]] = []
            let status: String
            init(status: String) { self.status = status }
            func run(_ args: [String]) -> String? {
                calls.append(args)
                if args.contains("status") { return status }
                return ""
            }
        }
        let fns = ["a.swift": [FunctionSymbol(name: "a", filePath: "a.swift", startLine: 1, endLine: 1, kind: .pure, isAsync: false, isExported: false)]]
        let clean = Recorder(status: "")
        _ = GitWorkingReader.read(root: "/r", functionsByFile: fns, git: clean)
        XCTAssertFalse(clean.calls.contains { $0.contains("diff") }, "nothing changed: no diff at all")

        // a.swift modified (has functions), README.md modified (none): only a.swift is diffed.
        let changed = Recorder(status: "1 .M N... 100644 100644 100644 abc abc a.swift\u{0}1 .M N... 100644 100644 100644 abc abc README.md\u{0}")
        _ = GitWorkingReader.read(root: "/r", functionsByFile: fns, fastGit: true, git: changed)
        let diffs = changed.calls.filter { $0.contains("diff") }
        XCTAssertEqual(diffs.count, 1)
        XCTAssertEqual(diffs.first.map { Array($0.suffix(2)) }, ["--", "a.swift"])
        XCTAssertTrue(changed.calls.first { $0.contains("status") }?.contains("core.fsmonitor=true") == true,
                      "faster git, when the person turned it on, rides the status call")
    }

    @MainActor
    func testFasterGitIsTheRepositorysOwnChoice() {
        let m = AppModel(defaults: ephemeralDefaults("faster-git"), autoLoadOnInit: false, liveWatcher: false)
        XCTAssertFalse(m.fasterGit("/r/one"))
        m.setFasterGit(true, for: "/r/one")
        XCTAssertTrue(m.fasterGit("/r/one"))
        XCTAssertFalse(m.fasterGit("/r/two"), "one repository's choice is not another's")
        m.setFasterGit(false, for: "/r/one")
        XCTAssertFalse(m.fasterGit("/r/one"))
    }
}
