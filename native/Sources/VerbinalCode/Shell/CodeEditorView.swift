import SwiftUI
import AppKit
import ParserKit

/// The editable Code panel: an `NSTextView` (monospaced, non-wrapping, native undo) with a
/// line-number gutter, wired to the shared `EditorDocument`. It applies syntax highlighting +
/// error squiggles from `ParserKit` (debounced + off-main) and keeps the function-"spotlight"
/// (dim the file, light the selected function, scroll to center) layered over the colors.
struct CodeEditorView: NSViewRepresentable {
    @ObservedObject var document: EditorDocument
    var highlight: ClosedRange<Int>?     // selected-function line range to spotlight
    var language: Language

    func makeCoordinator() -> Coordinator { Coordinator(document: document) }

    /// Build the editor's scroll view + non-wrapping monospaced text view + line-number ruler with
    /// the exact configuration the panel uses. Extracted from `makeNSView` so tests can exercise the
    /// real setup (and render it offscreen).
    ///
    /// Uses an EXPLICIT TextKit 1 stack (storage → layoutManager → container → text view) rather
    /// than `NSTextView.scrollableTextView()`. On modern macOS the factory vends a TextKit 2 view,
    /// and mutating its bridged `textStorage` to apply syntax foreground colors does NOT reliably
    /// repaint the glyphs in a live window — the "blank Code panel" bug (runtime diagnostic showed
    /// white text, correct frame, in-window, yet nothing painted; the gutter, which forces a TK1
    /// downgrade, drew fine). A hand-built TK1 stack paints reliably.
    static func makeEditorScrollView() -> (scroll: NSScrollView, textView: NSTextView, ruler: LineNumberRulerView)? {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false       // non-wrapping → horizontal scroll
        layoutManager.addTextContainer(container)

        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 200), textContainer: container)
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = true
        tv.autoresizingMask = []                    // size to content (non-wrapping), scroll view scrolls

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
        tv.textContainerInset = NSSize(width: 8, height: 8)
        // Hosted in a SwiftUI TabView/NSHostingView, the whole tree is layer-backed. Give the text
        // view its OWN layer with a redraw-on-invalidation policy so its glyph drawing actually
        // composites to screen (without this it draws into drawRect but the screen layer stays empty
        // — the "blank Code panel" the runtime diagnostic captured: glyphs present, screen blank).
        tv.wantsLayer = true
        tv.layerContentsRedrawPolicy = .onSetNeedsDisplay

        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = false
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        // The text view's own layer ends up holding the glyphs but they don't composite to screen
        // in the SwiftUI/NSHostingView tree. Make the ENTIRE scroll subtree explicitly layer-backed
        // with a redraw-on-invalidation policy so the clip view actually composites the document
        // layer up to the window (ancestry layer-backing alone left the clip not compositing it).
        scroll.wantsLayer = true
        scroll.layerContentsRedrawPolicy = .onSetNeedsDisplay
        scroll.contentView.wantsLayer = true
        scroll.contentView.layerContentsRedrawPolicy = .onSetNeedsDisplay
        scroll.contentView.copiesOnScroll = false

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

        let coord = context.coordinator
        coord.textView = tv
        coord.scrollView = scroll
        coord.ruler = ruler
        coord.spotlight = highlight
        coord.language = language
        coord.appliedBufferVersion = document.bufferVersion
        coord.onBufferReplaced()
        coord.pinViewport(hasSpotlight: highlight != nil)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coord = context.coordinator
        guard let tv = coord.textView else { return }
        coord.spotlight = highlight
        coord.language = language
        // Replace the buffer ONLY on a wholesale change (file switch / reload / save-reformat),
        // never on per-keystroke @Published churn — otherwise SwiftUI fights the typist.
        if coord.appliedBufferVersion != document.bufferVersion {
            coord.appliedBufferVersion = document.bufferVersion
            let caret = min(tv.selectedRange().location, (document.text as NSString).length)
            tv.string = document.text
            tv.setSelectedRange(NSRange(location: caret, length: 0))
            coord.onBufferReplaced()
            // Pin to the top on a file switch too (not just first mount), so a previously-scrolled
            // file doesn't open mid-document. A spotlight, if set, is centered by applyForeground.
            coord.pinViewport(hasSpotlight: highlight != nil)
        } else {
            coord.refreshSpotlight()
        }
        if coord.appliedRevealRequest != document.revealRequest {
            coord.appliedRevealRequest = document.revealRequest
            coord.revealFirstDiagnostic()
        }
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, NSTextViewDelegate {
        let document: EditorDocument
        weak var textView: NSTextView?
        weak var scrollView: NSScrollView?
        var ruler: LineNumberRulerView?
        var spotlight: ClosedRange<Int>?
        var language: Language = .plain
        var appliedBufferVersion = -1
        var appliedRevealRequest = 0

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
            highlightGen += 1               // invalidate any in-flight highlight
            scheduleHighlight()
            ruler?.needsDisplay = true
        }

        func textViewDidChangeSelection(_ notification: Notification) { updateCurrentLine() }

        /// Faint background behind the caret's line (only with a zero-length selection). Uses a
        /// display-only temporary attribute, independent of the syntax/spotlight/squiggle layers.
        private func updateCurrentLine() {
            guard let tv = textView, let lm = tv.layoutManager else { return }
            let ns = tv.string as NSString
            lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: ns.length))
            let sel = tv.selectedRange()
            guard sel.length == 0 else { return }
            let line = ns.lineRange(for: NSRange(location: min(sel.location, ns.length), length: 0))
            lm.addTemporaryAttribute(.backgroundColor, value: NSColor.textColor.withAlphaComponent(0.06),
                                     forCharacterRange: line)
        }

        // MARK: highlight pipeline

        /// Buffer was replaced wholesale (file load / reload / save-reformat): drop stale tokens,
        /// paint plain + spotlight immediately, then re-highlight without waiting for the debounce.
        func onBufferReplaced() {
            tokens = []
            diagnostics = []
            ruler?.diagnostics = []
            lastCenteredRange = nil
            applyAll()
            updateCurrentLine()
            runHighlight()
            logEditorDiagnostics()
        }

        /// One-shot runtime diagnostic for the "blank Code panel" report: prints the live appearance,
        /// the resolved foreground/background RGB, and the text-view geometry to stderr. The headless
        /// render tests prove the color path works, so if the panel is still blank this reveals the
        /// environmental cause (e.g. a light/dark appearance mismatch or a zero frame). Logs up to 4×.
        private static var diagCount = 0
        private func logEditorDiagnostics() {
            guard Coordinator.diagCount < 3, let tv = textView else { return }
            Coordinator.diagCount += 1
            // Defer one tick so the view is in the window hierarchy with a real frame.
            DispatchQueue.main.async { [weak tv] in
                guard let tv else { return }
                func rgb(_ c: NSColor) -> String {
                    guard let d = c.usingColorSpace(.deviceRGB) else { return "n/a" }
                    return String(format: "%.2f/%.2f/%.2f/a%.2f", d.redComponent, d.greenComponent, d.blueComponent, d.alphaComponent)
                }
                var fg = "?", bg = "?", attrFg = "none"
                tv.effectiveAppearance.performAsCurrentDrawingAppearance {
                    fg = rgb(SyntaxTheme.plain)
                    bg = rgb(NSColor.textBackgroundColor)
                    if let ts = tv.textStorage, ts.length > 0,
                       let c = ts.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor {
                        attrFg = rgb(c)
                    }
                }
                let glyphs = tv.layoutManager?.numberOfGlyphs ?? -1
                // DECISIVE probe: render the text view live and count light (glyph) pixels. >0 means
                // glyphs DO paint into a bitmap here → the blankness is a screen-compositing issue;
                // 0 means drawing itself fails in this live context.
                var liveLightPx = -1
                let rr = tv.visibleRect.isEmpty ? tv.bounds : tv.visibleRect
                let renderRect = NSRect(x: max(0, rr.minX), y: max(0, rr.minY),
                                        width: min(max(rr.width, 1), 320), height: min(max(rr.height, 1), 320))
                if renderRect.width > 1, renderRect.height > 1,
                   let rep = tv.bitmapImageRepForCachingDisplay(in: renderRect) {
                    tv.cacheDisplay(in: renderRect, to: rep)
                    var light = 0
                    for x in stride(from: 0, to: rep.pixelsWide, by: 3) {
                        for y in stride(from: 0, to: rep.pixelsHigh, by: 3) {
                            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                            if 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.5 { light += 1 }
                        }
                    }
                    liveLightPx = light
                }
                // COMPOSITING probe: render the text view's LAYER (the path the screen composites),
                // not drawRect. If layerLightPx==0 while liveLightPx>0, the glyphs draw but never
                // reach the screen layer → a layer-backing compositing bug (the wantsLayer fix target).
                // Render a CALayer in isolation and count light (glyph) pixels. By probing each level
                // — text view, clip view, scroll view — we find WHERE in the layer tree the glyphs
                // disappear: if tv>0 but clip==0, the clip view isn't compositing the document layer.
                func layerLight(_ layer: CALayer?, _ w: Int, _ h: Int) -> Int {
                    guard let layer, w > 1, h > 1,
                          let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                     isPlanar: false, colorSpaceName: .deviceRGB,
                                                     bytesPerRow: 0, bitsPerPixel: 0),
                          let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return -1 }
                    layer.render(in: ctx.cgContext)
                    var light = 0
                    for x in stride(from: 0, to: w, by: 3) {
                        for y in stride(from: 0, to: h, by: 3) {
                            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                            if 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.5 { light += 1 }
                        }
                    }
                    return light
                }
                let lw = min(Int(tv.bounds.width), 400), lh = min(Int(tv.bounds.height), 320)
                let layerLightPx = layerLight(tv.layer, lw, lh)
                let clip = tv.enclosingScrollView?.contentView
                let clipLightPx = layerLight(clip?.layer, min(Int(clip?.bounds.width ?? 0), 400), min(Int(clip?.bounds.height ?? 0), 320))
                let scrollV = tv.enclosingScrollView
                let scrollLightPx = layerLight(scrollV?.layer, min(Int(scrollV?.bounds.width ?? 0), 400), min(Int(scrollV?.bounds.height ?? 0), 320))
                let tvLayerInfo = tv.layer.map { "f\(NSStringFromRect($0.frame))mask\($0.masksToBounds ? 1 : 0)op\(String(format: "%.1f", $0.opacity))sub\($0.sublayers?.count ?? 0)cont\($0.contents != nil ? 1 : 0)" } ?? "nil"
                // Superview visibility/alpha chain — catches a hidden or transparent ancestor.
                var chain = ""
                var v: NSView? = tv, depth = 0
                while let cur = v, depth < 8 {
                    chain += "\(type(of: cur))(h\(cur.isHidden ? 1 : 0),a\(String(format: "%.1f", cur.alphaValue))) "
                    v = cur.superview; depth += 1
                }
                let msg = "[verbinal-editor] stack=TK1 app=\(tv.effectiveAppearance.name.rawValue) " +
                          "fg=\(fg) attrFg=\(attrFg) bg=\(bg) draws=\(tv.drawsBackground) " +
                          "hidden=\(tv.isHidden) alpha=\(tv.alphaValue) wantsLayer=\(tv.wantsLayer) layer=\(tv.layer != nil) " +
                          "glyphs=\(glyphs) liveLightPx=\(liveLightPx) tvLayerPx=\(layerLightPx) clipLayerPx=\(clipLightPx) scrollLayerPx=\(scrollLightPx) " +
                          "tsLen=\(tv.textStorage?.length ?? -1) frame=\(NSStringFromRect(tv.frame)) " +
                          "tvLayer=[\(tvLayerInfo)] vis=\(NSStringFromRect(tv.visibleRect))\n          chain=\(chain)\n"
                FileHandle.standardError.write(Data(msg.utf8))
                // Also append to a fixed file so the diagnostic can be read back without scraping stderr.
                let logURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("verbinal-editor-diag.log")
                if let h = try? FileHandle(forWritingTo: logURL) {
                    h.seekToEndOfFile(); h.write(Data(msg.utf8)); try? h.close()
                } else {
                    try? Data(msg.utf8).write(to: logURL)
                }
            }
        }

        /// Spotlight (or dirty/UI) changed but the buffer didn't: re-compose with cached tokens.
        func refreshSpotlight() { applyAll() }

        /// Scroll to + select the earliest diagnostic (badge "click to jump").
        func revealFirstDiagnostic() {
            guard let tv = textView, let scroll = scrollView,
                  let d = diagnostics.min(by: { $0.range.location < $1.range.location }),
                  let r = clamp(d.range, (tv.string as NSString).length) else { return }
            tv.setSelectedRange(NSRange(location: r.location, length: 0))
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
            let spot = spotlight.flatMap { charRange(forLines: $0, in: tv.string) }.flatMap { clamp($0, len) }

            ts.beginEditing()
            ts.addAttribute(.foregroundColor, value: SyntaxTheme.plain, range: full)
            for token in tokens {
                guard let r = clamp(token.range, len), r.length > 0 else { continue }
                ts.addAttribute(.foregroundColor, value: SyntaxTheme.color(token.kind), range: r)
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
                guard let r = clamp(d.range, len), r.length > 0 else { continue }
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

        private func clamp(_ r: NSRange, _ len: Int) -> NSRange? {
            let lo = max(0, min(r.location, len))
            let hi = max(lo, min(NSMaxRange(r), len))
            return NSRange(location: lo, length: hi - lo)
        }

        private func charRange(forLines lines: ClosedRange<Int>, in s: String) -> NSRange? {
            let ns = s as NSString
            var ranges: [NSRange] = []
            ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length),
                                   options: [.byLines, .substringNotRequired]) { _, _, enclosing, _ in
                ranges.append(enclosing)
            }
            guard !ranges.isEmpty else { return nil }
            let lo = min(max(1, lines.lowerBound), ranges.count)
            let hi = min(max(lo, lines.upperBound), ranges.count)
            let start = ranges[lo - 1].location
            let end = ranges[hi - 1].location + ranges[hi - 1].length
            return NSRange(location: start, length: max(0, end - start))
        }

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
            // If it never sizes, fail SAFE to the top — never park. x stays 0 so the ruler strip
            // never overlaps line starts.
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
            let targetY = max(0, rect.midY - clip.bounds.height / 2)
            clip.scroll(to: NSPoint(x: 0, y: targetY))
            scroll.reflectScrolledClipView(clip)
        }
    }
}
