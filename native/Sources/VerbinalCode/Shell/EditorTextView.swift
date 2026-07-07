import AppKit
import ParserKit

/// The Code panel's text view: a thin NSTextView subclass that routes the typing features through
/// the pure `IndentEngine` — auto-indent on Return, file-inferred Tab / ⇧Tab block shift, ⌘/ comment
/// toggle, and the line operations — each applied as ONE undoable change. All decisions live in the
/// engine (unit-tested); this class only owns the NSTextView plumbing.
final class EditorTextView: NSTextView {
    /// Set by the editor host on file switch — drives comment prefixes + Python-aware indent.
    var editorLanguage: Language = .plain
    /// String/comment token spans from the highlight pipeline (set by the coordinator) — the bracket
    /// walks in expand-selection must not be fooled by a paren inside a string literal.
    var excludedSpans: () -> [NSRange] = { [] }
    private var shrinkStack: [NSRange] = []   // ⌥↑ history that ⌥↓ walks back down
    /// Edits invalidate the expand history (ranges no longer mean the same text).
    func clearShrinkStack() { shrinkStack = [] }

    // MARK: key commands

    override func insertNewline(_ sender: Any?) {
        let sel = selectedRange()
        // During IME composition (Japanese/Chinese/Korean marked text) let AppKit handle the key —
        // rewriting the buffer under a marked range desyncs the input context.
        guard !hasMarkedText(), sel.length == 0 else { super.insertNewline(sender); return }
        // Return BETWEEN a pair — `{|}` — expands the block (body line + closer on its own line).
        if let block = IndentEngine.blockNewline(text: string, caret: sel.location, language: editorLanguage) {
            apply(block); return
        }
        let insertion = IndentEngine.newlineInsertion(text: string, caret: sel.location, language: editorLanguage)
        insertText(insertion, replacementRange: sel)   // one undoable insert; delegate's textDidChange fires
    }

    /// Smart pairs: auto-close at boundaries, wrap a selection, STEP OVER an already-present closer.
    /// Only plain single-character keystrokes are intercepted — IME composition, paste, and every
    /// programmatic insert go straight through.
    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        if !hasMarkedText(), replacementRange.location == NSNotFound,   // a plain keystroke, not a targeted replace
           let s = insertString as? String,
           let action = IndentEngine.pairAction(text: string, selection: selectedRange(),
                                                typed: s, language: editorLanguage) {
            switch action {
            case .stepOver:
                setSelectedRange(NSRange(location: selectedRange().location + 1, length: 0))
                return
            case .edit(let e):
                apply(e); return
            }
        }
        super.insertText(insertString, replacementRange: replacementRange)
    }

    /// Backspace inside an empty pair deletes both halves — undoing an auto-close with one key.
    override func deleteBackward(_ sender: Any?) {
        if !hasMarkedText(), let e = IndentEngine.pairedBackspace(text: string, selection: selectedRange()) {
            apply(e); return
        }
        super.deleteBackward(sender)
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

    /// ⌥↑: grow the selection structurally — identifier → inside the enclosing pair → the pair →
    /// outward → line → whole file (IntelliJ's Extend Selection).
    @objc func expandSelection(_ sender: Any?) {
        let sel = selectedRange()
        guard let bigger = IndentEngine.expandedSelection(text: string, current: sel,
                                                          excluded: excludedSpans()) else { NSSound.beep(); return }
        shrinkStack.append(sel)
        setSelectedRange(bigger)
        scrollRangeToVisible(bigger)
    }

    /// ⌥↓: step back down the ⌥↑ ladder (valid while the expanded selection is still in place).
    @objc func shrinkSelection(_ sender: Any?) {
        let sel = selectedRange()
        guard let prev = shrinkStack.popLast(),
              prev.location >= sel.location, NSMaxRange(prev) <= NSMaxRange(sel) else {
            shrinkStack = []; NSSound.beep(); return
        }
        setSelectedRange(prev)
    }

    /// The identifier at the caret (or nil) — shared by the definition/caller commands + their menus.
    private var identifierAtCaret: (name: String, range: NSRange)? {
        IndentEngine.identifierAt(text: string, caret: selectedRange().location)
    }

    /// ⌃⌘J: jump to the definition of the identifier at the caret (analyzer graph; same-file wins).
    @objc func jumpToDefinition(_ sender: Any?) {
        guard let (name, _) = identifierAtCaret else { NSSound.beep(); return }
        AppModel.shared.jumpToDefinition(named: name, from: AppModel.shared.document.path)
    }

    /// ⌃⌘K: list everything that calls the identifier at the caret (opens the Search tab).
    @objc func findCallers(_ sender: Any?) {
        guard let (name, _) = identifierAtCaret else { NSSound.beep(); return }
        AppModel.shared.findCallers(named: name, from: AppModel.shared.document.path)
    }

    /// ⇧F6: rename the identifier at the caret — same-file applies immediately (one undoable buffer
    /// replacement); cross-file previews in the Search tab with an Apply bar.
    @objc func renameSymbol(_ sender: Any?) {
        guard let (name, _) = identifierAtCaret else { NSSound.beep(); return }
        let alert = NSAlert()
        alert.messageText = "Rename “\(name)”"
        alert.informativeText = "Every whole-word use outside strings and comments, across the repo."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = name
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        _ = AppModel.shared.renameSymbol(name, to: field.stringValue.trimmingCharacters(in: .whitespaces))
    }

    /// Right-click: prepend definition/caller jumps for the identifier UNDER THE CLICK (not the
    /// caret) to the standard text-view menu.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let p = convert(event.locationInWindow, from: nil)
        let idx = characterIndexForInsertion(at: p)
        if let (name, _) = IndentEngine.identifierAt(text: string, caret: idx) {
            let path = AppModel.shared.document.path
            menu.insertItem(ClosureMenuItem("Jump to Definition of “\(name)”") {
                AppModel.shared.jumpToDefinition(named: name, from: path)
            }, at: 0)
            menu.insertItem(ClosureMenuItem("Find Callers of “\(name)”") {
                AppModel.shared.findCallers(named: name, from: path)
            }, at: 1)
            var extra = 2
            // A function DEFINED in this file can emigrate — the CodeWorld refactor, from the text side.
            if let path, AppModel.shared.functionsByFile[path]?.contains(where: { $0.name == name }) == true {
                menu.insertItem(ClosureMenuItem("Move “\(name)” to File…") {
                    Self.promptMoveFunction(name: name, from: path)
                }, at: 2)
                extra = 3
            }
            menu.insertItem(.separator(), at: extra)
        }
        return menu
    }

    /// The Move-to-File prompt: a target path (new files allowed — directories are created).
    private static func promptMoveFunction(name: String, from: String) {
        let alert = NSAlert()
        alert.messageText = "Move “\(name)” to file"
        alert.informativeText = "The function's block moves to the END of the target (created if new). Imports and references stay yours to reconcile."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "repo-relative path, e.g. src/utils.py"
        alert.accessoryView = field
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let to = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !to.isEmpty else { return }
        _ = AppModel.shared.moveFunction(named: name, from: from, to: to)
    }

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
        guard let range = IndentEngine.rangeOfLines(n...n, in: string) else { return }   // clamps past-EOF to the last line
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
        if item.action == #selector(jumpToDefinition(_:)) || item.action == #selector(findCallers(_:)) {
            return identifierAtCaret != nil
        }
        if item.action == #selector(renameSymbol(_:)) {
            return identifierAtCaret != nil && isEditable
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
        setSelectedRange(IndentEngine.clamp(edit.selection, (string as NSString).length))
    }
}
