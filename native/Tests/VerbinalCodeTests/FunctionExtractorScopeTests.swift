import XCTest
@testable import VerbinalCode

/// Pins FunctionExtractor's DELIBERATE language scope (Swift / JS-TS / Python / Rust) so a regression — or a
/// future extractor that widens it — is visible. Repos in other languages currently render file boxes but
/// no function glyphs/cards/call-graph; routing them through ParserKit is a tracked follow-up, not a bug.
final class FunctionExtractorScopeTests: XCTestCase {
    func testSupportedLanguagesExtractFunctions() {
        XCTAssertEqual(FunctionExtractor.extract(path: "a.swift", content: "func foo() {\n}\n").map(\.name), ["foo"])
        XCTAssertEqual(FunctionExtractor.extract(path: "a.js", content: "function foo() {\n}\n").map(\.name), ["foo"])
        XCTAssertEqual(FunctionExtractor.extract(path: "a.ts", content: "function foo() {\n}\n").map(\.name), ["foo"])
        XCTAssertEqual(FunctionExtractor.extract(path: "a.tsx", content: "function Foo() {\n  return null\n}\n").map(\.name), ["Foo"])
        XCTAssertEqual(FunctionExtractor.extract(path: "a.py", content: "def foo():\n    return 1\n").map(\.name), ["foo"])
        XCTAssertEqual(FunctionExtractor.extract(path: "a.rs", content: "fn foo() {\n}\n").map(\.name), ["foo"])
    }

    /// The id is keyed on an occurrence index, not startLine — so a line shift (blank line inserted above)
    /// does NOT change a function's id. This is what lets the incremental call-graph splice's fast path
    /// fire on the most common edit instead of falling to a full rebuild.
    func testFunctionIdStableAcrossLineShift() {
        let before = FunctionExtractor.extract(path: "a.swift", content: "func a() {\n}\nfunc b() {\n}\n")
        let after  = FunctionExtractor.extract(path: "a.swift", content: "\n\nfunc a() {\n}\nfunc b() {\n}\n")
        XCTAssertEqual(Set(before.map(\.id)), Set(after.map(\.id)), "ids unchanged by a line shift")
        XCTAssertNotEqual(before.map(\.startLine), after.map(\.startLine), "…even though startLine moved")
    }

    /// Overloads / same-named functions in one file still get DISTINCT ids (occurrence index), so edges
    /// don't collide.
    func testSameNamedFunctionsGetDistinctIds() {
        let fns = FunctionExtractor.extract(path: "a.swift", content: "func f() {\n}\nfunc f() {\n}\n")
        XCTAssertEqual(fns.count, 2)
        XCTAssertEqual(Set(fns.map(\.id)).count, 2, "two `f` → two distinct ids")
        XCTAssertEqual(fns.map(\.occurrence), [0, 1])
    }

    func testUnsupportedLanguagesExtractNothing() {
        // Each carries swift/js/py-looking syntax, so an empty result proves it's the LANGUAGE gate (by
        // extension) returning [], not the content.
        let body = "func foo() {}\nfunction foo() {}\ndef foo():\n    pass\n"
        for path in ["a.go", "a.java", "a.cpp", "a.c", "a.cs", "a.kt", "a.rb", "a.php", "README.md"] {
            XCTAssertTrue(FunctionExtractor.extract(path: path, content: body).isEmpty,
                          "\(path) is out of the extractor's deliberate scope → no functions")
        }
    }
}
