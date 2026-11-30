import XCTest
import TestSupport
@testable import VerbinalCode

/// Regression pins for the full-tree sweep's High findings (behavioral, model-level).
@MainActor
final class SweepHighFixTests: XCTestCase {

    private func repo(_ files: [String: String], _ key: String) throws -> (AppModel, String) {
        try makeRepoModel(files, defaultsKey: key)
    }

    /// moveFunctionPlan must REFUSE an existing-but-unreadable (non-UTF-8) target, not treat it as a
    /// new empty file and clobber it.
    func testMoveRefusesUnreadableTarget() throws {
        let (m, root) = try repo(["src.py": "def hop():\n    pass\n"], "move-unreadable")
        defer { try? FileManager.default.removeItem(atPath: root) }
        m.functionsByFile = ["src.py": [fnSymbol("hop", path: "src.py", lines: 1...2)]]
        let latin1 = Data([0x63, 0x61, 0x66, 0xE9, 0x0A])   // "café\n" — invalid UTF-8
        try latin1.write(to: URL(fileURLWithPath: root + "/legacy.py"))
        let reply = m.moveFunction(named: "hop", to: "legacy.py")
        XCTAssertTrue(reply.contains("refusing to overwrite"), reply)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: root + "/legacy.py")), latin1,
                       "the unreadable target is untouched")
    }

    /// A scope-safe rename must refuse when the analyzer's line range is stale (the def name is no
    /// longer on its claimed first line) — the sibling refactors already do; this one used to write.
    func testScopedRenameRefusesStaleRange() throws {
        let (m, root) = try repo(["m.py": "# a comment line inserted since analysis\ndef first(limit):\n    return limit\n"], "scoped-stale")
        defer { try? FileManager.default.removeItem(atPath: root) }
        // Analyzer says `first` is at line 1, but line 1 is now a comment (stale).
        m.functionsByFile = ["m.py": [fnSymbol("first", path: "m.py", lines: 1...2)]]
        let before = try String(contentsOf: URL(fileURLWithPath: root + "/m.py"), encoding: .utf8)
        _ = m.renameSymbol("limit", to: "cap", context: (path: "m.py", line: 1))
        // Either it fell through to the repo-wide flow (preview, no write) or refused — but it must
        // NOT have applied a scope-safe write against the stale range.
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/m.py"), encoding: .utf8), before,
                       "no immediate scope-safe write against a stale analyzer range")
    }

    /// Closing a repo mid-load bumps loadGen so an in-flight load can't reopen it after teardown.
    func testCloseBumpsLoadGen() throws {
        let (m, root) = try repo(["a.py": "x = 1\n"], "close-gen")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let g0 = m.loadGen
        _ = m.closeRepositoryForAgent()
        XCTAssertGreaterThan(m.loadGen, g0, "teardown supersedes every in-flight load")
        XCTAssertNil(m.repo)
    }
}
