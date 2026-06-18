import XCTest
@testable import VerbinalCode

/// Pins FunctionExtractor's DELIBERATE language scope (Swift / JS-TS / Python) so a regression — or a
/// future extractor that widens it — is visible. Repos in other languages currently render file boxes but
/// no function glyphs/cards/call-graph; routing them through ParserKit is a tracked follow-up, not a bug.
final class FunctionExtractorScopeTests: XCTestCase {
    func testSupportedLanguagesExtractFunctions() {
        XCTAssertFalse(FunctionExtractor.extract(path: "a.swift", content: "func foo() {\n}\n").isEmpty)
        XCTAssertFalse(FunctionExtractor.extract(path: "a.js", content: "function foo() {\n}\n").isEmpty)
        XCTAssertFalse(FunctionExtractor.extract(path: "a.ts", content: "function foo() {\n}\n").isEmpty)
        XCTAssertFalse(FunctionExtractor.extract(path: "a.tsx", content: "function Foo() {\n  return null\n}\n").isEmpty)
        XCTAssertFalse(FunctionExtractor.extract(path: "a.py", content: "def foo():\n    return 1\n").isEmpty)
    }

    func testUnsupportedLanguagesExtractNothing() {
        // Each carries swift/js/py-looking syntax, so an empty result proves it's the LANGUAGE gate (by
        // extension) returning [], not the content.
        let body = "func foo() {}\nfunction foo() {}\ndef foo():\n    pass\n"
        for path in ["a.go", "a.rs", "a.java", "a.cpp", "a.c", "a.cs", "a.kt", "a.rb", "a.php", "README.md"] {
            XCTAssertTrue(FunctionExtractor.extract(path: path, content: body).isEmpty,
                          "\(path) is out of the extractor's deliberate scope → no functions")
        }
    }
}
