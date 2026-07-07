import XCTest
import TestSupport
@testable import VerbinalCode

/// The dataflow-driven extract: parameters from reads-of-earlier-bindings, returns from
/// bindings-read-after, self → method, honest refusals — and the end-to-end model flow.
@MainActor
final class ExtractFunctionTests: XCTestCase {

    func testDataflowPrimitives() {
        XCTAssertEqual(PyBindings.bindingTargets(ofLine: "    x, y = pair()"), ["x", "y"])
        XCTAssertEqual(PyBindings.bindingTargets(ofLine: "    for i, v in items:"), ["i", "v"])
        XCTAssertEqual(PyBindings.bindingTargets(ofLine: "    with open(p) as fh:"), ["fh"])
        XCTAssertEqual(PyBindings.bindingTargets(ofLine: "    self.total = n"), [], "attributes bind nothing")
        XCTAssertEqual(PyBindings.readNames(ofLine: "    x = a + b"), ["a", "b"], "plain LHS is a write, not a read")
        XCTAssertTrue(PyBindings.readNames(ofLine: "    x += a").contains("x"), "aug-assign reads its LHS")
        XCTAssertEqual(PyBindings.readNames(ofLine: "    if flag == other:"), ["flag", "other"])
        XCTAssertFalse(PyBindings.readNames(ofLine: "    obj.attr").contains("attr"), "attribute tails aren't reads")
        XCTAssertTrue(PyBindings.readNames(ofLine: "    obj.attr").contains("obj"), "…but the receiver is")
    }

    private let file = """
    def compute(count):
        base = load()
        total = 0
        for i in range(count):
            total += base * i
        report(total)
        return total
    """

    func testExtractInfersParamsAndReturns() throws {
        // Extract the loop (lines 4–5): reads base+count (bound before) and total (bound before,
        // aug-assigned inside); total is read after → the one return. i is self-contained.
        let plan = try ExtractFunction.plan(newName: "accumulate", fileText: file + "\n",
                                            fn: ("compute", 1, 7), selection: 4...5).get()
        XCTAssertEqual(plan.params.sorted(), ["base", "count", "total"])
        XCTAssertEqual(plan.returns, ["total"])
        XCTAssertTrue(plan.newFileText.contains("def accumulate("), "the new def exists")
        XCTAssertTrue(plan.newFileText.contains("    total = accumulate("),
                      "the selection became a call assigning the returned total")
        XCTAssertEqual(plan.newDefLine, 1, "placed directly above the enclosing function")
        // The new function is complete: loop inside, return at the end.
        XCTAssertTrue(plan.newFileText.contains("return total"))
    }

    func testExtractSelfMakesAMethodAndRefusalsHold() throws {
        let method = """
        class Job:
            def run(self, n):
                self.count = n
                logged = self.count * 2
                print(logged)
        """
        let plan = try ExtractFunction.plan(newName: "log_count", fileText: method + "\n",
                                            fn: ("run", 2, 5), selection: 4...5).get()
        XCTAssertEqual(plan.params.first, "self", "reading self makes the extraction a method")
        XCTAssertTrue(plan.newFileText.contains("self.log_count()"), "…called through self")

        func failure(_ r: Result<ExtractFunction.Plan, ExtractFunction.Failure>) -> ExtractFunction.Failure? {
            if case .failure(let f) = r { return f }; return nil
        }
        XCTAssertEqual(failure(ExtractFunction.plan(newName: "x y", fileText: file, fn: ("compute", 1, 7),
                                                    selection: 4...5)), .invalidName("x y"))
        XCTAssertEqual(failure(ExtractFunction.plan(newName: "ok", fileText: file, fn: ("compute", 1, 7),
                                                    selection: 6...7)), .containsReturn,
                       "a selection containing `return` refuses rather than changing control flow")
    }

    // MARK: end to end through the model (+ the MCP preview)

    func testModelExtractAppliesAndReveals() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("extract-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try (file + "\n").write(to: dir.appendingPathComponent("calc.py"), atomically: true, encoding: .utf8)

        let m = AppModel(defaults: ephemeralDefaults("extract"))
        m.repo = RepoModel(root: dir.path, files: [FileEntry(path: "calc.py", loc: 7, bytes: 120)])
        m.functionsByFile = ["calc.py": [FunctionSymbol(name: "compute", filePath: "calc.py",
                                                        startLine: 1, endLine: 7,
                                                        kind: .impure, isAsync: false, isExported: false)]]
        let a = AppActions(model: m)

        let preview = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(a.extractFunction("calc.py", 4, 5, name: "accumulate", apply: false).utf8)) as? [String: Any])
        XCTAssertEqual(preview["status"] as? String, "preview")
        XCTAssertEqual(preview["returns"] as? [String], ["total"])
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("calc.py"), encoding: .utf8),
                       file + "\n", "preview changes nothing")

        let reply = m.extractFunction(path: "calc.py", lines: 4...5, newName: "accumulate")
        XCTAssertTrue(reply.contains("extracted accumulate("), reply)
        let after = try String(contentsOf: dir.appendingPathComponent("calc.py"), encoding: .utf8)
        XCTAssertTrue(after.hasPrefix("def accumulate("), "the new function sits above compute()")
        XCTAssertTrue(after.contains("def compute(count):"), "the original survives")
        XCTAssertEqual(m.document.revealTarget?.match, "accumulate", "the editor reveals the new definition")
        XCTAssertTrue(m.extractFunction(path: "calc.py", lines: 1...2, newName: "nope")
            .contains("isn't inside a single function"), "the def line itself can't be extracted")
    }
}
