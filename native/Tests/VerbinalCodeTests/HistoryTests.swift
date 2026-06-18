import XCTest
@testable import VerbinalCode

/// The CodeWorld History timeline: commit listing, per-commit affected files, and reconstructing a
/// commit's tree — against a real temp git repo with a known commit sequence.
final class HistoryTests: XCTestCase {
    @discardableResult
    private func git(_ args: [String], _ dir: String) -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir] + args
        p.standardOutput = Pipe(); p.standardError = Pipe()
        try? p.run(); p.waitUntilExit(); return p.terminationStatus
    }
    private func write(_ dir: String, _ rel: String, _ s: String) throws {
        try s.write(toFile: dir + "/" + rel, atomically: true, encoding: .utf8)
    }

    /// init → commit "add a" (a.swift) → "add b" (b.swift) → "edit a" (a.swift changed).
    private func makeRepo() throws -> String {
        let dir = NSTemporaryDirectory() + "verbinal-hist-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        XCTAssertEqual(git(["init", "-q"], dir), 0, "git must be available")
        git(["config", "user.email", "t@t.test"], dir); git(["config", "user.name", "Tester"], dir)
        try write(dir, "a.swift", "func a() { return 1 }\n"); git(["add", "."], dir); git(["commit", "-q", "-m", "add a"], dir)
        try write(dir, "b.swift", "func b() {}\n"); git(["add", "."], dir); git(["commit", "-q", "-m", "add b"], dir)
        try write(dir, "a.swift", "func a() { return 2 }\n"); git(["add", "."], dir); git(["commit", "-q", "-m", "edit a"], dir)
        return dir
    }

    func testCommitsAndAffectedFilesAndReconstruction() throws {
        let dir = try makeRepo(); defer { try? FileManager.default.removeItem(atPath: dir) }

        let commits = GitTimeline.commits(root: dir)
        XCTAssertEqual(commits.count, 3)
        XCTAssertEqual(commits.map { $0.subject }, ["edit a", "add b", "add a"], "newest first")

        // Each commit's touched files (the root commit lists all of its files via --root).
        XCTAssertEqual(Set(GitTimeline.affectedFiles(root: dir, sha: commits[0].sha)), ["a.swift"])
        XCTAssertEqual(Set(GitTimeline.affectedFiles(root: dir, sha: commits[1].sha)), ["b.swift"])
        XCTAssertEqual(Set(GitTimeline.affectedFiles(root: dir, sha: commits[2].sha)), ["a.swift"], "root commit via --root")

        // Reconstruct the tree at the FIRST commit → only a.swift; at HEAD → a.swift + b.swift.
        let firstDir = try XCTUnwrap(GitTimeline.extractCommit(root: dir, sha: commits[2].sha))
        defer { try? FileManager.default.removeItem(at: firstDir) }
        XCTAssertEqual(Set(RepoLoader.filesInDirectory(firstDir.path).map { $0.path }), ["a.swift"])

        let headDir = try XCTUnwrap(GitTimeline.extractCommit(root: dir, sha: commits[0].sha))
        defer { try? FileManager.default.removeItem(at: headDir) }
        let head = RepoLoader.filesInDirectory(headDir.path)
        XCTAssertEqual(Set(head.map { $0.path }), ["a.swift", "b.swift"])
        XCTAssertTrue(head.allSatisfy { $0.loc >= 1 && $0.bytes > 0 }, "stat (LOC/bytes) reconstructed from the extracted tree")
    }

    @MainActor
    func testSelectCommitSetsSelectionImmediately() {
        let m = AppModel.shared
        let saved = (m.selectedCommit, m.commitAffectedFiles, m.highlightedFiles)
        defer { m.selectedCommit = saved.0; m.commitAffectedFiles = saved.1; m.highlightedFiles = saved.2 }
        let c = Commit(sha: "deadbeefcafef00d", shortSHA: "deadbee", author: "x", date: "2026-06-17", subject: "x")
        m.selectCommit(c)
        XCTAssertEqual(m.selectedCommit, c)
        m.clearCommitSelection()
        XCTAssertNil(m.selectedCommit)
        XCTAssertTrue(m.highlightedFiles.isEmpty)
    }
}
