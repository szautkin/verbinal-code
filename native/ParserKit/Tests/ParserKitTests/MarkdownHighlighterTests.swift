import XCTest
import ParserKit

/// Token-classification tests for the Markdown highlighter. Markdown has no diagnostics, so these
/// assert that representative spans get the intended kind (the editor theme handles the colors).
final class MarkdownHighlighterTests: XCTestCase {

    private func tokens(_ md: String) -> [TokenSpan] {
        ParserKit.highlight(text: md, language: .markdown).tokens
    }
    /// The kind covering `substring`'s first character, if any token does.
    private func kind(of substring: String, in md: String) -> TokenKind? {
        let ns = md as NSString
        let loc = ns.range(of: substring).location
        guard loc != NSNotFound else { return nil }
        return tokens(md).first { NSLocationInRange(loc, $0.range) }?.kind
    }

    func testHeading() {
        XCTAssertEqual(kind(of: "# Title", in: "# Title\n"), .keyword)
        XCTAssertEqual(kind(of: "### Sub", in: "### Sub\n"), .keyword)
        // Seven '#' is not a heading.
        XCTAssertNil(tokens("####### not a heading\n").first { $0.kind == .keyword })
    }

    func testInlineCodeAndEmphasis() {
        XCTAssertEqual(kind(of: "`code`", in: "use `code` here\n"), .string)
        XCTAssertEqual(kind(of: "**bold**", in: "a **bold** word\n"), .constant)
        XCTAssertEqual(kind(of: "*em*", in: "an *em* word\n"), .attribute)
    }

    func testFencedCodeBlock() {
        let md = "intro\n```swift\nlet x = 1\n```\ntail\n"
        XCTAssertEqual(kind(of: "```swift", in: md), .keyword)     // opening fence + info string
        XCTAssertEqual(kind(of: "let x = 1", in: md), .string)     // code content
        XCTAssertEqual(kind(of: "```\ntail", in: md), .punctuation) // closing fence
        // Text after the closing fence is prose again, not code.
        XCTAssertNil(tokens(md).first { NSLocationInRange((md as NSString).range(of: "tail").location, $0.range) && $0.kind == .string })
    }

    func testLink() {
        let md = "see [docs](https://x.dev) now\n"
        XCTAssertEqual(kind(of: "[docs]", in: md), .function)
        XCTAssertEqual(kind(of: "(https", in: md), .property)
    }

    func testListMarkerAndBlockquote() {
        XCTAssertEqual(kind(of: "-", in: "- item one\n"), .keyword)
        XCTAssertEqual(kind(of: "1.", in: "1. first\n"), .keyword)
        XCTAssertEqual(kind(of: "> quote", in: "> quote\n"), .comment)
    }

    // Spans must stay sorted, non-overlapping, and in bounds (guards the UTF-16 math).
    func testSpansWellFormed() {
        let md = "# H\n\nText with `code`, **bold**, *em*, and [a](b).\n\n```\nx = { ( [\n```\n> q\n- l\n"
        let len = (md as NSString).length
        let ts = tokens(md).sorted { $0.range.location < $1.range.location }
        var prevEnd = 0
        for t in ts {
            XCTAssertGreaterThanOrEqual(t.range.location, prevEnd, "overlapping or unsorted span")
            XCTAssertLessThanOrEqual(NSMaxRange(t.range), len, "span out of bounds")
            prevEnd = NSMaxRange(t.range)
        }
    }
}
