import AppKit
import ParserKit

/// The Code panel's text view: a thin NSTextView subclass that routes the typing features through
/// the pure `IndentEngine` — auto-indent on Return, file-inferred Tab / ⇧Tab block shift, ⌘/ comment
/// toggle, and the line operations — each applied as ONE undoable change. All decisions live in the
/// engine (unit-tested); this class only owns the NSTextView plumbing.
final class EditorTextView: NSTextView {
    /// Set by the editor host on file switch — drives comment prefixes + Python-aware indent.
    var editorLanguage: Language = .plain

    // MARK: key commands

    override func insertNewline(_ sender: Any?) {
        let sel = selectedRange()
        // During IME composition (Japanese/Chinese/Korean marked text) let AppKit handle the key —
        // rewriting the buffer under a marked range desyncs the input context.
        guard !hasMarkedText(), sel.length == 0 else { super.insertNewline(sender); return }
        let insertion = IndentEngine.newlineInsertion(text: string, caret: sel.location, language: editorLanguage)
        insertText(insertion, replacementRange: sel)   // one undoable insert; delegate's textDidChange fires
    }

    override func insertTab(_ sender: Any?) {
        guard !hasMarkedText() else { super.insertTab(sender); return }
        let sel = selectedRange()
        if isMultiline(sel) {
            apply(IndentEngine.shift(text: string, selection: sel, outdent: false))
        } else {
            insertText(IndentEngine.indentUnit(for: string), replacementRange: sel)
        }
    }

    override func insertBacktab(_ sender: Any?) {
        guard !hasMarkedText() else { super.insertBacktab(sender); return }
        apply(IndentEngine.shift(text: string, selection: selectedRange(), outdent: true))
    }

    // MARK: menu commands (Edit menu, responder chain)

    @objc func toggleComment(_ sender: Any?) {
        guard let edit = IndentEngine.toggleComment(text: string, selection: selectedRange(),
                                                    language: editorLanguage) else { NSSound.beep(); return }
        apply(edit)
    }
    @objc func shiftRight(_ sender: Any?) { apply(IndentEngine.shift(text: string, selection: selectedRange(), outdent: false)) }
    @objc func shiftLeft(_ sender: Any?)  { apply(IndentEngine.shift(text: string, selection: selectedRange(), outdent: true)) }
    @objc func moveLineUp(_ sender: Any?) {
        guard let e = IndentEngine.moveLines(text: string, selection: selectedRange(), up: true) else { return }
        apply(e)
    }
    @objc func moveLineDown(_ sender: Any?) {
        guard let e = IndentEngine.moveLines(text: string, selection: selectedRange(), up: false) else { return }
        apply(e)
    }
    @objc func duplicateLine(_ sender: Any?) { apply(IndentEngine.duplicateLines(text: string, selection: selectedRange())) }
    @objc func deleteLine(_ sender: Any?)    { apply(IndentEngine.deleteLines(text: string, selection: selectedRange())) }

    /// Go to Line… (⌘L): a small modal prompt, then select + scroll that line to center.
    @objc func goToLine(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Go to Line"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        field.placeholderString = "line number"
        alert.accessoryView = field
        alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn, let n = Int(field.stringValue), n > 0 else { return }
        let ns = string as NSString
        var lineStart = 0, line = 1
        while line < n, lineStart < ns.length {
            lineStart = NSMaxRange(ns.lineRange(for: NSRange(location: lineStart, length: 0)))
            line += 1
        }
        let range = ns.lineRange(for: NSRange(location: min(lineStart, max(0, ns.length - 1)), length: 0))
        setSelectedRange(NSRange(location: range.location, length: 0))
        scrollRangeToVisible(range)
        window?.makeFirstResponder(self)
    }

    // Only offer menu commands that make sense right now (e.g. ⌘/ where the language has line comments).
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(toggleComment(_:)) {
            return IndentEngine.commentPrefix(for: editorLanguage) != nil && isEditable
        }
        if item.action == #selector(shiftRight(_:)) || item.action == #selector(shiftLeft(_:))
            || item.action == #selector(moveLineUp(_:)) || item.action == #selector(moveLineDown(_:))
            || item.action == #selector(duplicateLine(_:)) || item.action == #selector(deleteLine(_:)) {
            return isEditable
        }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: engine plumbing

    private func isMultiline(_ sel: NSRange) -> Bool {
        guard sel.length > 0 else { return false }
        return (string as NSString).substring(with: sel).contains("\n")
    }

    /// Apply one engine `Edit` as a single undoable change (shouldChange → replace → didChange),
    /// then restore the engine's post-edit selection.
    private func apply(_ edit: IndentEngine.Edit) {
        guard !hasMarkedText() else { NSSound.beep(); return }   // never rewrite under IME composition
        guard shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
        textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
        didChangeText()
        let len = (string as NSString).length
        let lo = max(0, min(edit.selection.location, len))
        let hi = max(lo, min(NSMaxRange(edit.selection), len))
        setSelectedRange(NSRange(location: lo, length: hi - lo))
    }
}
