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

    func testJSBracketDiagnostics() {
        XCTAssertFalse(ParserKit.highlight(text: "function f() { return (1 + 2 }", language: .javascript).diagnostics.isEmpty)  // unbalanced
        XCTAssertTrue(ParserKit.highlight(text: "function f() { return (1 + 2); }", language: .javascript).diagnostics.isEmpty) // balanced
        // brackets inside strings / regex / comments / templates must not count:
        XCTAssertTrue(ParserKit.highlight(text: "const r = /[)]/; const s = \"(\"; const t = `${x}}`; // }",
                                          language: .javascript).diagnostics.isEmpty)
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
