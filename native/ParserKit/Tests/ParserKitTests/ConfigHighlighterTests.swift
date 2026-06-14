import XCTest
import ParserKit

/// Token-classification tests for the highlighting-only config backends. No diagnostics, so these
/// assert representative spans get the intended kind and that spans stay well-formed.
final class ConfigHighlighterTests: XCTestCase {

    private func kind(of sub: String, in text: String, _ lang: Language) -> TokenKind? {
        let loc = (text as NSString).range(of: sub).location
        guard loc != NSNotFound else { return nil }
        return ParserKit.highlight(text: text, language: lang).tokens.first { NSLocationInRange(loc, $0.range) }?.kind
    }
    private func assertWellFormed(_ text: String, _ lang: Language) {
        let len = (text as NSString).length
        let ts = ParserKit.highlight(text: text, language: lang).tokens.sorted { $0.range.location < $1.range.location }
        var prev = 0
        for t in ts {
            XCTAssertGreaterThanOrEqual(t.range.location, prev, "overlap in \(lang)")
            XCTAssertLessThanOrEqual(NSMaxRange(t.range), len, "out of bounds in \(lang)")
            prev = NSMaxRange(t.range)
        }
    }

    func testToml() {
        let t = "# a comment\n[package]\nname = \"verbinal\"\nversion = '1.0'\nedition = 2021\ndebug = true\n"
        XCTAssertEqual(kind(of: "# a comment", in: t, .toml), .comment)
        XCTAssertEqual(kind(of: "[package]", in: t, .toml), .type)
        XCTAssertEqual(kind(of: "name", in: t, .toml), .property)
        XCTAssertEqual(kind(of: "\"verbinal\"", in: t, .toml), .string)
        XCTAssertEqual(kind(of: "2021", in: t, .toml), .number)
        XCTAssertEqual(kind(of: "true", in: t, .toml), .constant)
        assertWellFormed(t, .toml)
    }

    func testTomlMultilineString() {
        let t = "x = \"\"\"\nhas a \" quote and = sign\n\"\"\"\ny = 1\n"
        XCTAssertEqual(kind(of: "y", in: t, .toml), .property)   // not swallowed by the triple string
        assertWellFormed(t, .toml)
    }

    func testIni() {
        let t = "; comment\n[section]\nkey = value\npath = \"/tmp\"\n"
        XCTAssertEqual(kind(of: "; comment", in: t, .ini), .comment)
        XCTAssertEqual(kind(of: "[section]", in: t, .ini), .type)
        XCTAssertEqual(kind(of: "key", in: t, .ini), .property)
        XCTAssertEqual(kind(of: "\"/tmp\"", in: t, .ini), .string)
        assertWellFormed(t, .ini)
    }

    func testDockerfile() {
        let t = "# syntax\nFROM alpine:3.19 AS build\nRUN echo \"hi\"\nENV X=$HOME\n"
        XCTAssertEqual(kind(of: "FROM", in: t, .dockerfile), .keyword)
        XCTAssertEqual(kind(of: "RUN", in: t, .dockerfile), .keyword)
        XCTAssertEqual(kind(of: "\"hi\"", in: t, .dockerfile), .string)
        XCTAssertEqual(kind(of: "$HOME", in: t, .dockerfile), .property)
        assertWellFormed(t, .dockerfile)
    }

    func testDetection() {
        XCTAssertEqual(Language.detect(path: "Cargo.toml"), .toml)
        XCTAssertEqual(Language.detect(path: "a/Dockerfile"), .dockerfile)
        XCTAssertEqual(Language.detect(path: ".editorconfig"), .ini)
        XCTAssertEqual(Language.detect(path: "setup.cfg"), .ini)
    }
}
