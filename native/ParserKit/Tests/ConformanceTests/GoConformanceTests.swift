import XCTest
import ParserKit
import Oracle

/// Differential conformance for the pure-Swift Go lexer's diagnostics, against tree-sitter-go
/// (vendored, test-only). SOUNDNESS relationship, same as the others. The valid corpus targets the
/// constructs the adversarial review flagged as the real risks for a flat lexer: **raw (backtick)
/// strings** — multiline, no escapes, possibly ending in a backslash or containing unbalanced
/// delimiters / comment bytes — plus rune literals, division (not regex), and struct tags.
final class GoConformanceTests: XCTestCase {

    private let valid = [
        "package main\n",
        "func main() { println(\"hi\") }\n",
        "func f() { winPath := `C:\\users\\name\\` }\n",            // raw string ending in a backslash (the key fix)
        "func f() { x := `\\` }\n",                                 // raw string = one backslash
        "func f() { raw := `func( x int ) { return [ a {` }\n",     // unbalanced delimiters live inside a raw string
        "func f() { s := `not a /* block */ and not a // line` }\n",// comment bytes inside a raw string
        "func f() { re := `^[a-z]+/path/.*$` }\n",                  // slashes in a raw string aren't comments/regex
        "func f() { r := '\\''; b := '`'; u := '⌘' }\n",           // runes: escaped quote, backtick, unicode
        "func f() { x := 10; y := x / 2; x /= 2; _ = y }\n",        // division, not a regex literal
        "func f() { s := \"has ` backtick and ' apostrophe inside\" }\n",
        "func f() { m := map[string][]int{\"k\": {1, 2}} }\n",
        "func f() { ch := make(chan struct{}, 8) }\n",
        "//go:build linux\n\npackage main\n",                       // build-constraint directive comment
        "package p\n\ntype T struct {\n\tName string `json:\"name\"`\n}\n",   // raw-string struct tag
        "func f() { nums := []float64{1_000.5, 3.14e10, 0xDEAD_BEEF} }\n",
        "func f(a, b int) (int, error) { return a + b, nil }\n",
    ]

    private let errors = [
        "func f() { s := \"unterminated\n}\n",                      // unterminated interpreted string (newline)
        "func f() { raw := `never closes\nstill open\n",           // unterminated raw string (EOF)
        "func f() {\n\tx := (1 + 2\n}\n",                          // unbalanced paren
        "func f() { r := 'a\n}\n",                                  // unterminated rune
        "func main() {\n",                                          // unclosed brace
        "package p\nvar x = 1 /* unterminated block comment\n",     // unterminated block comment
    ]

    private func ourDiags(_ src: String) -> [Diagnostic] {
        ParserKit.highlight(text: src, language: .go).diagnostics
    }

    func testValidGoHasNoErrorEitherWay() {
        for src in valid {
            XCTAssertTrue(ourDiags(src).isEmpty,
                          "we flagged valid Go \(src.debugDescription) -> \(ourDiags(src).map(\.message))")
            XCTAssertFalse(GoOracle.hasError(src), "tree-sitter flagged valid Go \(src.debugDescription)")
        }
    }

    func testErrorsAreCaught() {
        for src in errors {
            XCTAssertFalse(ourDiags(src).isEmpty, "we missed a syntax error in \(src.debugDescription)")
            XCTAssertTrue(GoOracle.hasError(src), "tree-sitter unexpectedly accepted \(src.debugDescription)")
        }
    }

    /// Soundness: everything we flag, tree-sitter agrees is an error.
    func testEveryDiagnosticIsARealError() {
        for src in valid + errors where !ourDiags(src).isEmpty {
            XCTAssertTrue(GoOracle.hasError(src), "we flagged Go tree-sitter accepts: \(src.debugDescription)")
        }
    }
}
