import XCTest
import ParserKit
import Oracle

/// Differential conformance for the pure-Swift JS/TS lexer's diagnostics, against tree-sitter-
/// javascript (vendored, test-only). Like Python, the relationship is SOUNDNESS: the diagnostics we
/// ship (unbalanced delimiters, unterminated strings/templates/block-comments) are hard syntax
/// errors, and we never flag valid JS. The valid corpus deliberately includes the constructs that
/// stress a flat scan — regex literals holding quotes and brackets, escaped quotes, nested template
/// interpolation — none of which may produce a false positive.
final class JSConformanceTests: XCTestCase {

    private let valid = [
        "const x = 1;\n",
        "function f(a, b) { return a + b; }\n",
        "const o = { a: [1, 2], b: (3) };\n",
        "const r = /ab+c/gi; const s = \"(\"; const t = `${x}}`;\n",
        "const re = /it's a [)] case/; let q = 'ok';\n",        // regex holding a quote AND a bracket
        "const s = \"line with \\\" an escaped quote\";\n",
        "const u = 'it\\'s fine';\n",
        "const t = `template ${ {a: 1} } end`;\n",              // nested braces in template interpolation
        "const big = `multi\nline\ntemplate ${x}`;\n",          // templates legally span newlines
        "// a comment with ( an unbalanced paren\nconst x = 1;\n",
        "/* block\n comment with } brace */\nconst y = 2;\n",
        "const div = a / b / c;\n",                             // division, not regex
        "x?.y?.['z'] ?? (w || [1]);\n",
    ]

    private let errors = [
        "function f() { return (1 + 2 }\n",                     // unbalanced
        "const a = (1 + (2)\n",                                 // unclosed paren
        "const s = \"unterminated\n",                           // unterminated string (newline)
        "const u = 'also broken\n",
        "const c = 1 + /* unterminated block comment\n",        // unterminated comment (EOF)
        "const t = `unterminated template at eof",              // unterminated template (EOF)
    ]

    private func ourDiags(_ src: String) -> [Diagnostic] {
        ParserKit.highlight(text: src, language: .javascript).diagnostics
    }

    func testValidJSHasNoErrorEitherWay() {
        for src in valid {
            XCTAssertTrue(ourDiags(src).isEmpty,
                          "we flagged valid JS \(src.debugDescription) -> \(ourDiags(src).map(\.message))")
            XCTAssertFalse(JSOracle.hasError(src), "tree-sitter flagged valid JS \(src.debugDescription)")
        }
    }

    func testErrorsAreCaught() {
        for src in errors {
            XCTAssertFalse(ourDiags(src).isEmpty, "we missed a syntax error in \(src.debugDescription)")
            XCTAssertTrue(JSOracle.hasError(src), "tree-sitter unexpectedly accepted \(src.debugDescription)")
        }
    }

    /// Soundness: everything we flag, tree-sitter agrees is an error.
    func testEveryDiagnosticIsARealError() {
        for src in valid + errors where !ourDiags(src).isEmpty {
            XCTAssertTrue(JSOracle.hasError(src), "we flagged JS tree-sitter accepts: \(src.debugDescription)")
        }
    }
}
