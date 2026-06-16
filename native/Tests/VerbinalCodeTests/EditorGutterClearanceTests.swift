import XCTest
import AppKit
@testable import VerbinalCode

/// Regression guards for the editor's horizontal layout + spotlight scroll, after the gutter fix:
///  • the line-number gutter is drawn OVER the document's left edge (NSScrollView doesn't inset
///    content for a ruler), so the text must inset past it or every line's start is hidden;
///  • centering a function near the END of a file must not over-scroll past the last line.
@MainActor
final class EditorGutterClearanceTests: XCTestCase {

    private func spin(_ s: TimeInterval = 0.02, times: Int = 30) { for _ in 0..<times { RunLoop.current.run(until: Date().addingTimeInterval(s)) } }

    private func tallSwiftFile(_ lines: Int) -> String {
        (1...lines).map { "    func generated_function_number_\($0)() -> Int { return \($0) }" }.joined(separator: "\n")
    }

    private func loadDoc(_ text: String, _ tag: String) throws -> EditorDocument {
        let tmp = NSTemporaryDirectory() + "verbinal-clearance-\(getpid())-\(tag).swift"
        try text.write(toFile: tmp, atomically: true, encoding: .utf8)
        let doc = EditorDocument()
        doc.load(path: (tmp as NSString).lastPathComponent, root: (tmp as NSString).deletingLastPathComponent)
        return doc
    }

    private func mount(_ scroll: NSScrollView, _ tv: NSTextView, _ ruler: LineNumberRulerView,
                       _ coord: CodeEditorView.Coordinator, spotlight: ClosedRange<Int>?, _ doc: EditorDocument) -> NSWindow {
        tv.appearance = NSAppearance(named: .darkAqua); scroll.appearance = NSAppearance(named: .darkAqua)
        coord.textView = tv; coord.scrollView = scroll; coord.ruler = ruler
        coord.language = .swift; coord.spotlight = spotlight
        tv.delegate = coord; tv.string = doc.text
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 600)); container.wantsLayer = true
        scroll.frame = container.bounds; scroll.autoresizingMask = [.width, .height]; container.addSubview(scroll)
        let w = NSWindow(contentRect: container.frame, styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentView = container; w.makeKeyAndOrderFront(nil)
        coord.appliedBufferVersion = doc.bufferVersion
        coord.onBufferReplaced(); coord.pinViewport(hasSpotlight: spotlight != nil)
        spin(); tv.layoutManager?.ensureLayout(for: tv.textContainer!); spin(times: 10)
        return w
    }

    /// The text view's left inset must clear the gutter, else the ruler hides the start of every line.
    func testTextInsetClearsGutter() throws {
        guard let (_, tv, _) = CodeEditorView.makeEditorScrollView() else { return XCTFail("nil factory") }
        XCTAssertGreaterThanOrEqual(tv.textContainerInset.width, LineNumberRulerView.gutterWidth,
            "text inset (\(tv.textContainerInset.width)) must clear the gutter (\(LineNumberRulerView.gutterWidth)) or line starts hide behind it")
    }

    /// Integration: a line's first glyph must render to the RIGHT of the gutter's right edge.
    func testLineStartsClearGutter() throws {
        let doc = try loadDoc(tallSwiftFile(800), "clear")
        guard let (scroll, tv, ruler) = CodeEditorView.makeEditorScrollView() else { return XCTFail() }
        let coord = CodeEditorView.Coordinator(document: doc)
        let w = mount(scroll, tv, ruler, coord, spotlight: 400...405, doc)
        defer { w.orderOut(nil) }

        // Window-x of the first glyph on a visible line vs. the gutter's right edge.
        let ns = doc.text as NSString
        var starts: [Int] = []; ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, r, _, _ in starts.append(r.location) }
        let line = 400
        let gi = tv.layoutManager!.glyphIndexForCharacter(at: starts[line - 1])
        let gr = tv.layoutManager!.boundingRect(forGlyphRange: NSRange(location: gi, length: 1), in: tv.textContainer!)
        let glyphWinX = tv.convert(NSPoint(x: gr.minX + tv.textContainerOrigin.x, y: gr.minY), to: nil).x
        let gutterRightWinX = ruler.convert(NSPoint(x: ruler.bounds.maxX, y: 0), to: nil).x
        try XCTSkipIf(glyphWinX == 0 && gutterRightWinX == 0, "headless: no window geometry")
        XCTAssertGreaterThanOrEqual(glyphWinX, gutterRightWinX,
            "line \(line) first glyph at x=\(glyphWinX) is hidden behind the gutter (right edge x=\(gutterRightWinX))")
    }

    /// Centering a function near the END of the file must not scroll past the last line (no blank below).
    func testNearEndFunctionDoesNotOverscroll() throws {
        let lines = 800
        let doc = try loadDoc(tallSwiftFile(lines), "end")
        guard let (scroll, tv, ruler) = CodeEditorView.makeEditorScrollView() else { return XCTFail() }
        let coord = CodeEditorView.Coordinator(document: doc)
        let w = mount(scroll, tv, ruler, coord, spotlight: (lines-1)...lines, doc)
        defer { w.orderOut(nil) }

        let vis = scroll.documentVisibleRect
        let docHeight = tv.frame.height
        try XCTSkipIf(docHeight <= vis.height, "doc not taller than viewport")
        // The viewport bottom must not exceed the document height (no blank strip past the last line).
        XCTAssertLessThanOrEqual(vis.maxY, docHeight + 1,
            "viewport over-scrolled past the document end: visible=\(NSStringFromRect(vis)) docHeight=\(docHeight)")
        // And the spotlighted last line must still be visible.
        XCTAssertGreaterThan(vis.maxY, docHeight - vis.height - 1, "near-end spotlight not in view")
    }
}
