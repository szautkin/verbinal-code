import XCTest
import TestSupport
@testable import VerbinalCode

/// The move-function refactor: clean excision (no blank-line crater), one-blank-line landings,
/// new-file targets, buffer-awareness, and the edit-gated MCP preview/apply flow.
@MainActor
final class MoveFunctionTests: XCTestCase {

    private let source = """
    import os


    def keep():
        return 1


    def mover(x):
        y = x + 1
        return y


    def tail():
        return 3
    """

    func testPlanExcisesCleanlyAndLandsAtEnd() throws {
        let target = "def existing():\n    pass\n"
        let plan = try MoveFunction.plan(name: "mover", lines: 8...10,
                                         sourcePath: "a.py", sourceText: source + "\n",
                                         targetPath: "b.py", targetText: target, at: .end).get()
        XCTAssertEqual(plan.movedText, "def mover(x):\n    y = x + 1\n    return y\n")
        XCTAssertFalse(plan.newSourceText.contains("mover"), "gone from the source")
        XCTAssertTrue(plan.newSourceText.contains("    return 1\n\ndef tail():"),
                      "the SEAM collapses to one blank line (the file's own PEP-8 double blanks elsewhere stay)")
        XCTAssertTrue(plan.newSourceText.contains("def keep():"), "neighbors intact")
        XCTAssertTrue(plan.newSourceText.contains("def tail():"))
        XCTAssertEqual(plan.newTargetText,
                       "def existing():\n    pass\n\ndef mover(x):\n    y = x + 1\n    return y\n",
                       "one blank line separates the arrival from existing code")
        XCTAssertEqual(plan.targetInsertLine, 4)
    }

    func testPlanIntoEmptyFileAndAfterLine() throws {
        let empty = try MoveFunction.plan(name: "mover", lines: 8...10,
                                          sourcePath: "a.py", sourceText: source + "\n",
                                          targetPath: "new.py", targetText: "", at: .end).get()
        XCTAssertEqual(empty.newTargetText, "def mover(x):\n    y = x + 1\n    return y\n",
                       "an empty file starts with the block — no leading blank line")
        XCTAssertEqual(empty.targetInsertLine, 1)

        let top = try MoveFunction.plan(name: "mover", lines: 8...10,
                                        sourcePath: "a.py", sourceText: source + "\n",
                                        targetPath: "b.py", targetText: "x = 1\n", at: .afterLine(0)).get()
        XCTAssertTrue(top.newTargetText.hasPrefix("def mover(x):"), "afterLine 0 = the very top")
        XCTAssertTrue(top.newTargetText.hasSuffix("\nx = 1\n"), "…with a blank line before what follows")
    }

    /// The only untested Position branch: a MID-FILE afterLine landing — blank-line seams on both
    /// sides and an exact targetInsertLine (revealInCode navigates to it).
    func testPlanAfterLineMidFile() throws {
        let plan = try MoveFunction.plan(name: "mover", lines: 8...10,
                                         sourcePath: "a.py", sourceText: source + "\n",
                                         targetPath: "b.py", targetText: "x = 1\ny = 2\n",
                                         at: .afterLine(1)).get()
        XCTAssertEqual(plan.newTargetText, "x = 1\n\ndef mover(x):\n    y = x + 1\n    return y\n\ny = 2\n")
        XCTAssertEqual(plan.targetInsertLine, 3)
    }

    func testPlanFailures() {
        XCTAssertEqual(unwrapFailure(MoveFunction.plan(name: "f", lines: 1...2, sourcePath: "a.py",
                                                 sourceText: "x\n", targetPath: "a.py",
                                                 targetText: "x\n", at: .end)), .samePath)
        XCTAssertEqual(unwrapFailure(MoveFunction.plan(name: "f", lines: 99...101, sourcePath: "a.py",
                                                 sourceText: "one\ntwo\n", targetPath: "b.py",
                                                 targetText: "", at: .end)), .badRange,
                       "a stale line range (analysis drift) refuses rather than moving the wrong lines")
    }

    // MARK: model orchestration (buffer-aware, new-file capable)

    private func repoModel(_ files: [String: String]) throws -> (AppModel, String) {
        try makeRepoModel(files, defaultsKey: "movefn")
    }

    func testMoveFunctionAcrossDiskFilesAndIntoNewSubdir() throws {
        let src = "def work(a):\n    return a\n\ndef stay():\n    pass\n"
        let (m, root) = try repoModel(["src.py": src])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let work = fnSymbol("work", path: "src.py", lines: 1...2)
        m.functionsByFile = ["src.py": [work]]

        let reply = m.moveFunction(named: "work", to: "pkg/util.py")
        XCTAssertEqual(reply, "moved work: src.py → pkg/util.py at line 1")
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/src.py"), encoding: .utf8),
                       "def stay():\n    pass\n", "excised cleanly")
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/pkg/util.py"), encoding: .utf8),
                       "def work(a):\n    return a\n", "the new file (and its directory) were created")
    }

    func testMoveRespectsOpenDirtyBuffer() throws {
        let (m, root) = try repoModel(["open.py": "def gone(): pass\n", "t.py": "x = 1\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        m.document.load(path: "open.py", root: root)
        m.document.markEdited("# fresh comment\ndef gone(): pass\n")   // dirty buffer: fn now on line 2
        let gone = fnSymbol("gone", path: "open.py", lines: 2...2)
        m.functionsByFile = ["open.py": [gone]]

        let reply = m.moveFunction(named: "gone", to: "t.py")
        XCTAssertTrue(reply.hasPrefix("moved gone"), reply)
        XCTAssertEqual(m.document.text, "# fresh comment\n", "the DIRTY BUFFER was the source of truth")
        XCTAssertTrue(try String(contentsOf: URL(fileURLWithPath: root + "/t.py"), encoding: .utf8)
            .hasSuffix("def gone(): pass\n"))
    }

    /// Stale analyzer ranges (buffer edited since analysis) refuse; decorators travel WITH the
    /// function; an indented method refuses instead of landing as an IndentationError.
    func testStaleRangesDecoratorsAndMethodRefusal() throws {
        // Stale: the claimed first line no longer holds the function's name.
        XCTAssertEqual(unwrapFailure(MoveFunction.plan(name: "mover", lines: 2...3, sourcePath: "a.py",
                                                 sourceText: "x = 1\ny = 2\nz = 3\n",
                                                 targetPath: "b.py", targetText: "", at: .end)), .badRange)
        // Decorators: the @route line moves with its function and leaves no orphan behind.
        let src = "@app.route(\"/x\")\ndef handler():\n    pass\n\ndef stay():\n    pass\n"
        let plan = try MoveFunction.plan(name: "handler", lines: 2...3, sourcePath: "a.py",
                                         sourceText: src, targetPath: "b.py", targetText: "", at: .end).get()
        XCTAssertTrue(plan.movedText.hasPrefix("@app.route(\"/x\")\ndef handler():"), "the decorator travels")
        XCTAssertFalse(plan.newSourceText.contains("@app.route"), "no orphaned decorator in the source")
        XCTAssertTrue(plan.newSourceText.hasPrefix("def stay():"), "clean top after the excision")

        // Methods (indented defs) refuse at the model level.
        let (m, root) = try repoModel(["c.py": "class Job:\n    def run(self):\n        pass\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        m.functionsByFile = ["c.py": [fnSymbol("run", path: "c.py", lines: 2...3)]]
        XCTAssertTrue(m.moveFunction(named: "run", to: "d.py").contains("is a method"), "refuses honestly")
    }

    /// The target path is CONFINED to the repo — `to: "../../evil.py"` from the (edit-gated but
    /// prompt-injectable) MCP tool must refuse, not create files outside the repository.
    func testMoveFunctionRefusesEscapingTarget() throws {
        let (m, root) = try repoModel(["src.py": "def work(a):\n    return a\n"])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let work = fnSymbol("work", path: "src.py", lines: 1...2)
        m.functionsByFile = ["src.py": [work]]
        XCTAssertEqual(m.moveFunction(named: "work", to: "../evil.py"),
                       "move failed: path escapes the repository: ../evil.py")
        XCTAssertFalse(FileManager.default.fileExists(atPath: (root as NSString).deletingLastPathComponent + "/evil.py"))
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/src.py"), encoding: .utf8),
                       "def work(a):\n    return a\n", "the source is untouched")
    }

    func testMCPMoveFunctionPreviewsThenApplies() throws {
        let (m, root) = try repoModel(["a.py": "def hop():\n    pass\n", "b.py": ""])
        defer { try? FileManager.default.removeItem(atPath: root) }
        let hop = fnSymbol("hop", path: "a.py", lines: 1...2)
        m.functionsByFile = ["a.py": [hop]]
        let a = AppActions(model: m)

        let preview = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(a.moveFunction("hop", from: nil, to: "b.py", afterLine: nil, apply: false).utf8)) as? [String: Any])
        XCTAssertEqual(preview["status"] as? String, "preview")
        XCTAssertEqual(preview["sourcePath"] as? String, "a.py")
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/a.py"), encoding: .utf8),
                       "def hop():\n    pass\n", "preview changes nothing")

        XCTAssertTrue(a.moveFunction("hop", from: nil, to: "b.py", afterLine: nil, apply: true)
            .hasPrefix("moved hop: a.py → b.py"))
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/b.py"), encoding: .utf8),
                       "def hop():\n    pass\n")
        XCTAssertEqual(a.moveFunction("nope", from: nil, to: "b.py", afterLine: nil, apply: true),
                       ToolOutcome.fail("move failed: no definition of nope in the analyzed repo — see find_definitions"))
    }
}
