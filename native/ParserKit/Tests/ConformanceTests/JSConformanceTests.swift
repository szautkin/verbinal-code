import XCTest
import ParserKit

/// JS/TS are **highlighting-only** (no diagnostics). JSX text (apostrophes like `You've`, `<>` /
/// arrow-body bracket balance) and template-literal interpolation (`${ `nested` }`) make a flat-
/// lexer diagnostic false-positive-prone — a real-repo sweep over JSX/webpack/prisma/excalidraw
/// surfaced dozens of false positives. Trustworthy JS/TS diagnostics need a real parser, so we ship
/// none. This verifies highlighting works and that NO diagnostic is emitted — even on broken or
/// FP-bait input — so there can be no false positives. (tree-sitter-javascript remains vendored for
/// the env-gated real-repo soundness harness.)
final class JSConformanceTests: XCTestCase {

    private let samples = [
        "const x = 1; function f(a, b) { return a + b; }\n",
        "const t = `a ${ `nested ${x}` } b`;\n",                            // nested template interpolation
        "const jsx = <div className=\"x\">You've got {count} items</div>;\n", // JSX-text apostrophe (was an FP)
        "const r = /it's [a-z)]/g; let s = 'ok';\n",                         // regex holding a quote + bracket
        "render() { return (<><Item/></>); }\n",                            // JSX fragment + arrow paren (was an FP)
        "function f() { return (1 + 2 }\n",                                 // genuinely unbalanced — still NOT flagged
        "const s = \"unterminated\n",
        "code = `build('a', { x: [1] })`;\n",                               // brackets inside a template (was an FP)
    ]

    func testJSIsHighlightedWithoutDiagnostics() {
        for src in samples {
            let r = ParserKit.highlight(text: src, language: .javascript)
            XCTAssertTrue(r.diagnostics.isEmpty,
                          "JS is highlighting-only; flagged \(src.debugDescription) -> \(r.diagnostics.map(\.message))")
            XCTAssertFalse(r.tokens.isEmpty, "JS highlighting produced no tokens for \(src.debugDescription)")
        }
        // TypeScript / JSX / TSX route through the same backend — also highlighting-only.
        for lang in [Language.typescript, .jsx, .tsx] {
            XCTAssertTrue(ParserKit.highlight(text: "f() { (((  'don't  `${`", language: lang).diagnostics.isEmpty)
        }
    }
}
