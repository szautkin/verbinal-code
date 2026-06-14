import AppKit
import ParserKit

/// Vertical gutter for the code editor: 1-based line numbers, and a severity-colored dot beside any
/// line carrying a diagnostic (red for errors, amber for warnings). Redraws on edit, scroll, resize.
final class LineNumberRulerView: NSRulerView {
    weak var codeView: NSTextView?
    var diagnostics: [Diagnostic] = [] { didSet { needsDisplay = true } }

    init(scrollView: NSScrollView, textView: NSTextView) {
        codeView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 46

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

        NSColor.textBackgroundColor.setFill()
        rect.fill()

        let ns = tv.string as NSString
        let inset = tv.textContainerInset.height
        let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        let numberAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]

        // Glyphs currently visible (the ruler's visibleRect is synced to the scroll position).
        let visible = visibleRect
        let glyphRange = lm.glyphRange(forBoundingRect: NSRect(x: 0, y: visible.minY, width: tv.bounds.width,
                                                               height: visible.height), in: tc)

        // 1-based line number of the first visible character (count newlines before it).
        let firstChar = lm.characterIndexForGlyph(at: glyphRange.location)
        var lineNo = 1
        var i = 0
        while i < firstChar { if ns.character(at: i) == 10 { lineNo += 1 }; i += 1 }

        // Non-wrapping editor ⇒ one fragment per logical line; draw the number at each fragment top.
        lm.enumerateLineFragments(forGlyphRange: glyphRange) { fragRect, _, _, _, _ in
            let yInRuler = self.convert(NSPoint(x: 0, y: fragRect.minY + inset), from: tv).y
            let label = "\(lineNo)" as NSString
            let size = label.size(withAttributes: numberAttrs)
            label.draw(at: NSPoint(x: self.ruleThickness - size.width - 8,
                                   y: yInRuler + (fragRect.height - size.height) / 2),
                       withAttributes: numberAttrs)
            let onLine = self.diagnostics.filter { $0.line == lineNo }
            if !onLine.isEmpty {
                let hasError = onLine.contains { $0.severity == .error }
                (hasError ? NSColor.systemRed : NSColor.systemOrange).setFill()
                NSBezierPath(ovalIn: NSRect(x: 5, y: yInRuler + fragRect.height / 2 - 2.5,
                                            width: 5, height: 5)).fill()
            }
            lineNo += 1
        }
    }
}
