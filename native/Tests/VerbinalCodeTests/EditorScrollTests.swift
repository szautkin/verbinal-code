import XCTest
import AppKit
@testable import VerbinalCode

/// Reproduces (and guards against) the "blank Code panel" root cause: `center()` was invoked before
/// the hosting NSHostingView sized the scroll view, so it scrolled the clip to a bogus offset and
/// parked the viewport far off the text. These tests mount a REAL clip view (sized via the scroll
/// frame) — unlike EditorRenderTests, which render `tv.bounds` directly and are blind to clip faults.
@MainActor
final class EditorScrollTests: XCTestCase {

    private func tallSwiftFile(_ lines: Int) -> String {
        (1...lines).map { "func generated_function_number_\($0)() -> Int { return \($0) }" }
            .joined(separator: "\n")
    }

    private func loadDoc(_ text: String, tag: String) throws -> EditorDocument {
        let tmp = NSTemporaryDirectory() + "verbinal-scroll-\(getpid())-\(tag).swift"
        try text.write(toFile: tmp, atomically: true, encoding: .utf8)
        let doc = EditorDocument()
        doc.load(path: (tmp as NSString).lastPathComponent, root: (tmp as NSString).deletingLastPathComponent)
        return doc
    }

    private func spin(_ seconds: TimeInterval = 0.03, times: Int = 20) {
        for _ in 0..<times { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }
    }

    /// 1-based line → its character NSRange (mirrors the editor's charRange(forLines:)).
    private func charRange(line: Int, in s: String) -> NSRange {
        let ns = s as NSString
        var ranges: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length),
                               options: [.byLines, .substringNotRequired]) { _, _, enc, _ in ranges.append(enc) }
        let i = min(max(1, line), ranges.count) - 1
        return ranges[i]
    }

    private func lineRect(_ line: Int, _ tv: NSTextView, _ doc: EditorDocument) -> NSRect {
        let r = charRange(line: line, in: doc.text)
        let gr = tv.layoutManager!.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
        var rect = tv.layoutManager!.boundingRect(forGlyphRange: gr, in: tv.textContainer!)
        rect.origin.y += tv.textContainerInset.height
        return rect
    }

    private func makeEditor(_ doc: EditorDocument, spotlight: ClosedRange<Int>?)
        -> (NSScrollView, NSTextView, CodeEditorView.Coordinator) {
        let (scroll, tv, ruler) = CodeEditorView.makeEditorScrollView()!
        tv.appearance = NSAppearance(named: .darkAqua)
        let coord = CodeEditorView.Coordinator(document: doc)
        coord.textView = tv; coord.scrollView = scroll; coord.ruler = ruler
        coord.language = .swift
        coord.spotlight = spotlight
        tv.delegate = coord
        tv.string = doc.text
        return (scroll, tv, coord)
    }

    /// The regression: center() called while the clip is UNSIZED must NOT park the viewport off the
    /// text. With the bug it scrolled to ~midY of the spotlight line (tens of thousands of points);
    /// the fix defers until the clip has a real height.
    func testCenterDoesNotParkWhileClipUnsized() throws {
        let doc = try loadDoc(tallSwiftFile(2000), tag: "race")
        let (scroll, tv, coord) = makeEditor(doc, spotlight: 1999...1999)

        scroll.frame = NSRect(x: 0, y: 0, width: 560, height: 1)   // unsized clip (height ~0)
        coord.onBufferReplaced()
        spin(times: 4)   // the deferred center() fires but the clip is still ~0 → it must keep deferring

        XCTAssertLessThan(scroll.documentVisibleRect.minY, 50,
                          "viewport parked at \(scroll.documentVisibleRect) while clip unsized — the blank-panel bug")

        // Now the host sizes the view: center() should land the spotlight line in the viewport.
        scroll.frame = NSRect(x: 0, y: 0, width: 560, height: 640)
        scroll.tile()
        spin()
        tv.layoutManager!.ensureLayout(for: tv.textContainer!)
        let visible = scroll.documentVisibleRect
        XCTAssertTrue(visible.intersects(lineRect(1999, tv, doc)),
                      "spotlight line 1999 not visible after sizing — visible=\(visible)")
    }

    /// When the clip is sized up front, the spotlight line ends up roughly CENTERED (not just barely
    /// on screen) — confirms the centering math.
    func testSpotlightLineIsCenteredWhenSized() throws {
        let doc = try loadDoc(tallSwiftFile(2000), tag: "centered")
        let (scroll, tv, coord) = makeEditor(doc, spotlight: 1200...1200)
        scroll.frame = NSRect(x: 0, y: 0, width: 560, height: 640)
        scroll.tile()
        coord.onBufferReplaced()
        spin()
        tv.layoutManager!.ensureLayout(for: tv.textContainer!)
        let visible = scroll.documentVisibleRect
        let target = lineRect(1200, tv, doc)
        XCTAssertTrue(visible.intersects(target), "line not visible: \(visible) vs \(target)")
        XCTAssertLessThan(abs(visible.midY - target.midY), visible.height,
                          "line not near-centered: visible.midY=\(visible.midY) target.midY=\(target.midY)")
    }

    /// The gutter line numbers must ADVANCE when the document is scrolled (they used to cap at the first
    /// viewport, ~40, because `LineNumberRulerView` read the ruler's `visibleRect` instead of the text
    /// view's). Replicates the ruler's fixed visible-range computation and asserts the first numbered line
    /// jumps past 40 after scrolling deep.
    func testGutterLineNumbersAdvanceWhenScrolled() throws {
        let doc = try loadDoc(tallSwiftFile(200), tag: "gutter-scroll")
        let (scroll, tv, coord) = makeEditor(doc, spotlight: nil)
        scroll.frame = NSRect(x: 0, y: 0, width: 560, height: 400)
        scroll.tile()
        coord.onBufferReplaced()
        spin()
        tv.layoutManager!.ensureLayout(for: tv.textContainer!)
        try XCTSkipIf(tv.visibleRect.height < 10, "clip never sized (headless)")

        // Scroll so line ~120 is at the top.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: lineRect(120, tv, doc).minY))
        scroll.reflectScrolledClipView(scroll.contentView)
        spin()

        // The exact computation the (fixed) gutter does: visible range from tv.visibleRect.
        let lm = tv.layoutManager!, tc = tv.textContainer!
        let inset = tv.textContainerInset.height
        let vis = tv.visibleRect
        let glyphRange = lm.glyphRange(forBoundingRect: NSRect(x: 0, y: vis.minY - inset, width: tv.bounds.width,
                                                               height: vis.height + inset * 2), in: tc)
        let firstChar = lm.characterIndexForGlyph(at: glyphRange.location)
        let ns = tv.string as NSString
        var lineNo = 1, i = 0
        while i < firstChar { if ns.character(at: i) == 10 { lineNo += 1 }; i += 1 }
        XCTAssertGreaterThan(lineNo, 110, "gutter's first visible line should track the scroll target (~line 120 at top), not lag near the first viewport")
    }

    /// No spotlight + a tall file: pinning the clip to the top-left makes line 1 visible.
    func testNoSpotlightPinsToTop() throws {
        let doc = try loadDoc(tallSwiftFile(2000), tag: "top")
        let (scroll, tv, coord) = makeEditor(doc, spotlight: nil)
        scroll.frame = NSRect(x: 0, y: 0, width: 560, height: 640)
        scroll.tile()
        coord.onBufferReplaced()
        // Mirror makeNSView's deferred no-spotlight pin.
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        spin()
        XCTAssertLessThan(scroll.documentVisibleRect.minY, 5, "viewport not pinned to top")
        // NOTE: documentVisibleRect.minX is the ruler's inherent -46 inset, not a scroll position —
        // scroll(to:.zero) cannot change it and it does not hide text. So we assert Y/top only.
        XCTAssertTrue(scroll.documentVisibleRect.intersects(lineRect(1, tv, doc)), "line 1 not visible")
    }
}
