import XCTest
import AppKit
import TestSupport
@testable import VerbinalCode

/// Structural guards for the editor's text stack. NOTE: the actual "blank Code panel" was NOT a
/// text-view layer-compositing fault (the text view's own layer always held the glyphs); it was the
/// line-number gutter filling an oversized rect and corrupting the document's compositing — see
/// `EditorGutterCompositeTests` for the real regression guard and `LineNumberRulerView` for the fix.
/// These tests still assert useful invariants (the factory's vended scroll view + visible ruler, and
/// that the text view's layer renders glyphs at all).
@MainActor
final class EditorLayerTests: XCTestCase {

    private let sample = """
    import Foundation

    func greet(_ name: String) -> String {
        let message = "Hello, \\(name)!"
        return message
    }

    struct Point { var x: Int; var y: Int }
    """

    private func loadDoc(_ text: String, _ tag: String) throws -> EditorDocument {
        let tmp = NSTemporaryDirectory() + "verbinal-layer-\(getpid())-\(tag).swift"
        try text.write(toFile: tmp, atomically: true, encoding: .utf8)
        let doc = EditorDocument()
        doc.load(path: (tmp as NSString).lastPathComponent, root: (tmp as NSString).deletingLastPathComponent)
        return doc
    }

    private func spin(_ s: TimeInterval = 0.03, times: Int = 8) {
        for _ in 0..<times { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    }

    /// Light (glyph) pixels in the LAYER render of `view` — the compositing path the screen uses.
    private func layerLightPixels(_ view: NSView, _ size: NSSize) -> Int {
        guard let layer = view.layer else { return -1 }
        let w = Int(size.width), h = Int(size.height)
        guard w > 1, h > 1,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return -1 }
        layer.render(in: ctx.cgContext)
        return EditorRender.lightPixels(rep, stride: 3)
    }

    /// The offscreen harness can't reproduce the in-app compositing fault, so guard the structural
    /// contract instead: the editor must use the AppKit-VENDED scroll view (documentView === the
    /// text view), not a hand-built NSScrollView — the hand-built one broke clip→scroll layer
    /// compositing (clipLayerPx>0, scrollLayerPx=0 → blank panel). A regression back to a manual
    /// scroll view, or losing the ruler/editability, fails here.
    func testFactoryUsesVendedScrollView() throws {
        guard let (scroll, tv, ruler) = CodeEditorView.makeEditorScrollView() else { return XCTFail("nil factory") }
        XCTAssertTrue(scroll.documentView === tv, "text view must be the vended scroll view's documentView")
        XCTAssertNotNil(tv.layoutManager, "text view must have a working TextKit layout manager")
        XCTAssertTrue(tv.isEditable, "editor must be editable")
        XCTAssertTrue(scroll.rulersVisible)
        XCTAssertTrue(ruler.clientView === tv, "line-number ruler must target the text view")
    }

    func testTextViewLayerShowsGlyphs() throws {
        let doc = try loadDoc(sample, "main")
        guard let (scroll, tv, ruler) = CodeEditorView.makeEditorScrollView() else { return XCTFail() }
        tv.appearance = NSAppearance(named: .darkAqua)
        let coord = CodeEditorView.Coordinator(document: doc)
        coord.textView = tv; coord.scrollView = scroll; coord.ruler = ruler
        coord.language = .swift
        tv.string = doc.text
        tv.delegate = coord

        // Simulate NSHostingView: a layer-backed container hosting the scroll view, in a window.
        let size = NSSize(width: 400, height: 260)
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true                 // forces the whole subtree layer-backed
        scroll.frame = container.bounds
        container.addSubview(scroll)
        let window = NSWindow(contentRect: container.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container

        coord.onBufferReplaced()
        spin()
        tv.layoutManager?.ensureLayout(for: tv.textContainer!)
        container.displayIfNeeded()
        tv.display()
        spin(times: 2)

        // Device-independent structural guard (always runs, even when the host can't rasterize a layer):
        // the text view must hold the document and have laid out a non-empty glyph range. A hollow text
        // view fails here without any pixels.
        XCTAssertEqual(tv.string, doc.text, "text view did not hold the loaded document")
        XCTAssertGreaterThan(tv.layoutManager?.numberOfGlyphs ?? 0, 0, "no glyphs laid out for the document")

        let n = layerLightPixels(tv, NSSize(width: tv.bounds.width, height: min(tv.bounds.height, 260)))
        // Cross-check via the shared cacheDisplay probe (the path the screen composites) — same conclusion,
        // a different rasterizer; -1 on either when the host is headless, so we skip the PIXEL claim only.
        let probe = EditorRender.offscreenRep(for: tv).map { EditorRender.lightPixels($0, stride: 3) } ?? -1
        print("[editor-layer] text view LAYER light pixels = \(n)  cacheDisplay probe = \(probe)")
        try XCTSkipIf(n < 0 && probe < 0, "platform cannot render layer or cache bitmap")
        XCTAssertGreaterThan(max(n, probe), 0, "text view's compositing LAYER has no glyphs — blank-panel bug")
    }
}
