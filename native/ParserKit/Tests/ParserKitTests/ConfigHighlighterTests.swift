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

    func testYaml() {
        let t = "# comment\nname: verbinal\nversion: 1.0\nenabled: true\nlist:\n  - one\n  - \"two\"\nref: &anchor\n"
        XCTAssertEqual(kind(of: "# comment", in: t, .yaml), .comment)
        XCTAssertEqual(kind(of: "name", in: t, .yaml), .property)
        XCTAssertEqual(kind(of: "true", in: t, .yaml), .constant)
        XCTAssertEqual(kind(of: "\"two\"", in: t, .yaml), .string)
        XCTAssertEqual(kind(of: "&anchor", in: t, .yaml), .attribute)
        assertWellFormed(t, .yaml)
    }

    func testShell() {
        let t = "#!/bin/bash\n# a comment\nif [ -n $HOME ]; then\n  echo 'hi'\nfi\n"
        XCTAssertEqual(kind(of: "if", in: t, .shell), .keyword)
        XCTAssertEqual(kind(of: "then", in: t, .shell), .keyword)
        XCTAssertEqual(kind(of: "echo", in: t, .shell), .keyword)
        XCTAssertEqual(kind(of: "$HOME", in: t, .shell), .property)
        XCTAssertEqual(kind(of: "'hi'", in: t, .shell), .string)
        assertWellFormed(t, .shell)
    }

    func testCss() {
        let t = "/* c */\n@media screen {\n  .box { color: #fff; width: 10px; }\n}\n"
        XCTAssertEqual(kind(of: "/* c */", in: t, .css), .comment)
        XCTAssertEqual(kind(of: "@media", in: t, .css), .keyword)
        XCTAssertEqual(kind(of: ".box", in: t, .css), .type)
        XCTAssertEqual(kind(of: "color", in: t, .css), .property)
        XCTAssertEqual(kind(of: "#fff", in: t, .css), .constant)
        XCTAssertEqual(kind(of: "10px", in: t, .css), .number)
        assertWellFormed(t, .css)
    }

    func testHtml() {
        let t = "<!-- c -->\n<div class=\"box\" id='x'>text &amp; more</div>\n"
        XCTAssertEqual(kind(of: "<!-- c -->", in: t, .html), .comment)
        XCTAssertEqual(kind(of: "<div", in: t, .html), .keyword)
        XCTAssertEqual(kind(of: "class", in: t, .html), .property)
        XCTAssertEqual(kind(of: "\"box\"", in: t, .html), .string)
        XCTAssertEqual(kind(of: "&amp;", in: t, .html), .constant)
        assertWellFormed(t, .html)
    }

    func testPhp() {
        let t = "<html>\n<?php\n// c\n$name = \"world\";\nfunction greet($x) { echo \"hi $x\"; }\n?>\n"
        XCTAssertEqual(kind(of: "// c", in: t, .php), .comment)
        XCTAssertEqual(kind(of: "$name", in: t, .php), .property)
        XCTAssertEqual(kind(of: "function", in: t, .php), .keyword)
        XCTAssertEqual(kind(of: "\"world\"", in: t, .php), .string)
        assertWellFormed(t, .php)
    }

    func testPhpHeredoc() {
        let t = "<?php\n$x = <<<EOT\nliteral } text with $no end\nEOT;\n$after = 1;\n"
        XCTAssertEqual(kind(of: "$after", in: t, .php), .property)   // heredoc didn't run away
        assertWellFormed(t, .php)
    }

    func testRuby() {
        let t = "# c\nclass Foo\n  def bar(x)\n    @ivar = :sym\n    puts \"hi #{x}\"\n  end\nend\n"
        XCTAssertEqual(kind(of: "# c", in: t, .ruby), .comment)
        XCTAssertEqual(kind(of: "class", in: t, .ruby), .keyword)
        XCTAssertEqual(kind(of: "def", in: t, .ruby), .keyword)
        XCTAssertEqual(kind(of: "@ivar", in: t, .ruby), .property)
        XCTAssertEqual(kind(of: ":sym", in: t, .ruby), .constant)
        XCTAssertEqual(kind(of: "\"hi #{x}\"", in: t, .ruby), .string)
        assertWellFormed(t, .ruby)
    }

    func testRubyPercentAndComment() {
        let t = "=begin\nblock comment with def class\n=end\nw = %w[a b c]\nx = 1\n"
        XCTAssertEqual(kind(of: "=begin", in: t, .ruby), .comment)
        XCTAssertEqual(kind(of: "%w[a b c]", in: t, .ruby), .string)
        assertWellFormed(t, .ruby)
    }

    func testDetection() {
        XCTAssertEqual(Language.detect(path: "Cargo.toml"), .toml)
        XCTAssertEqual(Language.detect(path: "a/Dockerfile"), .dockerfile)
        XCTAssertEqual(Language.detect(path: ".editorconfig"), .ini)
        XCTAssertEqual(Language.detect(path: "setup.cfg"), .ini)
        XCTAssertEqual(Language.detect(path: ".github/workflows/ci.yml"), .yaml)
        XCTAssertEqual(Language.detect(path: "build.sh"), .shell)
        XCTAssertEqual(Language.detect(path: "styles/app.scss"), .css)
        XCTAssertEqual(Language.detect(path: "index.html"), .html)
    }
}
