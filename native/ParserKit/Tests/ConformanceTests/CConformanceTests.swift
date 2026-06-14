import XCTest
import ParserKit
import Oracle

/// Differential conformance for the pure-Swift CHighlighter, against tree-sitter-c (vendored, no
/// external scanner → a reliable oracle). The valid corpus is the adversarial review's FP-tripping
/// set: char literals holding `(){}[]`/quotes, comments holding stray apostrophes and brackets,
/// `#error`/`#warning` free-text, `#pragma`/`#define` strings with apostrophes and braces, line-
/// comment splices, and string line-continuations. SOUNDNESS: everything we flag, tree-sitter agrees.
final class CConformanceTests: XCTestCase {

    private let valid = [
        "int main(void) { return 0; }\n",
        "char open = '{', close = '}';\n",
        "int depth = 0;\nvoid f(char c) { if (c == ')') { depth--; } }\n",
        "char q = '\\'';\nchar bs = '\\\\';\n",
        "const char *s = \"he said \\\"hi\\\" to (me)\";\n",
        "wchar_t w = L'a';\nconst char *u = u8\"text {x}\";\n",
        "/* a comment with ) ] } and a stray ' and \" inside */\nint x = 0;\n",
        "// line comment with unbalanced ( [ { and a quote '\nint y = 1;\n",
        "#include <stdio.h>\n#include <sys/types.h>\n",
        "#error can't open the (input) file\n#warning don't rely on this\n",
        "#define SQ(x) ((x) * (x))\n#define STR(s) #s\n",
        "char arr[] = { '(', ')', '[', ']' };\n",
        "int r = x / y / z;\nint q = a ? b : c;\n",
        "char multi = 'ab';\nchar nul = '\\0';\nchar hex = '\\x41';\n",
        "const char *msg = \"path c:\\\\dir\\\\file with } brace\";\n",
        "struct P { int x, y; } p = { .x = '{', .y = 0 };\n",
        "#pragma message(\"don't use {legacy} path\")\nint x2 = 0;\n",
        "// trailing splice comments out the brace \\\n}\nint keep = 1;\n",
        "#define ASSERT_MSG \"value can't be { negative }\"\nint z = 3;\n",
        "const char *t = \"continued \\\nstring with } and ( inside\";\n",
    ]

    /// C23 digit separators / binary literals — the resolved grammar may not model them; we only
    /// assert WE don't flag them (the number scanner consumes the `'`, so no phantom char literal).
    private let validUsOnly = [
        "int big = 1'000'000;\nunsigned long h = 0xDE'AD'BE'EF;\n",
        "int b = 0b1010'0110;\nlong long nn = 100'000'000LL;\n",
        "void g(void) { f(1'000, 2'000); }\n",
        "unsigned long long mask = 0xDE'AD'BE'EF;\n",
    ]

    // Only unterminated string/comment — C delimiter-balance is intentionally not emitted (the
    // preprocessor makes it false-positive-prone; see CHighlighter).
    private let errors = [
        "const char *s = \"unterminated string with (paren\n",
        "char *p = \"no closing quote at eof",
        "/* block comment that never closes\nint x = 0;\n",
        "int x = 0; /* unterminated at eof",
    ]

    private func ourDiags(_ src: String) -> [Diagnostic] {
        ParserKit.highlight(text: src, language: .c).diagnostics
    }

    func testValidCHasNoErrorEitherWay() {
        for src in valid {
            XCTAssertTrue(ourDiags(src).isEmpty,
                          "we flagged valid C \(src.debugDescription) -> \(ourDiags(src).map(\.message))")
            XCTAssertFalse(COracle.hasError(src), "tree-sitter flagged valid C \(src.debugDescription)")
        }
    }

    func testDigitSeparatorsNotFlaggedByUs() {
        for src in validUsOnly {
            XCTAssertTrue(ourDiags(src).isEmpty,
                          "we flagged valid C \(src.debugDescription) -> \(ourDiags(src).map(\.message))")
        }
    }

    func testErrorsAreCaught() {
        for src in errors {
            XCTAssertFalse(ourDiags(src).isEmpty, "we missed a syntax error in \(src.debugDescription)")
            XCTAssertTrue(COracle.hasError(src), "tree-sitter unexpectedly accepted \(src.debugDescription)")
        }
    }

    /// Soundness: everything we flag, tree-sitter agrees is an error.
    func testEveryDiagnosticIsARealError() {
        for src in valid + errors where !ourDiags(src).isEmpty {
            XCTAssertTrue(COracle.hasError(src), "we flagged C tree-sitter accepts: \(src.debugDescription)")
        }
    }
}
