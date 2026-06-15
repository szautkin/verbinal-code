import XCTest
import ParserKit

/// Adversarial robustness: every language highlighter, over a battery of pathological inputs, must
/// (1) terminate (the test completing proves no infinite loop), (2) never emit an out-of-bounds
/// span, and (3) emit sorted, non-overlapping token spans. These are the invariants the editor and
/// the Bench rely on; real-repo testing covers valid code, this covers the hostile edges.
final class FuzzRobustnessTests: XCTestCase {

    private static let inputs: [String] = [
        "", " ", "\n", "\r\n", "\t\t\t", "\n\n\n",
        // lone openers at EOF
        "\"", "'", "`", "/*", "//", "#", "${", "{", "}", "[", "(", ":", "<", "&", "@", "$", "\\",
        "<<<EOT", "<?php", "?>", "@\"", "$\"", "$@\"", "\"\"\"", "r#\"", "R\"(", "%w[", "<div", "=begin",
        "f\"{", "b'", "L'", "'a", "0x", "r#match", "'static",
        // unterminated / mismatched
        "\"unterminated string", "'unterminated char", "`unterminated template",
        "/* unterminated block", "\"\"\"unterminated raw", "@\"unterminated verbatim",
        "func f() { (((", ")))]]}", "<tag attr=\"", "key: \"unterminated",
        // deep nesting — must not stack-overflow (counts chosen ABOVE the native recursion-crash
        // threshold so a broken depth cap fails this test, not just hangs)
        String(repeating: "${", count: 8000), String(repeating: "f\"{", count: 8000),
        String(repeating: "\"${", count: 8000),                  // nested interpolation inside a string (Kotlin/C#)
        String(repeating: "/*", count: 8000), String(repeating: "(", count: 8000),
        String(repeating: "\"", count: 4000), String(repeating: "{", count: 8000),
        String(repeating: "r#", count: 400) + "\"raw", String(repeating: "#", count: 2000),
        // NB: deep `[`-runs are tested Markdown-only (testMarkdownLinkScanIsLinear) — they're NOT in
        // this cross-language battery because SwiftSyntax's array-nesting recursion overflows on them
        // (an external-parser limit, not ours; `()`/`{}` survive to 8000+).
        "str\\\r\nmore\"", "x = \"a\\\r\nb\";\n",                                          // CRLF in-string continuation
        // unicode / surrogates / zero-width
        String(repeating: "🎈", count: 2000), "héllo wörld λ 漢字 \u{200B}\u{FEFF}",
        "'🎈' '\u{1F600}' \"\u{1F4A9}\"", "\u{0000}\u{FFFF}\u{1F600}\u{10FFFF}",
        // big single token
        String(repeating: "a", count: 100_000), "\"" + String(repeating: "x", count: 100_000),
        // plausible-but-weird snippets
        "x = `C:\\path\\`\n", "let s = r#\"a \" b\"#;\n", "$\"{dict[\"k\"]}\"\n",
        "@\"\"\"raw?\"\"\"\n", "<<~SQL\nselect\nSQL\n", "  - a:\n  - b: 'x\n",
    ]

    private static let allLanguages: [Language] = Language.allCases

    func testNoOutOfBoundsOrOverlappingSpansOnAdversarialInput() {
        for lang in Self.allLanguages {
            for src in Self.inputs {
                let len = (src as NSString).length
                let result = ParserKit.highlight(text: src, language: lang)   // must terminate
                var prevEnd = 0
                for t in result.tokens {
                    XCTAssertGreaterThanOrEqual(t.range.location, 0,
                        "\(lang): negative location on \(src.prefix(24).debugDescription)")
                    XCTAssertLessThanOrEqual(NSMaxRange(t.range), len,
                        "\(lang): OUT OF BOUNDS token on \(src.prefix(24).debugDescription) — \(t.range) vs len \(len)")
                    XCTAssertGreaterThanOrEqual(t.range.location, prevEnd,
                        "\(lang): overlapping/unsorted token on \(src.prefix(24).debugDescription) — \(t.range) after end \(prevEnd)")
                    prevEnd = NSMaxRange(t.range)
                }
                for d in result.diagnostics {
                    XCTAssertGreaterThanOrEqual(d.range.location, 0, "\(lang): negative diag location")
                    XCTAssertLessThanOrEqual(NSMaxRange(d.range), len,
                        "\(lang): OUT OF BOUNDS diagnostic on \(src.prefix(24).debugDescription) — \(d.range) vs len \(len)")
                }
            }
        }
    }

    /// The Markdown inline link scan must be linear, not O(n²): a line of N `[` once rescanned to
    /// end-of-line on every `[`. A 200k-`[` line should finish well under a second; O(n²) would take
    /// minutes. (Markdown-only — not run through SwiftSyntax, whose deep-array recursion is separate.)
    func testMarkdownLinkScanIsLinear() {
        for input in [String(repeating: "[", count: 200_000),
                      String(repeating: "![x](", count: 100_000),
                      String(repeating: "[a](", count: 100_000)] {
            let start = ProcessInfo.processInfo.systemUptime
            _ = ParserKit.highlight(text: input, language: .markdown)
            XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 2.0,
                              "Markdown link scan looks superlinear on \(input.count) chars")
        }
    }
}
