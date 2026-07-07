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
