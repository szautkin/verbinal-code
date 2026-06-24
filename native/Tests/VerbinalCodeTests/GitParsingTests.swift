import XCTest
@testable import VerbinalCode

/// The pure 0x1F / NUL git-output parsers (`GitParse`) against canned strings — the seam that lets the
/// GitMeta/GitTimeline/RepoLoader parsing be tested without shelling to git. The end-to-end live-git path
/// is still covered by HistoryTests + RepoWatcherIntegrationTests against a real temp repo.
final class GitParsingTests: XCTestCase {
    private let us = "\u{1f}"   // ASCII unit separator (0x1F)

    // MARK: lastCommit

    func testLastCommitParsesFieldsWithSpacesAndTabs() throws {
        // A real subject can contain spaces AND tabs — the 0x1F delimiter is what keeps the fields whole.
        let raw = "ab12cd3\("\u{1f}")Jane Doe\("\u{1f}")2026-06-17\("\u{1f}")fix:\tthe\tparser bug\n"
        let info = try XCTUnwrap(GitParse.lastCommit(raw))
        XCTAssertEqual(info.shortSHA, "ab12cd3")
        XCTAssertEqual(info.author, "Jane Doe")
        XCTAssertEqual(info.date, "2026-06-17")
        XCTAssertEqual(info.subject, "fix:\tthe\tparser bug")
    }

    func testLastCommitTakesOnlyFirstLine() throws {
        let raw = "h1\(us)a1\(us)d1\(us)s1\nh2\(us)a2\(us)d2\(us)s2\n"
        let info = try XCTUnwrap(GitParse.lastCommit(raw))
        XCTAssertEqual(info.shortSHA, "h1")
        XCTAssertEqual(info.subject, "s1")
    }

    func testLastCommitTooFewFieldsIsNil() {
        XCTAssertNil(GitParse.lastCommit("only\(us)three\(us)fields\n"))
    }

    func testLastCommitEmptyIsNil() {
        XCTAssertNil(GitParse.lastCommit(""))
        XCTAssertNil(GitParse.lastCommit("\n"))
    }

    // MARK: commits

    func testCommitsParsesMultipleNewestFirst() {
        let raw = """
        fullsha1\(us)short1\(us)Alice\(us)2026-06-17\(us)edit a
        fullsha2\(us)short2\(us)Bob\(us)2026-06-16\(us)add b
        fullsha3\(us)short3\(us)Carol\(us)2026-06-15\(us)add a
        """
        let commits = GitParse.commits(raw)
        XCTAssertEqual(commits.count, 3)
        XCTAssertEqual(commits.map { $0.subject }, ["edit a", "add b", "add a"])
        XCTAssertEqual(commits[0].sha, "fullsha1")
        XCTAssertEqual(commits[0].shortSHA, "short1")
        XCTAssertEqual(commits[0].author, "Alice")
        XCTAssertEqual(commits[0].date, "2026-06-17")
    }

    func testCommitsSkipsMalformedLine() {
        let raw = """
        full1\(us)short1\(us)Alice\(us)2026-06-17\(us)good one
        not enough fields here
        full2\(us)short2\(us)Bob\(us)2026-06-16\(us)another good one
        """
        let commits = GitParse.commits(raw)
        XCTAssertEqual(commits.map { $0.subject }, ["good one", "another good one"], "the malformed line is skipped")
    }

    // MARK: nulPaths

    func testNulPathsDedupsPreservingOrder() {
        let raw = "a.swift\u{0}b.swift\u{0}a.swift\u{0}c.swift\u{0}"
        XCTAssertEqual(GitParse.nulPaths(raw), ["a.swift", "b.swift", "c.swift"], "first occurrence wins, order preserved")
    }

    func testNulPathsKeepsNonASCIINames() {
        let raw = "café.swift\u{0}日本語.txt\u{0}café.swift\u{0}"
        XCTAssertEqual(GitParse.nulPaths(raw), ["café.swift", "日本語.txt"])
    }

    // MARK: injection through the seam

    /// A stub runner lets us drive `GitTimeline.commits` end-to-end through the seam without git.
    private struct StubGitRunner: GitRunning {
        let out: String?
        func run(_ args: [String]) -> String? { out }
    }

    func testTimelineParsesInjectedRunnerOutput() {
        let saved = GitTimeline.git
        defer { GitTimeline.git = saved }
        let canned = "fullA\(us)shortA\(us)Dev\(us)2026-06-20\(us)hello world"
        GitTimeline.git = StubGitRunner(out: canned)
        let commits = GitTimeline.commits(root: "/does/not/matter")
        XCTAssertEqual(commits.count, 1)
        XCTAssertEqual(commits[0].sha, "fullA")
        XCTAssertEqual(commits[0].subject, "hello world")
    }

    func testTimelineNilRunnerOutputYieldsEmpty() {
        let saved = GitTimeline.git
        defer { GitTimeline.git = saved }
        GitTimeline.git = StubGitRunner(out: nil)   // git missing / non-zero exit
        XCTAssertTrue(GitTimeline.commits(root: "/x").isEmpty)
        XCTAssertTrue(GitTimeline.affectedFiles(root: "/x", sha: "deadbeef").isEmpty)
    }
}
