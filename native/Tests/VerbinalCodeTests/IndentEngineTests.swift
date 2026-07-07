import XCTest
import ParserKit
@testable import VerbinalCode

/// The editor's pure typing brain: indent-unit inference, Return auto-indent, Tab/⇧Tab block shift,
/// ⌘/ comment toggle per language, and the line operations — all as string transforms with exact
/// post-edit selections, no NSTextView involved.
final class IndentEngineTests: XCTestCase {

    private func applied(_ e: IndentEngine.Edit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: e.range, with: e.replacement)
    }

    // MARK: indent unit

    func testIndentUnitInference() {
        XCTAssertEqual(IndentEngine.indentUnit(for: "a\n\tb\n"), "\t", "any tab-indented line → tabs")
        XCTAssertEqual(IndentEngine.indentUnit(for: "a\n  b\n    c\n"), "  ", "smallest space indent wins (2)")
        XCTAssertEqual(IndentEngine.indentUnit(for: "a\n    b\n"), "    ", "4-space file → 4")
        XCTAssertEqual(IndentEngine.indentUnit(for: "flat\nfile\n"), "    ", "no indentation anywhere → default 4")
    }

    // MARK: Return auto-indent

    func testNewlineCopiesIndentAndDeepensAfterOpeners() {
        let swift = "func f() {\n    let x = 1\n"
        // caret at end of "    let x = 1" → same indent
        let caret = ("func f() {\n    let x = 1" as NSString).length
        XCTAssertEqual(IndentEngine.newlineInsertion(text: swift, caret: caret, language: .swift), "\n    ")
        // caret after the opening brace → one unit deeper
        let brace = ("func f() {" as NSString).length
        XCTAssertEqual(IndentEngine.newlineInsertion(text: swift, caret: brace, language: .swift), "\n    ")
        // Python: a colon opens a block
        let py = "def f():\n"
        XCTAssertEqual(IndentEngine.newlineInsertion(text: py, caret: 8, language: .python), "\n    ")
        // …but not for C-family
        XCTAssertEqual(IndentEngine.newlineInsertion(text: "case x:\n", caret: 7, language: .swift), "\n")
    }

    // MARK: block shift

    func testShiftIndentsAndOutdentsTheTouchedLines() {
        let text = "one\ntwo\nthree\n"
        let sel = NSRange(location: 0, length: 9)   // reaches into "three" → lines 1-3
        let ind = IndentEngine.shift(text: text, selection: sel, outdent: false)
        XCTAssertEqual(applied(ind, to: text), "    one\n    two\n    three\n")
        // A selection ending EXACTLY at a line start does not touch that line (editor convention).
        let two = IndentEngine.shift(text: text, selection: NSRange(location: 0, length: 8), outdent: false)
        XCTAssertEqual(applied(two, to: text), "    one\n    two\nthree\n")
        let indented = "    one\n    two\n"
        let out = IndentEngine.shift(text: indented, selection: NSRange(location: 0, length: 10), outdent: true)
        XCTAssertEqual(applied(out, to: indented), "one\ntwo\n", "outdent removes one unit per line")
        let tabbed = "\ta\n\tb\n"
        let outTab = IndentEngine.shift(text: tabbed, selection: NSRange(location: 0, length: 4), outdent: true)
        XCTAssertEqual(applied(outTab, to: tabbed), "a\nb\n")
    }

    // MARK: comment toggle

    func testToggleCommentRoundTripsPerLanguage() {
        let swift = "let a = 1\nlet b = 2\n"
        let sel = NSRange(location: 0, length: swift.utf16.count - 1)
        let on = IndentEngine.toggleComment(text: swift, selection: sel, language: .swift)!
        let commented = applied(on, to: swift)
        XCTAssertEqual(commented, "// let a = 1\n// let b = 2\n")
        let off = IndentEngine.toggleComment(text: commented, selection: NSRange(location: 0, length: commented.utf16.count - 1), language: .swift)!
        XCTAssertEqual(applied(off, to: commented), swift, "toggling twice round-trips")

        let py = "    x = 1\n"
        let pyOn = IndentEngine.toggleComment(text: py, selection: NSRange(location: 0, length: 3), language: .python)!
        XCTAssertEqual(applied(pyOn, to: py), "    # x = 1\n", "# for Python, inserted AFTER the leading whitespace")

        XCTAssertNil(IndentEngine.toggleComment(text: "{}", selection: NSRange(location: 0, length: 1), language: .json),
                     "no line comments in JSON → no-op")
        // Mixed commented/uncommented block → comments everything (the 'else' branch)
        let mixed = "// a\nb\n"
        let m = IndentEngine.toggleComment(text: mixed, selection: NSRange(location: 0, length: mixed.utf16.count - 1), language: .swift)!
        XCTAssertEqual(applied(m, to: mixed), "// // a\n// b\n")
    }

    // MARK: line operations

    func testMoveDuplicateDeleteLines() {
        let text = "alpha\nbeta\ngamma\n"
        // move "beta" up
        let up = IndentEngine.moveLines(text: text, selection: NSRange(location: 7, length: 0), up: true)!
        XCTAssertEqual(applied(up, to: text), "beta\nalpha\ngamma\n")
        XCTAssertEqual(up.selection, NSRange(location: 0, length: 5), "the moved block stays selected")
        // move "beta" down
        let down = IndentEngine.moveLines(text: text, selection: NSRange(location: 7, length: 0), up: false)!
        XCTAssertEqual(applied(down, to: text), "alpha\ngamma\nbeta\n")
        // boundaries
        XCTAssertNil(IndentEngine.moveLines(text: text, selection: NSRange(location: 0, length: 0), up: true))
        XCTAssertNil(IndentEngine.moveLines(text: text, selection: NSRange(location: 12, length: 0), up: false))
        // last line WITHOUT a trailing newline survives a move intact
        let noEOL = "a\nb"
        let lastUp = IndentEngine.moveLines(text: noEOL, selection: NSRange(location: 2, length: 0), up: true)!
        XCTAssertEqual(applied(lastUp, to: noEOL), "b\na")

        let dup = IndentEngine.duplicateLines(text: text, selection: NSRange(location: 7, length: 0))
        XCTAssertEqual(applied(dup, to: text), "alpha\nbeta\nbeta\ngamma\n")

        let del = IndentEngine.deleteLines(text: text, selection: NSRange(location: 7, length: 0))
        XCTAssertEqual(applied(del, to: text), "alpha\ngamma\n")
        XCTAssertEqual(del.selection, NSRange(location: 6, length: 0), "caret lands where the next line begins")
    }

    // CRLF regressions: `hasSuffix("\n")` is FALSE for "\r\n" (one grapheme) — these corrupted
    // CRLF files (spurious blank lines from move/duplicate; comment toggle that could never uncomment).
    func testCRLFLineOperationsDoNotCorrupt() {
        let text = "a\r\nb\r\nc\r\n"
        let dup = IndentEngine.duplicateLines(text: text, selection: NSRange(location: 0, length: 0))
        XCTAssertEqual(applied(dup, to: text), "a\r\na\r\nb\r\nc\r\n", "no spurious blank line")
        let down = IndentEngine.moveLines(text: text, selection: NSRange(location: 0, length: 0), up: false)!
        XCTAssertEqual(applied(down, to: text), "b\r\na\r\nc\r\n")
        let up = IndentEngine.moveLines(text: text, selection: NSRange(location: 3, length: 0), up: true)!
        XCTAssertEqual(applied(up, to: text), "b\r\na\r\nc\r\n")
    }

    func testCRLFCommentToggleWithBlankLineUncomments() {
        let commented = "// a\r\n\r\n// b\r\n"
        let off = IndentEngine.toggleComment(text: commented,
                                             selection: NSRange(location: 0, length: commented.utf16.count - 1),
                                             language: .swift)!
        XCTAssertEqual(applied(off, to: commented), "a\r\n\r\nb\r\n",
                       "a blank CRLF line (\"\\r\") must count as blank, not as an uncommented line")
    }

    func testIndentUnitScanIsCapped() {
        // A huge unindented prefix followed by tab-indented lines beyond the 64K cap: the cap wins
        // (default unit) — this is the deliberate trade for keystroke-time O(1)-ish behavior.
        let huge = String(repeating: "x\n", count: 40_000) + "\tindented\n"
        XCTAssertEqual(IndentEngine.indentUnit(for: huge), "    ")
    }

    func testCommentPrefixMap() {
        XCTAssertEqual(IndentEngine.commentPrefix(for: .swift), "//")
        XCTAssertEqual(IndentEngine.commentPrefix(for: .rust), "//")
        XCTAssertEqual(IndentEngine.commentPrefix(for: .python), "#")
        XCTAssertEqual(IndentEngine.commentPrefix(for: .yaml), "#")
        XCTAssertNil(IndentEngine.commentPrefix(for: .markdown))
        XCTAssertNil(IndentEngine.commentPrefix(for: .html))
    }

    // MARK: - smart pairs (auto-close / type-over / wrap / pair-delete / block-Return)

    private func pair(_ text: String, _ sel: NSRange, _ typed: String) -> IndentEngine.PairAction? {
        IndentEngine.pairAction(text: text, selection: sel, typed: typed, language: .swift)
    }

    func testOpenerPairsAtBoundariesOnly() {
        // EOL → pair, caret inside.
        XCTAssertEqual(pair("x = ", NSRange(location: 4, length: 0), "("),
                       .edit(.init(range: NSRange(location: 4, length: 0), replacement: "()",
                                   selection: NSRange(location: 5, length: 0))))
        // Before a word → plain insert (typing around existing code).
        XCTAssertNil(pair("x = foo", NSRange(location: 4, length: 0), "("))
        // Before a closer → pair (nesting).
        XCTAssertNotNil(pair("f()", NSRange(location: 2, length: 0), "("))
    }

    func testOpenerWrapsSelection() {
        let a = pair("call arg here", NSRange(location: 5, length: 3), "(")
        XCTAssertEqual(a, .edit(.init(range: NSRange(location: 5, length: 3), replacement: "(arg)",
                                      selection: NSRange(location: 6, length: 3))),
                       "the selection stays selected inside the new pair")
        XCTAssertEqual(pair("name", NSRange(location: 0, length: 4), "\""),
                       .edit(.init(range: NSRange(location: 0, length: 4), replacement: "\"name\"",
                                   selection: NSRange(location: 1, length: 4))), "quotes wrap too")
    }

    func testCloserAndQuoteStepOver() {
        XCTAssertEqual(pair("f()", NSRange(location: 2, length: 0), ")"), .stepOver)
        XCTAssertEqual(pair("\"s\"", NSRange(location: 2, length: 0), "\""), .stepOver)
        XCTAssertNil(pair("f(x", NSRange(location: 3, length: 0), ")"), "no twin at the caret → plain insert")
    }

    func testQuoteRefusesToPairAfterWordOrQuote() {
        XCTAssertNil(pair("it", NSRange(location: 2, length: 0), "'"), "apostrophe after a word: it's, not it''s")
        XCTAssertNil(pair("\"\"", NSRange(location: 2, length: 0), "\""), "not right after its own kind")
        XCTAssertNotNil(pair("x = ", NSRange(location: 4, length: 0), "\""), "a fresh string still pairs")
    }

    func testPairedBackspaceDeletesBothHalves() {
        XCTAssertEqual(IndentEngine.pairedBackspace(text: "f()", selection: NSRange(location: 2, length: 0)),
                       .init(range: NSRange(location: 1, length: 2), replacement: "",
                             selection: NSRange(location: 1, length: 0)))
        XCTAssertNil(IndentEngine.pairedBackspace(text: "f(x)", selection: NSRange(location: 3, length: 0)),
                     "a non-empty pair deletes normally")
    }

    func testBlockNewlineExpandsBetweenBraces() {
        //          0123456789…       caret between {|} at 11
        let text = "  if (x) {}"
        let e = IndentEngine.blockNewline(text: text, caret: 10, language: .swift)
        XCTAssertEqual(e, .init(range: NSRange(location: 10, length: 0),
                                replacement: "\n    \n  ",           // indent(2) + unit(2) body, closer at indent(2)
                                selection: NSRange(location: 15, length: 0)),
                       "body line at indent+unit, closer on its own line at the original indent")
        XCTAssertNil(IndentEngine.blockNewline(text: "\"\"", caret: 1, language: .swift), "quotes don't block-expand")
        XCTAssertNil(IndentEngine.blockNewline(text: "{x}", caret: 2, language: .swift), "only BETWEEN the pair")
    }

    // MARK: - occurrences (the under-caret usage highlight)

    func testOccurrencesWholeWordAndExclusions() {
        //          0         1         2
        //          0123456789012345678901234567
        let text = "run runner run \"run\" run_x"
        let occ = IndentEngine.occurrences(of: "run", in: text,
                                           excluded: [NSRange(location: 15, length: 5)])   // the "run" string
        XCTAssertEqual(occ, [NSRange(location: 0, length: 3), NSRange(location: 11, length: 3)],
                       "whole words only (not runner/run_x), string span skipped")
        XCTAssertEqual(IndentEngine.occurrences(of: "zz", in: text), [])
    }

    // MARK: - expand selection (the ⌥↑ ladder)

    func testExpandSelectionLadder() {
        //          0123456789012345
        let text = "f(a + (b*c))\ng()"
        var sel = NSRange(location: 7, length: 0)                     // caret at b
        sel = IndentEngine.expandedSelection(text: text, current: sel)!
        XCTAssertEqual(sel, NSRange(location: 7, length: 1), "1: the identifier")
        sel = IndentEngine.expandedSelection(text: text, current: sel)!
        XCTAssertEqual(sel, NSRange(location: 7, length: 3), "2: inside the inner pair — b*c")
        sel = IndentEngine.expandedSelection(text: text, current: sel)!
        XCTAssertEqual(sel, NSRange(location: 6, length: 5), "3: the inner pair — (b*c)")
        sel = IndentEngine.expandedSelection(text: text, current: sel)!
        XCTAssertEqual(sel, NSRange(location: 2, length: 9), "4: inside the outer pair — a + (b*c)")
        sel = IndentEngine.expandedSelection(text: text, current: sel)!
        XCTAssertEqual(sel, NSRange(location: 1, length: 11), "5: the outer pair")
        sel = IndentEngine.expandedSelection(text: text, current: sel)!
        XCTAssertEqual(sel, NSRange(location: 0, length: 13), "6: the line block")
        sel = IndentEngine.expandedSelection(text: text, current: sel)!
        XCTAssertEqual(sel, NSRange(location: 0, length: 16), "7: the whole document")
        XCTAssertNil(IndentEngine.expandedSelection(text: text, current: sel), "nowhere further to grow")
    }

    func testExpandSelectionIgnoresBracketsInStrings() {
        //          0123456789012345
        let text = "f(\"(\" + x)"
        let sel = IndentEngine.expandedSelection(text: text,
                                                 current: NSRange(location: 8, length: 1),   // x selected
                                                 excluded: [NSRange(location: 2, length: 3)])!
        XCTAssertEqual(sel, NSRange(location: 2, length: 7), "the string's paren can't fake an enclosure")
    }

    // MARK: - completion candidates (the local half of ⌃Space)

    func testCompletionCandidatesFrequencyOrderedAndSelfExcluded() {
        let text = "render renderer render renderTick re"
        let out = IndentEngine.completionCandidates(in: text, prefix: "re",
                                                    excluding: NSRange(location: 34, length: 2))   // the "re" being typed
        XCTAssertEqual(out, ["render", "renderTick", "renderer"],
                       "frequency first (render ×2), then name; the typed word itself never suggests")
        XCTAssertEqual(IndentEngine.completionCandidates(in: text, prefix: "zz",
                                                         excluding: NSRange(location: 0, length: 0)), [])
    }

    /// Non-ASCII identifier characters are WORD characters: renaming `run` must never touch the
    /// different identifiers `runé` / `run数` (the old ASCII-only boundary corrupted them).
    func testOccurrencesRespectUnicodeIdentifiers() {
        let text = "run() runé = 1\nrun数 += run\n"
        let occ = IndentEngine.occurrences(of: "run", in: text)
        XCTAssertEqual(occ.map(\.location), [0, (text as NSString).range(of: "run\n").location],
                       "only the two bare `run`s match — runé and run数 are other identifiers")
    }

    func testMemberCandidatesOnlySeeAfterDotWords() {
        let text = "job.run()\nself.runner()\nrun = 1\njob.run()\nx.ru"
        let out = IndentEngine.memberCandidates(in: text, prefix: "ru",
                                                excluding: NSRange(location: 44, length: 2))   // the `ru` being typed
        XCTAssertEqual(out, ["run", "runner"],
                       "member vocabulary = words after a dot (run ×2 outranks runner); the bare `run = 1` doesn't count")
        XCTAssertEqual(IndentEngine.memberCandidates(in: "plain words only", prefix: "pl",
                                                     excluding: NSRange(location: 0, length: 0)), [],
                       "no dot-position words at all")
    }

    // MARK: - lineCol (the header's Ln/Col readout)

    func testLineColBasics() {
        let text = "one\ntwo\nthree"
        XCTAssertEqual(IndentEngine.lineCol(text: text, caret: 0).line, 1)
        XCTAssertEqual(IndentEngine.lineCol(text: text, caret: 0).col, 1)
        XCTAssertEqual(IndentEngine.lineCol(text: text, caret: 3).col, 4, "end of 'one'")
        XCTAssertEqual(IndentEngine.lineCol(text: text, caret: 4).line, 2, "just after the first \\n")
        XCTAssertEqual(IndentEngine.lineCol(text: text, caret: 4).col, 1)
        XCTAssertEqual(IndentEngine.lineCol(text: text, caret: 10).line, 3)
        XCTAssertEqual(IndentEngine.lineCol(text: text, caret: 999).line, 3, "clamped to the end")
        XCTAssertEqual(IndentEngine.lineCol(text: "", caret: 0).line, 1, "empty buffer is Ln 1, Col 1")
    }

    // MARK: - rangeOfLines (spotlight + ⌘L share this walk)

    func testRangeOfLines() {
        let text = "aa\nbb\ncc\n"          // 3 lines, trailing newline
        XCTAssertEqual(IndentEngine.rangeOfLines(1...1, in: text), NSRange(location: 0, length: 3))
        XCTAssertEqual(IndentEngine.rangeOfLines(2...3, in: text), NSRange(location: 3, length: 6))
        XCTAssertEqual(IndentEngine.rangeOfLines(2...99, in: text), NSRange(location: 3, length: 6),
                       "the upper bound clamps to the last line")
        XCTAssertEqual(IndentEngine.rangeOfLines(99...99, in: text), NSRange(location: 6, length: 3),
                       "a start past EOF lands on the last line (⌘L's clamp)")
        XCTAssertEqual(IndentEngine.rangeOfLines(1...1, in: "solo"), NSRange(location: 0, length: 4),
                       "no trailing newline")
        XCTAssertNil(IndentEngine.rangeOfLines(1...1, in: ""), "empty buffer → nil")
    }

    // MARK: - matchBracket (the pair highlight)

    private func match(_ text: String, _ caret: Int, excluded: [NSRange] = []) -> (Int, Int)? {
        IndentEngine.matchBracket(text: text, caret: caret, excluded: excluded)
            .map { ($0.0.location, $0.1.location) }
    }

    func testMatchBracketSimpleAndNested() {
        //          0123456789
        let text = "f(a, (b))"
        XCTAssertEqual(match(text, 2)?.0, 1, "caret after '(' picks it")
        XCTAssertEqual(match(text, 2)?.1, 8, "…and its mate is the OUTER ')'")
        XCTAssertEqual(match(text, 9)?.0, 8, "caret after the final ')'")
        XCTAssertEqual(match(text, 9)?.1, 1)
        XCTAssertEqual(match(text, 6)?.1, 7, "inner pair matches inner")
        XCTAssertNil(match(text, 4), "no bracket at the caret → nil")
    }

    func testMatchBracketIsFamilySpecific() {
        //          0123456
        let text = "([a]b)"
        XCTAssertEqual(match(text, 1)?.1, 5, "'(' skips the [] family and finds ')'")
        XCTAssertEqual(match(text, 2)?.1, 3, "'[' matches ']' ignoring the parens")
    }

    func testMatchBracketPrefersLeftAndHonorsExclusions() {
        //              012345
        XCTAssertEqual(match("(a)(b)", 3)?.0, 2, "between ')(' the LEFT (matched) bracket wins")
        XCTAssertEqual(match("(a)(b)", 3)?.1, 0)
        XCTAssertEqual(match(")(x)", 1)?.0, 1, "an UNMATCHED left bracket falls through to the right one")
        XCTAssertEqual(match(")(x)", 1)?.1, 3)
        //             0123456789012
        let s      = #"f("(", (a))"#          // the '(' inside the string must not fool the scan
        let string = NSRange(location: 2, length: 3)   // "("
        XCTAssertEqual(match(s, 2, excluded: [string])?.1, 10, "the mate scan skips string spans")
        XCTAssertNil(match(s, 4, excluded: [string]), "a bracket INSIDE a string is not a candidate")
    }

    func testMatchBracketUnmatchedIsNil() {
        XCTAssertNil(match("(((", 1), "no mate anywhere → nil")
        XCTAssertNil(match("", 0))
    }
}
