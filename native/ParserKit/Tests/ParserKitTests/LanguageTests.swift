import XCTest
@testable import ParserKit

final class LanguageTests: XCTestCase {

    func testDetectByExtension() {
        XCTAssertEqual(Language.detect(path: "a/b/Foo.swift"), .swift)
        XCTAssertEqual(Language.detect(path: "src/index.ts"), .typescript)
        XCTAssertEqual(Language.detect(path: "src/App.tsx"), .tsx)
        XCTAssertEqual(Language.detect(path: "lib.mjs"), .javascript)
        XCTAssertEqual(Language.detect(path: "view.jsx"), .jsx)
        XCTAssertEqual(Language.detect(path: "main.py"), .python)
        XCTAssertEqual(Language.detect(path: "package.json"), .json)
        XCTAssertEqual(Language.detect(path: "README.md"), .markdown)
        XCTAssertEqual(Language.detect(path: "Makefile"), .plain)       // no extension
        XCTAssertEqual(Language.detect(path: "weird.xyz"), .plain)      // unknown
    }

    func testJSFamily() {
        for l in [Language.javascript, .typescript, .jsx, .tsx] { XCTAssertTrue(l.isJSFamily) }
        for l in [Language.swift, .python, .json, .markdown, .plain] { XCTAssertFalse(l.isJSFamily) }
    }

    func testUnbackedLanguagesAreEmpty() {
        // JSON / Markdown / plain have no backend yet → plain monospace.
        XCTAssertTrue(ParserKit.highlight(text: "{\"a\":1}", path: "p.json").tokens.isEmpty)
        XCTAssertTrue(ParserKit.highlight(text: "# title", path: "README.md").tokens.isEmpty)
    }

    func testBackedLanguagesHaveTokens() {
        // Swift via SwiftSyntax; JS/TS/Python via the lexer.
        XCTAssertFalse(ParserKit.highlight(text: "let x = 1", language: .swift).tokens.isEmpty)
        XCTAssertFalse(ParserKit.highlight(text: "const x = 1", path: "a.ts").tokens.isEmpty)
        XCTAssertFalse(ParserKit.highlight(text: "x = 1  # c", path: "a.py").tokens.isEmpty)
    }
}
