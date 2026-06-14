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
