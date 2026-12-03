import SwiftUI
import AppKit
import ParserKit

/// The editable Code panel: an `NSTextView` (monospaced, non-wrapping, native undo) with a
/// line-number gutter, wired to the shared `EditorDocument`. It applies syntax highlighting +
/// error squiggles from `ParserKit` (debounced + off-main) and marks the selected function with a
/// gentle background tint + scroll-to-center (full syntax colors everywhere — the editor is for
/// reading, nothing is dimmed away).
struct CodeEditorView: NSViewRepresentable {
    @ObservedObject var document: EditorDocument
    var highlight: ClosedRange<Int>?     // selected-function line range to spotlight
    var language: Language

    func makeCoordinator() -> Coordinator { Coordinator(document: document) }

    /// Build the editor's scroll view + non-wrapping monospaced text view + line-number ruler with
    /// the exact configuration the panel uses. Extracted from `makeNSView` so tests can exercise the
    /// real setup (and render it offscreen).
    ///
    /// Builds the classic TextKit-1 stack by hand around our `EditorTextView` subclass (the typing
    /// features — auto-indent, ⌘/, line ops — live on it). Configuration matches what
    /// `NSTextView.scrollableTextView()` produced before. (The earlier "blank Code panel" was NOT a
    /// scroll-view or layer-backing fault, despite a long hunt in that direction; it was the
    /// line-number gutter filling an oversized rect — see `LineNumberRulerView`. The offscreen
    /// editor render tests guard this construction.)
    static func makeEditorScrollView() -> (scroll: NSScrollView, textView: NSTextView, ruler: LineNumberRulerView)? {
        let storage = NSTextStorage()
        let lm = NSLayoutManager()
        storage.addLayoutManager(lm)
        let tc = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude,
                                              height: CGFloat.greatestFiniteMagnitude))
        lm.addTextContainer(tc)
        let tv = EditorTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 100), textContainer: tc)
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = false
        scroll.borderType = .noBorder

        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = true
        tv.textContainer?.widthTracksTextView = false        // non-wrapping → horizontal scroll
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                 height: CGFloat.greatestFiniteMagnitude)

        tv.isEditable = true
        tv.isSelectable = true
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.usesFindBar = true                       // ⌘F find bar (NSTextFinder)
        tv.isIncrementalSearchingEnabled = true
        tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.textColor = SyntaxTheme.plain
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.insertionPointColor = .textColor
        // Inset the text past the line-number gutter: the ruler is drawn OVER the document's left
        // edge (NSScrollView doesn't reserve space for it), so without this the gutter hides the
        // start of every line. +6 leaves a small breathing gap after the gutter.
        tv.textContainerInset = NSSize(width: LineNumberRulerView.gutterWidth + 6, height: 8)

        let ruler = LineNumberRulerView(scrollView: scroll, textView: tv)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        return (scroll, tv, ruler)
    }

    func makeNSView(context: Context) -> NSScrollView {
        guard let (scroll, tv, ruler) = CodeEditorView.makeEditorScrollView() else {
            return NSTextView.scrollableTextView()
        }
        tv.delegate = context.coordinator
        tv.string = document.text
        tv.setSelectedRange(NSRange(location: 0, length: 0))   // fresh mount: caret at the top, where the
                                                               // viewport pins — NSTextView's default after
                                                               // `string =` parks it at EOF, so the first
                                                               // keystroke would teleport to the file's end

        let coord = context.coordinator
        coord.textView = tv
        coord.scrollView = scroll
        coord.ruler = ruler
        coord.spotlight = highlight
        coord.language = language
        (tv as? EditorTextView)?.editorLanguage = language
        coord.appliedBufferVersion = document.bufferVersion
        coord.appliedPath = document.path
        (tv as? EditorTextView)?.excludedSpans = { [weak coord] in coord?.stringCommentSpans ?? [] }
        coord.onBufferReplaced()
        coord.pinViewport(hasSpotlight: highlight != nil)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coord = context.coordinator
        guard let tv = coord.textView else { return }
        let revealPending = coord.appliedRevealRequest != document.revealRequest
        coord.spotlight = highlight
        coord.language = language
        (tv as? EditorTextView)?.editorLanguage = language
        // Replace the buffer ONLY on a wholesale change (file switch / reload / save-reformat),
        // never on per-keystroke @Published churn — otherwise SwiftUI fights the typist.
        if coord.appliedBufferVersion != document.bufferVersion {
            coord.appliedBufferVersion = document.bufferVersion
            // SAME file replaced (save-reformat / reload) → keep the caret's place (clamped). A file
            // SWITCH → caret to the top: the old file's offset is meaningless here, and typing from a
            // random mid-file caret while the viewport shows the top teleports the user.
            let sameFile = coord.appliedPath == document.path
            coord.appliedPath = document.path
            let caret = sameFile ? min(tv.selectedRange().location, (document.text as NSString).length) : 0
            if sameFile, let ts = tv.textStorage {
                // Apply as ONE undoable edit (save-reformat / refactor) so the earlier undo history
                // isn't wiped — `tv.string = …` resets the undo manager wholesale. The delegate is
                // detached across the edit: didChangeText() would otherwise fire textDidChange →
                // markEdited, a re-entrant @Published write DURING this SwiftUI update pass (the
                // "Publishing from within view updates" hazard). The document already holds this text
                // (it initiated the change); onBufferReplaced re-establishes highlight/state below.
                let full = NSRange(location: 0, length: ts.length)
                if tv.string != document.text, tv.shouldChangeText(in: full, replacementString: document.text) {
                    let savedDelegate = tv.delegate
                    tv.delegate = nil
                    ts.replaceCharacters(in: full, with: document.text)
                    tv.didChangeText()
                    tv.delegate = savedDelegate
                }
            } else {
                tv.string = document.text
            }
            tv.setSelectedRange(NSRange(location: caret, length: 0))
            coord.onBufferReplaced(sameFileReplace: sameFile)
            // Pin to the top on a file switch too (not just first mount), so a previously-scrolled
            // file doesn't open mid-document. A spotlight, if set, is centered by applyForeground.
            // A reveal waiting for this very file scrolls instead — the pin to the top must not undo it (it runs later).
            coord.pinViewport(hasSpotlight: highlight != nil || (revealPending && coord.revealIsReady(for: document)))
        } else {
            coord.refreshSpotlight()
        }
        if revealPending, coord.revealIsReady(for: document) {
            coord.appliedRevealRequest = document.revealRequest
            coord.revealRequested()
        }
    }

    // MARK: - Coordinator

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        let document: EditorDocument
        weak var textView: NSTextView?
        weak var scrollView: NSScrollView?
        var ruler: LineNumberRulerView?
        var spotlight: ClosedRange<Int>?
        var language: Language = .plain
        var appliedBufferVersion = -1
        var appliedRevealRequest = 0
        var appliedPath: String?          // which file the buffer belongs to (same-file replace keeps the caret)

        private var tokens: [TokenSpan] = []
        private var diagnostics: [Diagnostic] = []
        private var highlightGen = 0
        private var debounce: DispatchWorkItem?
        private var lastCenteredRange: NSRange?

        init(document: EditorDocument) { self.document = document }

        // MARK: editing

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            document.markEdited(tv.string)
            (tv as? EditorTextView)?.clearShrinkStack()   // an edit invalidates the ⌥↑ ladder's ranges
            highlightGen += 1               // invalidate any in-flight highlight
            scheduleHighlight()
            ruler?.needsDisplay = true
        }

        /// ⌃Space / F5 completions, best knowledge first: after a `.`, TYPED methods when the
        /// receiver's class is inferable (bindings slice #3 — `self.` inside a class, or a variable
        /// whose last binding is `x = ClassName(...)` / `x: ClassName`), then the observed member
        /// vocabulary, then everything; otherwise buffer identifiers by frequency. The analyzer's
        /// repo-wide FUNCTION names follow either way.
        func textView(_ textView: NSTextView, completions words: [String],
                      forPartialWordRange charRange: NSRange,
                      indexOfSelectedItem index: UnsafeMutablePointer<Int>?) -> [String] {
            let ns = textView.string as NSString
            let r = IndentEngine.clamp(charRange, ns.length)
            guard r.length > 0 else { return [] }
            let prefix = ns.substring(with: r)
            let memberContext = r.location > 0 && ns.character(at: r.location - 1) == 0x2E   // '.'
            var out: [String] = []
            if memberContext {
                out = typedMethodCandidates(in: textView.string, dotAt: r.location - 1, prefix: prefix)
                let observed = IndentEngine.memberCandidates(in: textView.string, prefix: prefix, excluding: r)
                var seen = Set(out)
                for w in observed where !seen.contains(w) { seen.insert(w); out.append(w) }
                if out.isEmpty {   // nothing typed OR observed after a dot yet → everything
                    out = IndentEngine.completionCandidates(in: textView.string, prefix: prefix, excluding: r)
                }
            } else {
                out = IndentEngine.completionCandidates(in: textView.string, prefix: prefix, excluding: r)
            }
            var seen = Set(out)
            let repoFns = AppModel.shared.functionsByFile.values.flatMap { $0 }.map(\.name)
                .filter { $0.hasPrefix(prefix) && $0 != prefix }
            for name in Set(repoFns).sorted() where !seen.contains(name) {
                seen.insert(name); out.append(name)
            }
            return Array(out.prefix(50))
        }

        /// The typed half: methods of the receiver's class, when the receiver left of `dotAt`
        /// resolves — `self.` to the enclosing class, a variable to its constructor/annotation type.
        /// Python-only (the class table is a PyBindings scan); [] means "no type knowledge".
        private func typedMethodCandidates(in text: String, dotAt: Int, prefix: String) -> [String] {
            guard language == .python,
                  let (recv, _) = IndentEngine.identifierAt(text: text, caret: dotAt) else { return [] }
            let classes = PyBindings.classes(in: text)
            guard !classes.isEmpty else { return [] }
            let caretLine = IndentEngine.lineCol(text: text, caret: dotAt).line
            var methods: [String] = []
            if recv == "self" {
                methods = classes.first(where: { $0.lines.contains(caretLine) })?.methods ?? []
            } else if let path = document.path,
                      let fn = AppModel.shared.functionsByFile[path]?
                          .first(where: { $0.startLine <= caretLine && caretLine <= $0.endLine }),
                      let bodyRange = IndentEngine.rangeOfLines(fn.startLine...max(fn.startLine, fn.endLine), in: text) {
                let body = (text as NSString).substring(with: bodyRange)
                if let ty = PyBindings.inferredType(of: recv, inFunction: body,
                                                    knownClasses: Set(classes.map(\.name))) {
                    methods = classes.first(where: { $0.name == ty })?.methods ?? []
                }
            }
            return methods.filter { $0.hasPrefix(prefix) && $0 != prefix }
        }

        /// String/comment token spans (sorted by the caller when needed) — shared with the view's
        /// structural commands so brackets inside literals never fool a scan.
        var stringCommentSpans: [NSRange] {
            tokens.compactMap { ($0.kind == .string || $0.kind == .comment) ? $0.range : nil }
        }

        func textViewDidChangeSelection(_ notification: Notification) { updateSelectionDecorations() }

        /// Selection-follows decorations, all display-only temporary attributes (no text-storage /
        /// undo impact): the faint current-line band, the BRACKET-PAIR highlight (the bracket at the
        /// caret + its same-family mate, string/comment spans excluded via the cached tokens), and
        /// the header's Ln/Col readout.
        private func updateSelectionDecorations() {
            guard let tv = textView, let lm = tv.layoutManager else { return }
            let ns = tv.string as NSString
            lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: ns.length))
            let sel = tv.selectedRange()
            let pos = IndentEngine.lineCol(text: tv.string, caret: sel.location)
            // Defer the @Published caret publish out of the synchronous delegate callback — when that
            // callback fires from updateNSView's setSelectedRange, publishing mid-update warns ("Publishing
            // changes from within view updates"). A tick later is visually identical.
            let d = document, l = pos.line, c = pos.col
            DispatchQueue.main.async { d.setCaret(line: l, col: c) }
            guard sel.length == 0 else { return }
            let line = ns.lineRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
            lm.addTemporaryAttribute(.backgroundColor, value: SyntaxTheme.currentLineBand, forCharacterRange: line)
            let excluded = stringCommentSpans
            // Usage highlight: every whole-word occurrence of the identifier at the caret (IntelliJ's
            // under-caret usages) — only when it actually recurs, so a one-off doesn't glow.
            if let (name, _) = IndentEngine.identifierAt(text: tv.string, caret: sel.location),
               name.utf16.count >= 2 {
                let occ = IndentEngine.occurrences(of: name, in: tv.string, excluded: excluded)
                if occ.count > 1 {
                    for r in occ {
                        lm.addTemporaryAttribute(.backgroundColor, value: SyntaxTheme.occurrenceBand,
                                                 forCharacterRange: r)
                    }
                }
            }
            if let (a, b) = IndentEngine.matchBracket(text: tv.string, caret: sel.location, excluded: excluded) {
                for r in [a, b] {
                    lm.addTemporaryAttribute(.backgroundColor, value: SyntaxTheme.bracketMatch, forCharacterRange: r)
                }
            }
        }

        // MARK: highlight pipeline

        /// Buffer was replaced wholesale (file load / reload / save-reformat): drop stale tokens,
        /// paint plain + spotlight immediately, then re-highlight without waiting for the debounce.
        func onBufferReplaced(sameFileReplace: Bool = false) {
            tokens = []
            diagnostics = []
            ruler?.diagnostics = []
            lastCenteredRange = nil
            highlightGen += 1                          // invalidate any in-flight highlight from the PRIOR buffer
            if !sameFileReplace {
                textView?.undoManager?.removeAllActions()  // undo must NOT span DIFFERENT files (replaying file A's
            }                                              // ranges against file B is an NSRangeException)
            lastAppliedSpotlight = .some(spotlight)
            applyAll()
            updateSelectionDecorations()
            runHighlight()
        }

        var lastAppliedSpotlight: ClosedRange<Int>??   // double-optional: distinguishes "never applied" from "applied nil"
        /// Spotlight (or dirty/UI) changed but the buffer didn't: re-compose with cached tokens. A
        /// no-op when the spotlight is unchanged — it used to re-color the WHOLE file O(tokens) on
        /// every SwiftUI update (per keystroke / per caret move).
        func refreshSpotlight() {
            if lastAppliedSpotlight == .some(spotlight) { return }
            lastAppliedSpotlight = .some(spotlight)
            applyAll()
        }

        /// Consume a bumped revealRequest: scroll to + select the document's reveal target — a line
        /// (with an optional in-line match to select: a search hit / a definition's name), or, with
        /// no target, the earliest diagnostic (the badge's "click to jump").
        /// A reveal names its file; it waits until that file's text is the one in the view (QA2-05b).
        func revealIsReady(for document: EditorDocument) -> Bool {
            guard let p = document.revealTarget?.path else { return true }
            return p == document.path && appliedPath == document.path && appliedBufferVersion == document.bufferVersion
        }

        func revealRequested() {
            guard let tv = textView, let scroll = scrollView else { return }
            let ns = tv.string as NSString
            let r: NSRange
            if let t = document.revealTarget {
                guard let lineRange = IndentEngine.rangeOfLines(t.line...t.line, in: tv.string) else { return }
                if let m = t.match,
                   case let found = ns.range(of: m, options: [.caseInsensitive], range: lineRange),
                   found.location != NSNotFound {
                    r = found
                } else {
                    r = NSRange(location: lineRange.location, length: 0)
                }
            } else if let d = diagnostics.min(by: { $0.range.location < $1.range.location }) {
                r = NSRange(location: IndentEngine.clamp(d.range, ns.length).location, length: 0)
            } else { return }
            tv.setSelectedRange(r)
            Coordinator.center(range: r, tv: tv, scroll: scroll)
            tv.window?.makeFirstResponder(tv)
        }

        private func scheduleHighlight() {
            debounce?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.runHighlight() }
            debounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }

        private func runHighlight() {
            guard let tv = textView else { return }
            let snapshot = tv.string
            let lang = language
            let gen = highlightGen                  // captured AFTER the edit that triggered us
            Task.detached(priority: .userInitiated) {
                let result = ParserKit.highlight(text: snapshot, language: lang)
                await MainActor.run { [weak self] in
                    guard let self, gen == self.highlightGen else { return }   // superseded by a newer edit
                    self.tokens = result.tokens
                    self.diagnostics = result.diagnostics
                    self.document.setDiagnostics(result.diagnostics)
                    self.applyAll()
                }
            }
        }

        // MARK: attribute application

        private func applyAll() {
            applyForeground()
            applySquiggles()
        }

        /// Full syntax colors across the WHOLE file — the editor is for reading, so nothing is
        /// dimmed away. When a function is selected, its lines get a gentle background tint and are
        /// scrolled into view: focus without hiding the surrounding code.
        private func applyForeground() {
            guard let tv = textView, let ts = tv.textStorage else { return }
            let len = ts.length
            let full = NSRange(location: 0, length: len)
            let spot = spotlight.flatMap { IndentEngine.rangeOfLines($0, in: tv.string) }
                                .map { IndentEngine.clamp($0, len) }

            ts.beginEditing()
            ts.addAttribute(.foregroundColor, value: SyntaxTheme.plain, range: full)
            // Degrade before we stall: a near-cap minified/generated file can carry hundreds of
            // thousands of tokens, and one addAttribute per token on the MAIN thread is a
            // multi-second freeze while typing. Past the cap the file reads in plain text.
            if tokens.count <= 60_000 {
                for token in tokens {
                    let r = IndentEngine.clamp(token.range, len)
                    guard r.length > 0 else { continue }
                    ts.addAttribute(.foregroundColor, value: SyntaxTheme.color(token.kind), range: r)
                }
            }
            ts.removeAttribute(.backgroundColor, range: full)
            if let spot {
                ts.addAttribute(.backgroundColor, value: SyntaxTheme.spotlightScrim, range: spot)
            }
            ts.endEditing()
            tv.needsDisplay = true   // force a repaint after re-coloring (insurance against a missed invalidation)

            if let spot, spot != lastCenteredRange {
                lastCenteredRange = spot
                if let scroll = scrollView {
                    DispatchQueue.main.async { [weak tv, weak scroll] in
                        guard let tv, let scroll else { return }
                        Coordinator.center(range: spot, tv: tv, scroll: scroll)
                    }
                }
            } else if spot == nil {
                lastCenteredRange = nil
            }
        }

        /// Error squiggles via display-only temporary attributes (no text-storage / undo impact),
        /// plus gutter dots and a hover tooltip per diagnostic.
        private func applySquiggles() {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            let len = (tv.string as NSString).length
            let full = NSRange(location: 0, length: len)
            lm.removeTemporaryAttribute(.underlineStyle, forCharacterRange: full)
            lm.removeTemporaryAttribute(.underlineColor, forCharacterRange: full)
            tv.removeAllToolTips()

            for d in diagnostics {
                let r = IndentEngine.clamp(d.range, len)
                guard r.length > 0 else { continue }
                lm.addTemporaryAttribute(.underlineStyle,
                                         value: NSUnderlineStyle.thick.rawValue | NSUnderlineStyle.patternDot.rawValue,
                                         forCharacterRange: r)
                lm.addTemporaryAttribute(.underlineColor, value: SyntaxTheme.diagnosticColor(d.severity), forCharacterRange: r)
                let glyphRange = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
                var rect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
                rect.origin.x += tv.textContainerInset.width
                rect.origin.y += tv.textContainerInset.height
                tv.addToolTip(rect, owner: self, userData: nil)
            }
            ruler?.diagnostics = diagnostics
        }

        // NSView tool-tip owner: return the diagnostic message under the cursor.
        @objc func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag,
                        point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return "" }
            let p = NSPoint(x: point.x - tv.textContainerInset.width, y: point.y - tv.textContainerInset.height)
            let glyph = lm.glyphIndex(for: p, in: tc)
            let charIndex = lm.characterIndexForGlyph(at: glyph)
            guard let d = diagnostics.first(where: { NSLocationInRange(charIndex, $0.range) }) else { return "" }
            return "\(d.severity == .warning ? "Warning" : "Error"): \(d.message)"
        }

        // MARK: geometry helpers (spotlight + scroll)
        // (Range clamping + line→range mapping live in IndentEngine — the editor's one text-math home.)

        /// After the host sizes the scroll view, reconcile the ruler/clip geometry (tile) and, when
        /// no function is spotlit, pin the viewport to the top (scroll to origin). Deferred so it runs
        /// after the SwiftUI layout pass. Used on first mount AND on every file switch — the
        /// hand-built scroll view otherwise parks the clip off the text (the blank panel). A
        /// spotlight, if set, is centered by applyForeground's clip-size-guarded center() instead.
        /// (documentVisibleRect.minX reports the ruler's fixed -46 inset; that's geometry, not a
        /// scroll offset, and doesn't hide text.)
        func pinViewport(hasSpotlight: Bool) {
            DispatchQueue.main.async { [weak self] in
                guard let self, let scroll = self.scrollView, let tv = self.textView,
                      let tc = tv.textContainer else { return }
                scroll.tile()
                tv.layoutManager?.ensureLayout(for: tc)
                if !hasSpotlight {
                    scroll.contentView.scroll(to: .zero)
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
                tv.needsDisplay = true
            }
        }

        static func center(range r: NSRange, tv: NSTextView, scroll: NSScrollView, attempt: Int = 0) {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else {
                tv.scrollRangeToVisible(r); return
            }
            // On first display the hosting NSHostingView/SwiftUI may not have sized the scroll view
            // yet. Centering against a ~0-height clip computes a bogus offset that PARKS the viewport
            // far off the text — the "blank Code panel" (the diagnostic caught the clip ~70% down a
            // 34381pt-tall document while every glyph sat above it). Retry over real time (one frame
            // apart, so a layout pass can intervene) until the clip has a real height, then center.
            // If it never sizes, fail SAFE to the top — never park. (x stays 0: that's the home
            // horizontal position; the text's left inset, not the scroll offset, keeps line starts
            // clear of the gutter — see makeEditorScrollView.)
            let clip = scroll.contentView
            if clip.bounds.height <= 1 {
                guard attempt < 60 else {
                    clip.scroll(to: .zero); scroll.reflectScrolledClipView(clip); return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) {
                    center(range: r, tv: tv, scroll: scroll, attempt: attempt + 1)
                }
                return
            }
            lm.ensureLayout(for: tc)   // freshly-loaded buffer may be un-laid-out → boundingRect would be 0
            let glyphRange = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
            var rect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
            rect.origin.y += tv.textContainerInset.height
            // Center the range, but clamp to the document so a function near the END of the file isn't
            // scrolled past the last line (which would show a blank strip below it).
            let maxY = max(0, tv.frame.height - clip.bounds.height)
            let targetY = min(max(0, rect.midY - clip.bounds.height / 2), maxY)
            clip.scroll(to: NSPoint(x: 0, y: targetY))
            scroll.reflectScrolledClipView(clip)
        }
    }
}
