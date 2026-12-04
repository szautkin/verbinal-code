import XCTest
@testable import VerbinalCode
import TestSupport

/// GIT-01: what is in flight in the working tree, file by file and function by function.
final class GitWorkingStateTests: XCTestCase {
    func testPorcelainV2Statuses() {
        let raw = [
            "1 .M N... 100644 100644 100644 aaa bbb src/Edited.swift",
            "1 M. N... 100644 100644 100644 aaa bbb src/Staged.swift",
            "1 MM N... 100644 100644 100644 aaa bbb src/Both Ways.swift",
            "2 R. N... 100644 100644 100644 aaa bbb R100 src/New Name.swift", "src/Old.swift",
            "u UU N... 100644 100644 100644 100644 aaa bbb ccc src/Conflict.swift",
            "? notes/new.md",
        ].joined(separator: "\0") + "\0"
        let s = GitWorkingReader.parseStatus(raw)
        XCTAssertEqual(s["src/Edited.swift"], .init(staged: false, unstaged: true))
        XCTAssertEqual(s["src/Staged.swift"], .init(staged: true, unstaged: false))
        XCTAssertEqual(s["src/Both Ways.swift"], .init(staged: true, unstaged: true), "paths keep their spaces")
        XCTAssertEqual(s["src/New Name.swift"], .init(staged: true, unstaged: false))
        XCTAssertNil(s["src/Old.swift"], "a rename's old path is not a file on the board")
        XCTAssertEqual(s["src/Conflict.swift"]?.unstaged, true)
        XCTAssertEqual(s["notes/new.md"], .init(untracked: true))
    }

    func testHunksGiveTheNewSidesLines() {
        let raw = """
        diff --git a/src/A.swift b/src/A.swift
        --- a/src/A.swift
        +++ b/src/A.swift
        @@ -10,0 +11,3 @@ func a()
        +x
        @@ -40 +43 @@
        -y
        +z
        @@ -50,2 +52,0 @@
        diff --git a/gone.swift b/gone.swift
        --- a/gone.swift
        +++ /dev/null
        @@ -1,4 +0,0 @@
        """
        let h = GitWorkingReader.parseHunks(raw)
        XCTAssertEqual(h["src/A.swift"], [11...13, 43...43, 52...52], "added, changed, and a deletion's spot")
        XCTAssertNil(h["gone.swift"], "a deleted file has no new side")
    }

    func testFunctionsChangeWhenAHunkTouchesThem() {
        func fn(_ name: String, _ a: Int, _ b: Int) -> FunctionSymbol {
            FunctionSymbol(name: name, filePath: "src/A.swift", startLine: a, endLine: b, kind: .impure, isAsync: false, isExported: true)
        }
        let fns = ["src/A.swift": [fn("parse", 1, 20), fn("emit", 21, 40), fn("quiet", 41, 60)],
                   "src/New.swift": [FunctionSymbol(name: "x", filePath: "src/New.swift", startLine: 1, endLine: 3, kind: .pure, isAsync: false, isExported: true)]]
        let state = GitWorkingReader.combine(
            status: ["src/A.swift": .init(staged: true, unstaged: true), "src/New.swift": .init(untracked: true)],
            unstagedHunks: ["src/A.swift": [5...6, 30...30]], stagedHunks: ["src/A.swift": [25...26]], functionsByFile: fns)
        XCTAssertEqual(state.files["src/A.swift"], .partial)
        XCTAssertEqual(state.functions[fns["src/A.swift"]![0].id], .unstaged)
        XCTAssertEqual(state.functions[fns["src/A.swift"]![1].id], .partial, "a staged hunk and an edit after it")
        XCTAssertNil(state.functions[fns["src/A.swift"]![2].id], "untouched lines don't glow")
        XCTAssertEqual(state.functions[fns["src/New.swift"]![0].id], .untracked)
        XCTAssertEqual(state.glowCodes["file:src/New.swift"], GitChange.untracked.glowCode)
    }

    /// Against a real repository: an edit, a staged file and a new one.
    func testAgainstARealWorkingTree() throws {
        guard SystemGitRunner.isAvailable else { throw XCTSkip("git is not installed") }
        let dir = try TempDir.make("verbinal-gitwork")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let write = { (p: String, s: String) in try s.write(toFile: dir + "/" + p, atomically: true, encoding: .utf8) }
        TestGit.git(["init", "-q"], in: dir)
        TestGit.git(["config", "user.email", "qa@example.invalid"], in: dir); TestGit.git(["config", "user.name", "QA"], in: dir)
        try write("a.swift", "func one() {\n  1\n}\nfunc two() {\n  2\n}\n")
        try write("b.swift", "let b = 1\n")
        TestGit.git(["add", "."], in: dir); TestGit.git(["commit", "-qm", "base"], in: dir)
        try write("a.swift", "func one() {\n  1\n}\nfunc two() {\n  20\n}\n")   // edit two()
        try write("b.swift", "let b = 2\n"); TestGit.git(["add", "b.swift"], in: dir)  // staged
        try write("c.swift", "let c = 3\n")                                        // new
        let fns = ["a.swift": [FunctionSymbol(name: "one", filePath: "a.swift", startLine: 1, endLine: 3, kind: .pure, isAsync: false, isExported: true),
                               FunctionSymbol(name: "two", filePath: "a.swift", startLine: 4, endLine: 6, kind: .pure, isAsync: false, isExported: true)]]
        let s = try XCTUnwrap(GitWorkingReader.read(root: dir, functionsByFile: fns))
        XCTAssertEqual(s.files, ["a.swift": .unstaged, "b.swift": .staged, "c.swift": .untracked])
        XCTAssertEqual(s.functions, [fns["a.swift"]![1].id: .unstaged], "only two() changed")
    }
}

/// GIT-03/04: what the board glows with, and the glow over MCP.
@MainActor
final class GitGlowControlTests: XCTestCase {
    func testHistoryReplacesTheWorkingTreeAndOffIsOff() {
        var w = GitWorkingState(); w.files = ["a.swift": .unstaged]
        XCTAssertEqual(GitGlowStyle.boardCodes(history: [], working: w, style: .default), ["file:a.swift": 1])
        XCTAssertEqual(GitGlowStyle.boardCodes(history: ["b.swift"], working: w, style: .default), ["file:b.swift": historyGlowCode],
                       "a commit picked in History is what glows while it is up")
        var off = GitGlowStyle.default; off.enabled = false
        XCTAssertEqual(GitGlowStyle.boardCodes(history: [], working: w, style: off), [:])
        XCTAssertEqual(GitGlowStyle.boardCodes(history: ["b.swift"], working: w, style: off).count, 1, "History shows even with the glow off")
    }

    func testTheStyleRoundTripsThroughSettingsAndDefaultsLeaveNoTrace() {
        let d = ephemeralDefaults("gitglow")
        var g = GitGlowStyle.default; g.stagedHex = "#22C55E"; g.breathe = false
        g.save(d)
        XCTAssertEqual(GitGlowStyle.load(d), g)
        GitGlowStyle.default.save(d)
        XCTAssertNil(d.object(forKey: GitGlowStyle.defaultsKey), "defaults are not written")
    }

    func testTheMCPToolsReadAndTune() {
        let m = AppModel(defaults: ephemeralDefaults("gitglow-m"), autoLoadOnInit: false, liveWatcher: false)
        m.repo = RepoModel(root: NSTemporaryDirectory(), files: [FileEntry(path: "a.swift", loc: 5, bytes: 50)])
        m.gitWorking = { var w = GitWorkingState(); w.files = ["a.swift": .partial]; return w }()
        let a = AppActions(model: m)
        let status = a.getGitStatus()
        XCTAssertTrue(status.contains("\"state\":\"partial\"") || status.contains("partial"), status)
        XCTAssertTrue(a.setGitGlow(["on": false]).contains("off"))
        XCTAssertFalse(m.gitGlow.enabled)
        _ = a.setGitGlow(["reset": true])
        XCTAssertEqual(m.gitGlow, .default)
    }

    /// QA2-06a: an assistant sets each state's colour, as the person can in Settings — and a bad one changes nothing.
    @MainActor
    func testSetGitGlowSetsColoursAndABadOneChangesNothing() throws {
        let m = AppModel(defaults: ephemeralDefaults("gitglow-colors"), autoLoadOnInit: false, liveWatcher: false)
        let a = AppActions(model: m)
        XCTAssertFalse(a.setGitGlow(["colors": ["staged": "#22c55e", "new": "#38BDF8"]]).hasPrefix(ToolOutcome.fail("")))
        XCTAssertEqual(m.gitGlow.stagedHex, "#22C55E")
        XCTAssertEqual(m.gitGlow.untrackedHex, "#38BDF8")
        XCTAssertEqual(m.gitGlow.unstagedHex, GitGlowStyle.default.unstagedHex, "a colour not named is left alone")
        let before = m.gitGlow
        for bad: [String: Any] in [["colors": ["staged": "green"]], ["colors": ["staged": "#22C55E", "ignored": "#000000"]],
                                   ["colors": ["staged": 3]], ["colors": "#22C55E"], ["colors": ["unstaged": "#22C55E80"]]] {
            let r = a.setGitGlow(bad.merging(["on": false]) { x, _ in x })
            XCTAssertTrue(r.hasPrefix(ToolOutcome.fail("")), "\(bad) → \(r)")
            XCTAssertEqual(m.gitGlow, before, "nothing changed for \(bad), not even `on`")
        }
        // Through the server's own argument check, a colour where a switch is expected is refused too.
        let schema = try XCTUnwrap(VerbinalTools.all(model: m).first { $0.name == "set_git_glow" }?.inputSchema)
        XCTAssertNotNil(MCPServer.invalidArgument(["staged": "#22C55E"], schema: schema))
        XCTAssertNil(MCPServer.invalidArgument(["colors": ["staged": "#22C55E"]], schema: schema))
    }
}

