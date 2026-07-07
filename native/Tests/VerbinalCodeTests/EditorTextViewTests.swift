import XCTest
import AppKit
import ParserKit
@testable import VerbinalCode

/// Integration coverage for EditorTextView — the NSTextView subclass that routes typing through the
/// (separately unit-tested) IndentEngine. These exercise the REAL view end-to-end: key/menu command →
/// engine → applied to the text storage, incl. the single-undo-group + IME-guard plumbing the pure
/// engine tests can't reach.
@MainActor
final class EditorTextViewTests: XCTestCase {

    private func makeView(_ text: String, language: Language = .swift) -> EditorTextView {
        let storage = NSTextStorage(string: text)
        let lm = NSLayoutManager(); storage.addLayoutManager(lm)
        let tc = NSTextContainer(size: NSSize(width: 400, height: 10_000)); lm.addTextContainer(tc)
        let tv = EditorTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 400), textContainer: tc)
        tv.isEditable = true; tv.allowsUndo = true
        tv.editorLanguage = language
        tv.string = text
        return tv
    }

    /// Return after a brace inserts a newline + one indent level (the engine's rule, applied to the view).
    func testReturnAutoIndentsThroughTheEngine() {
        let tv = makeView("func f() {")
        tv.setSelectedRange(NSRange(location: 10, length: 0))   // end of "func f() {"
        tv.insertNewline(nil)
        XCTAssertEqual(tv.string, "func f() {\n    ", "Return copied the (empty) indent + one unit after the {")
    }

    /// Tab on a caret inserts the file's inferred indent unit (here 4 spaces — the default).
    func testTabInsertsIndentUnit() {
        let tv = makeView("x")
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.insertTab(nil)
        XCTAssertEqual(tv.string, "    x")
    }

    /// ⌘/ toggles a line comment, and toggling again removes it (round-trip) — via the responder action.
    func testToggleCommentRoundTripsOnTheView() {
        let tv = makeView("let a = 1")
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.toggleComment(nil)
        XCTAssertEqual(tv.string, "// let a = 1")
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.toggleComment(nil)
        XCTAssertEqual(tv.string, "let a = 1", "second toggle uncomments")
    }

    /// Line ops apply through the view (duplicate / move / delete route the engine result into the storage).
    func testLineOpsApplyThroughTheView() {
        let tv = makeView("alpha\nbeta\ngamma\n")
        tv.setSelectedRange(NSRange(location: 0, length: 0))   // on "alpha"
        tv.duplicateLine(nil)
        XCTAssertEqual(tv.string, "alpha\nalpha\nbeta\ngamma\n")

        let mv = makeView("alpha\nbeta\ngamma\n")
        mv.setSelectedRange(NSRange(location: 6, length: 0))   // on "beta"
        mv.moveLineDown(nil)
        XCTAssertEqual(mv.string, "alpha\ngamma\nbeta\n")

        let del = makeView("alpha\nbeta\ngamma\n")
        del.setSelectedRange(NSRange(location: 6, length: 0))  // on "beta"
        del.deleteLine(nil)
        XCTAssertEqual(del.string, "alpha\ngamma\n")
    }

    /// A plain keystroke, as AppKit delivers it (replacementRange = {NSNotFound, 0} → "at the selection").
    private func type(_ tv: EditorTextView, _ s: String) {
        tv.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// The smart-pair typing loop end-to-end: open → pair; type the closer → step OVER (no doubling);
    /// backspace inside the empty pair → both halves gone.
    func testSmartPairTypeOverAndPairDelete() {
        let tv = makeView("x = ")
        tv.setSelectedRange(NSRange(location: 4, length: 0))
        type(tv, "(")
        XCTAssertEqual(tv.string, "x = ()")
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 5, length: 0), "caret inside the pair")
        type(tv, ")")
        XCTAssertEqual(tv.string, "x = ()", "typing the closer steps over — never `())`")
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 6, length: 0))
        tv.setSelectedRange(NSRange(location: 5, length: 0))
        tv.deleteBackward(nil)
        XCTAssertEqual(tv.string, "x = ", "backspace in the empty pair removes both halves")
    }

    func testSmartPairWrapsSelection() {
        let tv = makeView("hello")
        tv.setSelectedRange(NSRange(location: 0, length: 5))
        type(tv, "\"")
        XCTAssertEqual(tv.string, "\"hello\"")
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 1, length: 5), "the wrapped text stays selected")
    }

    func testReturnBetweenBracesExpandsBlock() {
        let tv = makeView("if x {}")
        tv.setSelectedRange(NSRange(location: 6, length: 0))   // between {|}
        tv.insertNewline(nil)
        XCTAssertEqual(tv.string, "if x {\n    \n}", "body line + closer on its own line")
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 11, length: 0), "caret at the indented body")
    }

    /// ⌥↑ grows the selection structurally; ⌥↓ walks back down the same ladder; an edit clears it.
    func testExpandShrinkSelectionRoundTrip() {
        let tv = makeView("f(a + b)")
        tv.setSelectedRange(NSRange(location: 2, length: 0))    // caret at a
        tv.expandSelection(nil)
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 2, length: 1), "word")
        tv.expandSelection(nil)
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 2, length: 5), "inside the pair")
        tv.expandSelection(nil)
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 1, length: 7), "the pair")
        tv.shrinkSelection(nil)
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 2, length: 5), "⌥↓ steps back down")
        tv.shrinkSelection(nil)
        XCTAssertEqual(tv.selectedRange(), NSRange(location: 2, length: 1))
    }

    /// A plain keystroke into the view, as AppKit delivers it.
    private func typeKey(_ tv: EditorTextView, _ s: String) {
        tv.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// The multi-caret loop: ⌃G selects the word, ⌃G again adds the next occurrence; typing runs a
    /// VISIBLE session — each keystroke rewrites every site with the growing text (g → go), which
    /// stays selected at all sites; backspace un-types; one undo per keystroke walks back the session.
    func testMultiCaretAddNextTypeSessionAndBackspace() {
        let tv = makeView("let run = 1\ncall(run)\n")
        tv.setSelectedRange(NSRange(location: 5, length: 0))     // caret in the first `run`
        tv.addNextOccurrence(nil)
        XCTAssertEqual(tv.selectedRanges.map(\.rangeValue), [NSRange(location: 4, length: 3)], "first ⌃G = the word")
        tv.addNextOccurrence(nil)
        XCTAssertEqual(tv.selectedRanges.map(\.rangeValue),
                       [NSRange(location: 4, length: 3), NSRange(location: 17, length: 3)], "second ⌃G adds the next")

        typeKey(tv, "g")
        XCTAssertEqual(tv.string, "let g = 1\ncall(g)\n", "first keystroke replaces BOTH occurrences")
        typeKey(tv, "o")
        XCTAssertEqual(tv.string, "let go = 1\ncall(go)\n", "the session APPENDS at every site")
        XCTAssertEqual(tv.selectedRanges.map(\.rangeValue),
                       [NSRange(location: 4, length: 2), NSRange(location: 16, length: 2)],
                       "the inserted text stays visibly selected at each site")

        tv.deleteBackward(nil)
        XCTAssertEqual(tv.string, "let g = 1\ncall(g)\n", "backspace un-types one character everywhere")
    }

    /// ⌃G from an IDENTIFIER is whole-word (runner is a different symbol) and, starting on the LAST
    /// occurrence, wraps past already-selected matches until every site is reachable.
    func testAddNextOccurrenceWholeWordAndWrap() {
        let tv = makeView("run a\nrunner b\nrun c\nrun d\n")
        let lastRun = (tv.string as NSString).range(of: "run d").location
        tv.setSelectedRange(NSRange(location: lastRun + 1, length: 0))   // caret in the LAST run
        tv.addNextOccurrence(nil)                                        // selects the word
        tv.addNextOccurrence(nil)                                        // wraps to the FIRST
        tv.addNextOccurrence(nil)                                        // then the middle one
        let sels = tv.selectedRanges.map(\.rangeValue)
        XCTAssertEqual(sels.count, 3)
        XCTAssertFalse(sels.contains { (tv.string as NSString).substring(with: $0) != "run" })
        XCTAssertFalse(sels.contains { NSLocationInRange((tv.string as NSString).range(of: "runner").location, $0) },
                       "whole-word: runner never joins")
        tv.addNextOccurrence(nil)   // all found → beep, no change
        XCTAssertEqual(tv.selectedRanges.count, 3)
    }

    func testMultiCaretSelectAllAndDelete() {
        let tv = makeView("hop hop hop")
        tv.setSelectedRange(NSRange(location: 0, length: 3))
        tv.selectAllOccurrences(nil)
        XCTAssertEqual(tv.selectedRanges.count, 3, "⌃⌘G grabs all three")
        tv.deleteBackward(nil)        // fresh multi-selection (no session) → delete the contents
        XCTAssertEqual(tv.string, "  ", "all three occurrences deleted in one change")
    }

    /// ⌃⌘G caps at 1000 sites — a minified one-liner must not freeze the view in selections.
    func testSelectAllOccurrencesCaps() {
        let tv = makeView(String(repeating: "ab ", count: 1500))
        tv.setSelectedRange(NSRange(location: 0, length: 2))
        tv.selectAllOccurrences(nil)
        XCTAssertEqual(tv.selectedRanges.count, 1000, "capped")
    }

    /// Multi-caret WINS over pair-delete: two carets inside empty pairs backspace one char per site
    /// (reordering these branches would rewrite only the primary caret's pair and desync the rest).
    func testMultiCaretBeatsPairedBackspace() {
        let tv = makeView("() ()")
        tv.selectedRanges = [NSValue(range: NSRange(location: 1, length: 0)),
                             NSValue(range: NSRange(location: 4, length: 0))]
        if tv.selectedRanges.count == 2 {   // zero-length extras survive only when AppKit keeps them
            tv.deleteBackward(nil)
            XCTAssertEqual(tv.string, ") )", "one char per site — no pair magic in multi mode")
        } else {
            // AppKit collapsed the extra insertion point (its documented limitation) — single-caret
            // pair-delete applies instead; both outcomes are pinned so a behavior flip is loud.
            tv.deleteBackward(nil)
            XCTAssertEqual(tv.string, " ()", "single caret → pair-delete removed both halves")
        }
    }

    /// Smart pairs stand down in multi-caret mode: a `(` types plainly at every site (no pair spam).
    func testMultiCaretSkipsSmartPairs() {
        let tv = makeView("fooX barX")
        tv.selectedRanges = [NSValue(range: NSRange(location: 3, length: 1)),
                             NSValue(range: NSRange(location: 8, length: 1))]
        typeKey(tv, "(")
        XCTAssertEqual(tv.string, "foo( bar(", "plain replacement at both sites — no auto-close in multi mode")
    }

    /// The whole multi-edit is undoable (one step per keystroke) when a window supplies the undo
    /// manager, exactly as in the app.
    func testMultiCaretUndoRestores() {
        let tv = makeView("hop hop")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView()
        window.contentView?.addSubview(tv)
        tv.setSelectedRange(NSRange(location: 0, length: 3))
        tv.selectAllOccurrences(nil)
        typeKey(tv, "z")
        XCTAssertEqual(tv.string, "z z")
        tv.undoManager?.undo()
        XCTAssertEqual(tv.string, "hop hop", "one undo restores the whole multi-edit")
    }

    /// An engine command during IME composition must be a no-op (never rewrite under marked text).
    func testCommandDuringMarkedTextIsNoOp() {
        let tv = makeView("let a = 1")
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.setMarkedText("あ", selectedRange: NSRange(location: 0, length: 1), replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(tv.hasMarkedText())
        let before = tv.string
        tv.toggleComment(nil)   // guarded: apply() beeps + returns while composing
        XCTAssertEqual(tv.string, before, "no engine edit is applied under marked text")
        tv.unmarkText()
    }
}
