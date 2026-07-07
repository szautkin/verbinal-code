import XCTest
import TestSupport
@testable import VerbinalCode

/// Bindings slice #1: Python file-local binding resolution, and the scope-safe rename it unlocks.
@MainActor
final class PyBindingsTests: XCTestCase {

    func testParametersBind() {
        let fn = "def run(self, payload, count=3, *args, tag: str = \"x\", **kw):\n    pass\n"
        for p in ["payload", "count", "args", "tag", "kw", "self"] {
            XCTAssertTrue(PyBindings.isLocal(p, inFunction: fn), p)
        }
        XCTAssertFalse(PyBindings.isLocal("missing", inFunction: fn))
    }

    func testAssignmentFormsBind() {
        let fn = """
        def f(a):
            x = 1
            y, z = pair()
            total += a
            w: int = 2
            self.attr = a
            if a == x:
                pass
        """
        for v in ["x", "y", "z", "total", "w"] {
            XCTAssertTrue(PyBindings.isLocal(v, inFunction: fn), v)
        }
        XCTAssertFalse(PyBindings.isLocal("attr", inFunction: fn), "self.attr assigns an attribute, not a local")
        XCTAssertFalse(PyBindings.isLocal("pair", inFunction: fn), "a called name isn't bound")
        XCTAssertFalse(PyBindings.isLocal("a", inFunction: "def g():\n    if a == 1:\n        pass\n"),
                       "a comparison's == never binds")
    }

    func testLoopWithExceptAndNestedDefBind() {
        let fn = """
        def f(items):
            for i, item in enumerate(items):
                pass
            with open("p") as fh:
                pass
            try:
                pass
            except ValueError as err:
                pass
            def helper():
                pass
        """
        for v in ["i", "item", "fh", "err", "helper"] {
            XCTAssertTrue(PyBindings.isLocal(v, inFunction: fn), v)
        }
        XCTAssertFalse(PyBindings.isLocal("enumerate", inFunction: fn))
    }

    /// The dangerous direction the review found: a kwarg (`foo(x=1)`), a comment (`# x = old`), or a
    /// nested def's assignment must NOT mark x local — a "scope-safe" rename built on that lie would
    /// rewrite an API kwarg and an in-function global read while leaving the module global untouched.
    func testKwargsCommentsAndNestedDefsAreNotLocalBindings() {
        XCTAssertFalse(PyBindings.isLocal("mode", inFunction: "def f():\n    configure(mode=1)\n    return mode\n"),
                       "a kwarg binds nothing — mode stays a global read")
        XCTAssertFalse(PyBindings.isLocal("result", inFunction: "def f():\n    process()  # result = cached\n"),
                       "a trailing comment isn't code")
        XCTAssertEqual(PyBindings.bindingTargets(ofLine: "    process()  # result = cached"), [])
        XCTAssertEqual(PyBindings.bindingTargets(ofLine: "    configure(mode=1)"), [])
        XCTAssertFalse(PyBindings.isLocal("x", inFunction: "def outer():\n    return x\n    def inner():\n        x = 1\n"),
                       "a NESTED def's binding belongs to the nested scope")
        XCTAssertTrue(PyBindings.isLocal("x", inFunction: "def f(cfg):\n    x = make(mode=1)\n"),
                      "…but a real depth-0 assignment still binds")
    }

    func testGlobalAndNonlocalOptOut() {
        let fn = "def f():\n    global counter\n    counter = 1\n"
        XCTAssertFalse(PyBindings.isLocal("counter", inFunction: fn),
                       "global wins even though counter is assigned")
        XCTAssertFalse(PyBindings.isLocal("state", inFunction: "def g():\n    nonlocal state\n    state = 2\n"))
    }

    // MARK: classes + type inference (slice #3 — typed completion)

    private let classFile = """
    class Job:
        def run(self):
            pass

        def cancel(self):
            pass

    class Report:
        def render(self):
            pass

    def free():
        j = Job()
        j.run()
    """

    func testClassTable() {
        let classes = PyBindings.classes(in: classFile)
        XCTAssertEqual(classes.map(\.name), ["Job", "Report"])
        XCTAssertEqual(classes[0].methods, ["run", "cancel"])
        XCTAssertEqual(classes[0].lines, 1...6, "the class block ends where the indentation does")
        XCTAssertEqual(classes[1].methods, ["render"])
    }

    /// Nested classes get their OWN entry and their methods never leak into the outer class's
    /// completion vocabulary (they used to — an Outer receiver offered Inner's methods).
    func testNestedClassesDoNotLeakMethods() {
        let nested = "class Outer:\n    class Inner:\n        def im(self):\n            pass\n    def om(self):\n        pass"
        let cs = PyBindings.classes(in: nested)
        XCTAssertEqual(cs.map(\.name), ["Outer", "Inner"])
        XCTAssertEqual(cs[0].methods, ["om"], "Inner's im stays out of Outer")
        XCTAssertEqual(cs[1].methods, ["im"])
        let tail = PyBindings.classes(in: "x = 1\nclass Tail:\n    def m(self):\n        pass")   // no trailing \n
        XCTAssertEqual(tail.first?.lines, 2...4, "an EOF-terminated class spans to the true last line")
    }

    func testInferredType() {
        let known: Set<String> = ["Job", "Report"]
        XCTAssertEqual(PyBindings.inferredType(of: "j", inFunction: "def f():\n    j = Job()\n", knownClasses: known), "Job")
        XCTAssertEqual(PyBindings.inferredType(of: "r", inFunction: "def f():\n    r: Report = make()\n",
                                               knownClasses: known), "Report", "annotation form")
        XCTAssertEqual(PyBindings.inferredType(of: "j",
                        inFunction: "def f():\n    j = Job()\n    j = Report()\n", knownClasses: known),
                       "Report", "the LAST binding wins")
        XCTAssertNil(PyBindings.inferredType(of: "x", inFunction: "def f():\n    x = helper()\n", knownClasses: known),
                     "an unknown constructor infers nothing — no guessing")
        XCTAssertNil(PyBindings.inferredType(of: "j", inFunction: "def f():\n    if j == Job:\n        pass\n",
                                             knownClasses: known), "a comparison's == never binds a type")
    }

    /// The delegate end-to-end: after `j.` inside free(), the inferred Job's methods lead the list.
    func testTypedCompletionThroughTheDelegate() {
        let m = AppModel.shared
        let savedFns = m.functionsByFile
        defer { m.functionsByFile = savedFns }
        m.functionsByFile = ["t.py": [FunctionSymbol(name: "free", filePath: "t.py", startLine: 12, endLine: 14,
                                                     kind: .impure, isAsync: false, isExported: false)]]
        let doc = EditorDocument()
        let coord = CodeEditorView.Coordinator(document: doc)
        coord.language = .python
        // Fake the open file context the coordinator reads.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("typed-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try? classFile.write(to: dir.appendingPathComponent("t.py"), atomically: true, encoding: .utf8)
        doc.load(path: "t.py", root: dir.path)

        let storage = NSTextStorage(string: classFile)
        let lm = NSLayoutManager(); storage.addLayoutManager(lm)
        let tc = NSTextContainer(); lm.addTextContainer(tc)
        let tv = NSTextView(frame: .zero, textContainer: tc)

        // Caret typing `j.r` on line 16 — charRange covers the `r` after the dot.
        let ns = classFile as NSString
        let dotLine = ns.range(of: "j.run()")
        let partial = NSRange(location: dotLine.location + 2, length: 1)   // the "r"
        let out = coord.textView(tv, completions: [], forPartialWordRange: partial, indexOfSelectedItem: nil)
        XCTAssertEqual(out.first, "run", "the TYPED method of the inferred Job leads")
        XCTAssertFalse(out.contains("render"), "Report's methods don't leak into a Job receiver")
    }

    // MARK: the rename it unlocks — scope-safe, applies only inside the enclosing function

    func testScopedRenameTouchesOnlyTheEnclosingFunction() throws {
        let text = """
        limit = 10

        def first(limit):
            return limit + 1

        def second():
            return limit * 2
        """
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pyscope-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try (text + "\n").write(to: dir.appendingPathComponent("m.py"), atomically: true, encoding: .utf8)

        let m = AppModel(defaults: ephemeralDefaults("pyscope"))
        m.repo = RepoModel(root: dir.path, files: [FileEntry(path: "m.py", loc: 8, bytes: 90)])
        m.functionsByFile = ["m.py": [
            FunctionSymbol(name: "first", filePath: "m.py", startLine: 3, endLine: 4,
                           kind: .impure, isAsync: false, isExported: false),
            FunctionSymbol(name: "second", filePath: "m.py", startLine: 6, endLine: 7,
                           kind: .impure, isAsync: false, isExported: false),
        ]]

        // Caret on line 4 (inside `first`, where `limit` is a PARAMETER) → scope-safe local rename.
        let reply = m.renameSymbol("limit", to: "cap", context: (path: "m.py", line: 4))
        XCTAssertTrue(reply.contains("scope-safe"), reply)
        let after = try String(contentsOf: dir.appendingPathComponent("m.py"), encoding: .utf8)
        XCTAssertTrue(after.contains("def first(cap):\n    return cap + 1"), "the function's own uses renamed")
        XCTAssertTrue(after.hasPrefix("limit = 10"), "the MODULE-level limit is untouched")
        XCTAssertTrue(after.contains("return limit * 2"), "second()'s use of the global is untouched")

        // The same rename WITHOUT a local binding (caret in `second`, where limit is FREE) falls
        // through to the repo-wide flow (same-file → applies to every remaining occurrence).
        let free = m.renameSymbol("limit", to: "ceiling", context: (path: "m.py", line: 7))
        XCTAssertFalse(free.contains("scope-safe"), "a free variable is NOT scope-limited: \(free)")
    }
}
