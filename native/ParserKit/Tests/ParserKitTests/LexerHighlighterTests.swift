import XCTest
@testable import ParserKit

final class LexerHighlighterTests: XCTestCase {

    private func kind(of substring: String, in source: String, _ lang: Language) -> TokenKind? {
        let r = (source as NSString).range(of: substring)
        guard r.location != NSNotFound else { return nil }
        let tokens = ParserKit.highlight(text: source, language: lang).tokens
        return tokens.first { NSLocationInRange(r.location, $0.range) }?.kind
    }

    func testJavaScriptTokens() {
        let src = "const x = 42; // note\nfunction f() { return `hi ${x}`; }\nclass Foo {}"
        XCTAssertEqual(kind(of: "const", in: src, .javascript), .keyword)
        XCTAssertEqual(kind(of: "42", in: src, .javascript), .number)
        XCTAssertEqual(kind(of: "// note", in: src, .javascript), .comment)
        XCTAssertEqual(kind(of: "function", in: src, .javascript), .keyword)
        XCTAssertEqual(kind(of: "`hi ${x}`", in: src, .javascript), .string)   // whole template literal
        XCTAssertEqual(kind(of: "Foo", in: src, .javascript), .type)           // UpperCamel → type
    }

    /// Sweep regression: the Python number scanner used to admit `+`/`-` unconditionally, swallowing
    /// the operator AND the following identifier into one NUMBER token (soundness violation).
    func testPythonNumberDoesNotEatOperators() {
        let toks = ParserKit.highlight(text: "x = 1+2", language: .python).tokens
        let numbers = toks.filter { $0.kind == .number }
        XCTAssertEqual(numbers.count, 2, "1 and 2 are two separate number tokens, not one \"1+2\"")
        XCTAssertTrue(numbers.allSatisfy { $0.range.length == 1 }, "no number token spans the operator")
        XCTAssertEqual(kind(of: "offset", in: "y = 1-offset", .python), .identifier,
                       "the identifier after a number-minus must stay an identifier, not a number")
        XCTAssertEqual(kind(of: "1e+5", in: "z = 1e+5", .python), .number, "a real exponent sign still scans")
    }

    /// The PHP heredoc closer followed by `)` (the idiomatic `foo(<<<EOT … EOT);`) used to swallow the
    /// entire rest of the file into one string token.
    func testPHPHeredocCloserBeforeParen() {
        let src = "<?php\nfoo(<<<EOT\nbody\nEOT);\n$after = 1;\n"
        XCTAssertNotEqual(kind(of: "$after", in: src, .php), .string,
                          "code after `EOT);` must tokenize normally, not be swallowed into the heredoc string")
    }

    /// Ruby `%` after a value is MODULO, not a percent-literal that swallows the rest of the file.
    func testRubyPercentModuloVsLiteral() {
        XCTAssertNotEqual(kind(of: "interval", in: "x = count%interval", .ruby), .string,
                          "`%interval` after a value is modulo — not a %-literal")
        XCTAssertEqual(kind(of: "%w[a b]", in: "arr = %w[a b]", .ruby), .string, "a real %w literal still scans")
    }

    /// JS nested template literals: the inner backtick inside ${...} must not close the outer template.
    func testJSNestedTemplateLiterals() {
        let src = "const s = `outer ${`inner`} tail`; const after = 1;"
        XCTAssertEqual(kind(of: "after", in: src, .javascript), .identifier,
                       "code after the nested template must tokenize normally, not stay inside a string")
    }

    func testTypeScriptBlockComment() {
        let src = "/* doc */ interface Repo { id: number }"
        XCTAssertEqual(kind(of: "/* doc */", in: src, .typescript), .comment)
        XCTAssertEqual(kind(of: "interface", in: src, .typescript), .keyword)
        XCTAssertEqual(kind(of: "Repo", in: src, .typescript), .type)
    }

    func testPythonTokens() {
        let src = "def greet(name):  # hi\n    return \"\"\"triple\nquote\"\"\"\nx = 7"
        XCTAssertEqual(kind(of: "def", in: src, .python), .keyword)
        XCTAssertEqual(kind(of: "# hi", in: src, .python), .comment)
        XCTAssertEqual(kind(of: "return", in: src, .python), .keyword)
        XCTAssertEqual(kind(of: "\"\"\"triple", in: src, .python), .string)     // multi-line triple-quote
        XCTAssertEqual(kind(of: "7", in: src, .python), .number)
    }

    // Mis-classifications found by auditing real repos (django/express/black) and fixed:

    func testDecoratorsAreAttributes() {
        XCTAssertEqual(kind(of: "@property", in: "@property\ndef f(): pass", .python), .attribute)
        XCTAssertEqual(kind(of: "@functools.lru_cache", in: "@functools.lru_cache\ndef f(): pass", .python), .attribute)
        XCTAssertEqual(kind(of: "@Component", in: "@Component({})\nclass X {}", .typescript), .attribute)
    }

    func testMemberAccessIsProperty() {
        XCTAssertEqual(kind(of: "get", in: "this.get('x')", .javascript), .property)    // member, not the `get` keyword
        XCTAssertEqual(kind(of: "NODE_ENV", in: "process.env.NODE_ENV", .javascript), .property)
    }

    func testScreamingCaseIsConstant() {
        XCTAssertEqual(kind(of: "MAX_SIZE", in: "let x = MAX_SIZE", .javascript), .constant)
        XCTAssertEqual(kind(of: "Foo", in: "class Foo {}", .javascript), .type)         // CamelCase stays a type
        XCTAssertEqual(kind(of: "x", in: "let x = 1", .javascript), .identifier)        // lowercase stays identifier
    }

    func testPythonStringPrefixes() {
        XCTAssertEqual(kind(of: "f\"hi {x}\"", in: "y = f\"hi {x}\"", .python), .string)
        XCTAssertEqual(kind(of: "rb\"x\"", in: "y = rb\"x\"", .python), .string)
    }

    func testRegexLiterals() {
        XCTAssertEqual(kind(of: "/ab+c/gi", in: "const re = /ab+c/gi", .javascript), .string)
        XCTAssertEqual(kind(of: "/a\\/b/", in: "x = /a\\/b/", .javascript), .string)        // escaped slash
        XCTAssertEqual(kind(of: "/x/", in: "return /x/.test(y)", .javascript), .string)     // regex after `return`
    }

    func testJSIsHighlightingOnly() {
        // JS/TS are highlighting-only — JSX/templates/regex make flat-lexer diagnostics FP-prone, so
        // we never emit a JS diagnostic (no false positives possible), even on broken input.
        for src in ["function f() { return (1 + 2 }", "const s = \"unterminated\n", "let x = [1, 2"] {
            let r = ParserKit.highlight(text: src, language: .javascript)
            XCTAssertTrue(r.diagnostics.isEmpty, "JS must not flag: \(src.debugDescription)")
            XCTAssertFalse(r.tokens.isEmpty, "JS should still tokenize: \(src.debugDescription)")
        }
        // ...and no diagnostics even on pure-punctuation garbage.
        XCTAssertTrue(ParserKit.highlight(text: "(((  ][ }", language: .javascript).diagnostics.isEmpty)
        // Java/Go DO still emit (proven FP-free) — the flag is per-grammar.
        XCTAssertFalse(ParserKit.highlight(text: "class A { void f() { (1 + 2; }", language: .java).diagnostics.isEmpty)
        XCTAssertFalse(ParserKit.highlight(text: "package p\nvar x = (1 + 2\n", language: .go).diagnostics.isEmpty)
    }

    func testPythonDiagnostics() {
        // f-string braces — including PEP-701 same-quote nesting — must not be miscounted as
        // delimiters (this is exactly what defeated the old flat scan).
        XCTAssertTrue(ParserKit.highlight(text: "x = f\"{a}\" + f\"{f\"{b}\"}\"", language: .python).diagnostics.isEmpty)
        // Genuine imbalance and a compound statement missing its `:` are caught.
        XCTAssertFalse(ParserKit.highlight(text: "x = (1 + 2", language: .python).diagnostics.isEmpty)
        XCTAssertFalse(ParserKit.highlight(text: "if x\n    pass", language: .python).diagnostics.isEmpty)
    }

    func testDivisionIsNotRegex() {
        // `a / b / c` — every `/` is division; nothing should be tokenized as a regex string.
        let tokens = ParserKit.highlight(text: "let r = a / b / c", language: .javascript).tokens
        XCTAssertFalse(tokens.contains { $0.kind == .string }, "division must not be read as a regex")
    }

    // Escapes, block comments, and hex numbers must never produce out-of-bounds spans.
    func testLexerSpansInBounds() {
        let src = "const s = 'it\\'s ok'; /* x */ let n = 0xFF;\nlet t = `a\nb`;\n"
        let len = (src as NSString).length
        let tokens = ParserKit.highlight(text: src, language: .javascript).tokens
        for t in tokens {
            XCTAssertGreaterThanOrEqual(t.range.location, 0)
            XCTAssertLessThanOrEqual(NSMaxRange(t.range), len)
        }
        XCTAssertEqual(kind(of: "0xFF", in: src, .javascript), .number)
    }
}
