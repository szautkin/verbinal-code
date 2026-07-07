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
        if isMultiSelection, !hasMarkedText() {   // Return at every site (plain \n — no per-site auto-indent yet)
            let session = activeMultiSession
            multiReplace(selectedRanges.map(\.rangeValue), with: (session?.text ?? "") + "\n")
            return
        }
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
        // Multi-caret typing first: every selected range gets the keystroke as one undoable change.
        // A live session APPENDS (the sites hold "g"; typing o writes "go" everywhere).
        if isMultiSelection, !hasMarkedText(), replacementRange.location == NSNotFound,
           let s = insertString as? String {
            let session = activeMultiSession
            multiReplace(selectedRanges.map(\.rangeValue), with: (session?.text ?? "") + s)
            return
        }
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
    /// With multiple carets, deletes at EVERY one as a single undoable change.
    override func deleteBackward(_ sender: Any?) {
        if isMultiSelection, !hasMarkedText() {
            if let session = activeMultiSession, !session.text.isEmpty {   // un-type one character everywhere
                multiReplace(session.ranges, with: String(session.text.dropLast()))
                return
            }
            let targets = selectedRanges.map(\.rangeValue).map { r -> NSRange in
                r.length > 0 ? r : NSRange(location: max(0, r.location - 1), length: r.location > 0 ? 1 : 0)
            }.filter { $0.length > 0 }
            if !targets.isEmpty { multiReplace(targets, with: "") }
            return
        }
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

    // MARK: multi-caret — WebStorm's ⌃G / ⌃⌘G on NSTextView's native discontiguous selection.
    // Typing, Return, and backspace act on EVERY range as ONE undoable change; clicking collapses.

    /// Every match of the needle, capped at 1000 (a minified file must not freeze the view):
    /// WHOLE-WORD when the needle is a bare identifier (⌃G on `run` must not grab `runner` — the
    /// typing session would corrupt it), plain substring for explicit non-identifier selections.
    private func matchRanges(of needle: String) -> [NSRange] {
        if RenameSymbol.isValidIdentifier(needle) {
            return IndentEngine.occurrences(of: needle, in: string, excluded: [], cap: 1000)
        }
        let ns = string as NSString
        var out: [NSRange] = []
        var at = 0
        while at < ns.length, out.count < 1000 {
            let r = ns.range(of: needle, options: [], range: NSRange(location: at, length: ns.length - at))
            guard r.location != NSNotFound else { break }
            out.append(r)
            at = NSMaxRange(r)
        }
        return out
    }

    /// ⌃G: first press selects the identifier at the caret; each further press ADDS the next
    /// occurrence, wrapping and SKIPPING already-selected matches (starting on the last occurrence
    /// must still reach all the others). Type to replace them all.
    @objc func addNextOccurrence(_ sender: Any?) {
        var ranges = selectedRanges.map(\.rangeValue)
        guard let last = ranges.max(by: { NSMaxRange($0) < NSMaxRange($1) }) else { return }
        if last.length == 0 {
            guard let (_, r) = IndentEngine.identifierAt(text: string, caret: last.location) else { NSSound.beep(); return }
            selectedRanges = [NSValue(range: r)]
            return
        }
        let all = matchRanges(of: (string as NSString).substring(with: last))
        let selected = Set(ranges)
        guard let found = all.first(where: { $0.location >= NSMaxRange(last) && !selected.contains($0) })
                ?? all.first(where: { !selected.contains($0) }) else { NSSound.beep(); return }
        ranges.append(found)
        selectedRanges = ranges.sorted { $0.location < $1.location }.map { NSValue(range: $0) }
        scrollRangeToVisible(found)
    }

    /// ⌃⌘G: select EVERY occurrence of the selection (or the identifier at the caret) at once.
    @objc func selectAllOccurrences(_ sender: Any?) {
        let sel = selectedRange()
        let needle: String
        if sel.length > 0 { needle = (string as NSString).substring(with: sel) }
        else if let (name, _) = IndentEngine.identifierAt(text: string, caret: sel.location) { needle = name }
        else { NSSound.beep(); return }
        let out = matchRanges(of: needle)
        guard out.count > 1 else { NSSound.beep(); return }
        selectedRanges = out.map { NSValue(range: $0) }
    }

    /// A live multi-edit typing session: what we last inserted at every site, and where it now sits.
    /// NSTextView supports multiple non-empty selections but only ONE insertion point — so instead of
    /// invisible phantom carets, the inserted text STAYS SELECTED at every site (visible!), and the
    /// session translates the next keystroke into an append ("g" → "go" → "gone"); backspace un-types.
    /// Any selection change that isn't ours ends the session.
    private var multiTyping: (text: String, ranges: [NSRange])?

    /// The heart of multi-caret editing: replace EVERY range with `s` as one undoable change, then
    /// keep each replacement SELECTED (the visible multi-site anchor for continued typing).
    private func multiReplace(_ ranges: [NSRange], with s: String) {
        var seen = Set<NSRange>()
        var sorted: [NSRange] = []
        for r in ranges.filter({ seen.insert($0).inserted }).sorted(by: { $0.location < $1.location }) {
            if let prev = sorted.last, NSMaxRange(prev) > r.location { continue }   // overlap → drop (back-to-front replace would corrupt)
            sorted.append(r)
        }
        guard !sorted.isEmpty,
              shouldChangeText(inRanges: sorted.map { NSValue(range: $0) },
                               replacementStrings: Array(repeating: s, count: sorted.count)),
              let ts = textStorage else { NSSound.beep(); return }
        ts.beginEditing()
        for r in sorted.reversed() { ts.replaceCharacters(in: r, with: s) }
        ts.endEditing()
        didChangeText()
        var landed: [NSRange] = []
        var delta = 0
        let len = (s as NSString).length
        for r in sorted {
            landed.append(NSRange(location: r.location + delta, length: len))
            delta += len - r.length
        }
        if len > 0, landed.count > 1 {
            selectedRanges = landed.map { NSValue(range: $0) }
            multiTyping = (s, landed)
        } else {   // an empty replacement leaves nothing selectable — collapse to the first site
            multiTyping = nil
            setSelectedRange(NSRange(location: landed.first?.location ?? 0, length: 0))
        }
    }

    /// True while more than one range is selected (the multi-caret editing mode).
    private var isMultiSelection: Bool { selectedRanges.count > 1 }

    /// The active typing session, iff the current selection is still exactly what we last set.
    private var activeMultiSession: (text: String, ranges: [NSRange])? {
        guard let mt = multiTyping, selectedRanges.map(\.rangeValue) == mt.ranges else { return nil }
        return mt
    }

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

    /// ⌥⌘M: extract the selected lines into a new function (Python; dataflow decides params/returns).
    @objc func extractFunction(_ sender: Any?) {
        let sel = selectedRange()
        guard sel.length > 0, let path = AppModel.shared.document.path else { NSSound.beep(); return }
        let startLine = IndentEngine.lineCol(text: string, caret: sel.location).line
        let endLine = IndentEngine.lineCol(text: string, caret: max(sel.location, NSMaxRange(sel) - 1)).line
        let alert = NSAlert()
        alert.messageText = "Extract Function"
        alert.informativeText = "Lines \(startLine)–\(endLine) become a new function above this one; parameters and returns come from dataflow."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.placeholderString = "new function name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Extract")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        _ = AppModel.shared.extractFunction(path: path, lines: startLine...endLine,
                                            newName: field.stringValue.trimmingCharacters(in: .whitespaces))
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
        // The caret's file+line lets the model try the SEMANTIC scope first (a Python local/param
        // renames only inside its function).
        let context = AppModel.shared.document.path.map {
            (path: $0, line: IndentEngine.lineCol(text: string, caret: selectedRange().location).line)
        }
        _ = AppModel.shared.renameSymbol(name, to: field.stringValue.trimmingCharacters(in: .whitespaces),
                                         context: context)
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
                let clickLine = IndentEngine.lineCol(text: string, caret: idx).line
                menu.insertItem(ClosureMenuItem("Move “\(name)” to File…") {
                    Self.promptMoveFunction(name: name, from: path, nearLine: clickLine)
                }, at: 2)
                extra = 3
            }
            menu.insertItem(.separator(), at: extra)
        }
        return menu
    }

    /// The Move-to-File prompt: a target path (new files allowed — directories are created).
    /// `nearLine` (the click line) disambiguates same-named defs — two classes' `__init__`s.
    private static func promptMoveFunction(name: String, from: String, nearLine: Int) {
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
        _ = AppModel.shared.moveFunction(named: name, from: from, to: to, nearLine: nearLine)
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
        if item.action == #selector(extractFunction(_:)) {
            return selectedRange().length > 0 && isEditable && editorLanguage == .python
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
