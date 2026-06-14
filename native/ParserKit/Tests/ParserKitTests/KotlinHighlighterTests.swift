import XCTest
import ParserKit

/// Tests for the dedicated KotlinHighlighter. There is no usable tree-sitter Kotlin oracle in this
/// runtime (its external scanner misbehaves — both grammars mis-parse class bodies), so this is a
/// self-contained corpus rather than a differential suite. The valid corpus is the adversarial
/// design review's defect-tripping set — the exact constructs that break a flat lexer: `${…}`
/// interpolation holding nested strings with brackets/quotes, `$id` interpolation, raw `"""` strings
/// (with `(`/`{`/`"`/`\` inside and the 3/4-quote close), nested block comments, and backtick
/// identifiers containing quotes/braces. None may produce a (false) diagnostic. Real-repo FP
/// behavior is covered separately by a Bench DIAG scan over Kotlin repos.
final class KotlinHighlighterTests: XCTestCase {

    private let valid = [
        "fun `test that it works`() { assertEquals(1, 1) }\n",
        "val obj = listOf(1).`is`()\n",
        "val `weird name` = mapOf(\"a\" to 1, \"b\" to 2)\n",
        "val s = \"plain ( ) [ ] { } not counted\"\n",
        "val t = \"\"\"raw block with ( unbalanced and a lone \" quote\"\"\"\n",
        "val u = \"\"\"line one\nline two with { brace } and ]\"\"\"\n",
        "val interp = \"value=${map[\"k\"]} and ${ if (b) { f() } else { g() } }\"\n",
        "val name = \"hello $world and ${user.name}\"\n",
        "val q = '\"'\nval p = '('\nval br = '{'\n",
        "val esc = '\\''\nval bs = '\\\\'\nval nl = '\\n'\nval uni = 'A'\n",
        "fun f(): String = \"\"\"ends with quote\"\"\"\"\n",                // 4-quote close
        "val list = arrayOf(1, 2, 3).map { it * 2 }.filter { it > 2 }\n",
        "/* outer /* nested */ still in comment */ val x = 1\n",          // nested block comment
        "@Deprecated(\"use g\")\nclass C { val s = \"with ) paren\" }\n",   // annotation + string with `)`
        "val nested = \"outer ${ \"inner ${deep()}\" } end\"\n",          // doubly-nested interpolation
        "val a = \"${ f(\")\") }\"\n",                                     // nested string holding `)`
        "val bb = \"${ f(\"}\") }\"\n",                                    // nested string holding `}`
        "val deep = \"a ${ \"b ( c\" } d\"\n",
        "val s2 = \"\"\"ends q\"\"\"\"\n",
        "val s3 = \"\"\"path\\\"\"\"\n",                                   // raw string ending in backslash
        "val nested2 = \"outer ${ \"mid ${ inner[\"k\"] }\" } end\"\n",
        "fun `quote \" here`() {}\n",                                      // backtick identifier holding a quote
    ]

    private let errors = [
        "val x = \"unterminated string\nval y = 1\n",
        "val c = 'a\n",
        "val r = \"\"\"never closed multiline\nstill open\n",
        "fun f() {\n    val a = (1 + 2\n}\n",
        "val list = arrayOf(1, 2, 3]\n",
        "/* unterminated block comment\nval x = 1\n",
        "val id = `unterminated backtick\n",
    ]

    private func diags(_ src: String) -> [Diagnostic] {
        ParserKit.highlight(text: src, language: .kotlin).diagnostics
    }

    func testValidKotlinIsNotFlagged() {
        for src in valid {
            XCTAssertTrue(diags(src).isEmpty,
                          "we flagged valid Kotlin \(src.debugDescription) -> \(diags(src).map(\.message))")
        }
    }

    func testErrorsAreCaught() {
        for src in errors {
            XCTAssertFalse(diags(src).isEmpty, "we missed a syntax error in \(src.debugDescription)")
        }
    }

    // Token spans must stay sorted, non-overlapping, and in bounds (guards the recursive scanners).
    func testSpansWellFormed() {
        for src in valid + errors {
            let len = (src as NSString).length
            let ts = ParserKit.highlight(text: src, language: .kotlin).tokens
                .sorted { $0.range.location < $1.range.location }
            var prevEnd = 0
            for t in ts {
                XCTAssertGreaterThanOrEqual(t.range.location, prevEnd, "overlap in \(src.debugDescription)")
                XCTAssertLessThanOrEqual(NSMaxRange(t.range), len, "out of bounds in \(src.debugDescription)")
                prevEnd = NSMaxRange(t.range)
            }
        }
    }
}
