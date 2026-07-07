import AppKit
import ParserKit

/// Vertical gutter for the code editor: 1-based line numbers, and a severity-colored dot beside any
/// line carrying a diagnostic (red for errors, amber for warnings). Redraws on edit, scroll, resize.
final class LineNumberRulerView: NSRulerView {
    /// Gutter width. The text view must inset its left edge by at least this much, because an
    /// NSRulerView is drawn OVER the document's left edge (NSScrollView does not inset content for a
    /// ruler) — otherwise the gutter hides the start of every line. See `makeEditorScrollView`.
    static let gutterWidth: CGFloat = 46

    weak var codeView: NSTextView?
    var diagnostics: [Diagnostic] = [] { didSet { needsDisplay = true } }

    init(scrollView: NSScrollView, textView: NSTextView) {
        codeView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = LineNumberRulerView.gutterWidth

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(redraw), name: NSText.didChangeNotification, object: textView)
        nc.addObserver(self, selector: #selector(redraw), name: NSView.frameDidChangeNotification, object: textView)
        scrollView.contentView.postsBoundsChangedNotifications = true
        nc.addObserver(self, selector: #selector(redraw), name: NSView.boundsDidChangeNotification,
                       object: scrollView.contentView)
    }
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func redraw() { needsDisplay = true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = codeView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }

        // Fill the ruler's OWN bounds — never the `rect` AppKit hands us. That argument is the full
        // scroll-view width (e.g. 560pt), far wider than this 46pt gutter; filling it paints an opaque
        // rectangle across the document column, and inside the layer-backed NSScrollView/NSHostingView
        // tree that corrupts the text view's layer compositing — the document never reaches the screen
        // (the long-standing "blank Code panel"). `bounds.fill()` stays inside the gutter and composites.
        NSColor.textBackgroundColor.setFill()
        bounds.fill()

        let inset = tv.textContainerInset.height
        let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        let numberAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]

        // Glyphs currently visible. Use the TEXT VIEW's visibleRect — it tracks the scroll position; the
        // ruler's own visibleRect does NOT, so reading it kept re-drawing the first viewport and the line
        // numbers never advanced past the first screenful (~40). Convert tv → container coords (subtract
        // the inset) and pad by it so the partially-visible top/bottom lines are still numbered.
        let visible = tv.visibleRect
        let glyphRange = lm.glyphRange(forBoundingRect: NSRect(x: 0, y: visible.minY - inset, width: tv.bounds.width,
                                                               height: visible.height + inset * 2), in: tc)

        // 1-based line number of the first visible character. lineCol hops newline-to-newline with
        // library scans — the old per-character loop here cost O(scroll offset) objc calls on EVERY
        // gutter redraw, which is real jank scrolled deep into a large file.
        let firstChar = lm.characterIndexForGlyph(at: glyphRange.location)
        var lineNo = IndentEngine.lineCol(text: tv.string, caret: firstChar).line

        // Build the line→severity lookup ONCE (was an O(diagnostics) filter + a fresh Array per visible line).
        var diagLine: [Int: Bool] = [:]   // line → hasError (else warning)
        for d in diagnostics { diagLine[d.line] = (diagLine[d.line] ?? false) || (d.severity == .error) }

        // Non-wrapping editor ⇒ one fragment per logical line; draw the number at each fragment top.
        lm.enumerateLineFragments(forGlyphRange: glyphRange) { fragRect, _, _, _, _ in
            let yInRuler = self.convert(NSPoint(x: 0, y: fragRect.minY + inset), from: tv).y
            let label = "\(lineNo)" as NSString
            let size = label.size(withAttributes: numberAttrs)
            label.draw(at: NSPoint(x: self.ruleThickness - size.width - 8,
                                   y: yInRuler + (fragRect.height - size.height) / 2),
                       withAttributes: numberAttrs)
            if let hasError = diagLine[lineNo] {
                SyntaxTheme.diagnosticColor(hasError ? .error : .warning).setFill()   // one palette (SyntaxTheme), no drift
                NSBezierPath(ovalIn: NSRect(x: 5, y: yInRuler + fragRect.height / 2 - 2.5,
                                            width: 5, height: 5)).fill()
            }
            lineNo += 1
        }
    }
}
