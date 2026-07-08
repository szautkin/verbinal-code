import XCTest
import TestSupport
@testable import VerbinalCode

/// Regression pins for the full-tree sweep's Med findings (behavioral).
@MainActor
final class SweepMedFixTests: XCTestCase {

    private func repo(_ files: [String: String], _ key: String) throws -> (AppModel, String) {
        try makeRepoModel(files, defaultsKey: key)
    }

    /// A commented-out import must NOT manufacture an import edge (FP-free bar).
    func testCommentedImportsAreNotEdges() {
        let py = "# import secret_backdoor\nimport real_module\n"
        let specs = ImportExtractor.extract(path: "m.py", content: py)
        XCTAssertTrue(specs.contains { $0.module == "real_module" })
        XCTAssertFalse(specs.contains { $0.module == "secret_backdoor" }, "commented import is not an edge")
        let js = "// import Evil from './evil'\nimport Good from './good'\n"
        let jsSpecs = ImportExtractor.extract(path: "m.ts", content: js)
        XCTAssertTrue(jsSpecs.contains { $0.module == "./good" })
        XCTAssertFalse(jsSpecs.contains { $0.module == "./evil" })
    }

    /// A subscript-assignment target (d[k] = …) binds no local — a scope-safe rename of a global
    /// `d` must not treat it as a function-local.
    func testSubscriptAssignIsNotALocalBinding() {
        let body = "def f():\n    cache[key] = value\n"
        XCTAssertFalse(PyBindings.isLocal("cache", inFunction: body), "cache is a read (subscript target)")
        XCTAssertFalse(PyBindings.isLocal("key", inFunction: body), "the index is a read, not a binding")
        XCTAssertTrue(PyBindings.isLocal("x", inFunction: "def f():\n    x = 1\n"), "a real bare target still binds")
    }

    /// move_function writes the TARGET first: a failed target write must leave the source intact.
    func testMoveKeepsSourceWhenTargetUnwritable() throws {
        let (m, root) = try repo(["src.py": "def hop():\n    pass\n"], "move-order")
        defer { try? FileManager.default.removeItem(atPath: root) }
        m.functionsByFile = ["src.py": [fnSymbol("hop", path: "src.py", lines: 1...2)]]
        let reply = m.moveFunction(named: "hop", to: "../outside.py")   // escapes → write fails
        XCTAssertTrue(reply.contains("escapes the repository") || reply.contains("source left intact"), reply)
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root + "/src.py"), encoding: .utf8),
                       "def hop():\n    pass\n", "the function text survives on the source")
    }

    /// An appearance slider (glow) fires a UI update but does NOT bump sceneVersion (no board rebuild).
    func testAppearanceSliderDoesNotRebuild() {
        let m = AppModel(defaults: ephemeralDefaults("appearance-norebuild"))
        let v0 = m.sceneVersion
        m.setGlowLevel(0.2)
        XCTAssertEqual(m.sceneVersion, v0, "lighting sliders apply via renderer.apply, not a rebuild")
    }
}
