import XCTest
import AppKit
import TestSupport
@testable import VerbinalCode

/// Regression guard for the "blank Code panel": the line-number gutter (`LineNumberRulerView`) must
/// not blank the document. The ruler's `drawHashMarksAndLabels(in:)` is handed a `rect` spanning the
/// FULL scroll-view width (not the 46pt gutter); filling that `rect` painted across the document
/// column and, in the layer-backed NSScrollView/NSHostingView tree the app runs in, corrupted the
/// text view's compositing so the glyphs never reached the screen.
///
/// Unlike `EditorLayerTests` (which renders an isolated CALayer via `layer.render(in:)` and could not
/// reproduce the fault) and `EditorRenderTests` (which renders `tv.bounds` from its own origin, blind
/// to the scroll/clip), this mounts the REAL editor factory in a layer-backed container + window — the
/// NSHostingView analog — and rasterizes from the CONTAINER root via `cacheDisplay`, the path that
/// actually goes blank. It fails on `rect.fill()` and passes on `bounds.fill()`.
@MainActor
final class EditorGutterCompositeTests: XCTestCase {

    private func tallSwiftFile(_ lines: Int) -> String {
        (1...lines).map { "func generated_function_number_\($0)() -> Int { return \($0) }  // line \($0)" }
            .joined(separator: "\n")
    }

    private func spin(_ s: TimeInterval = 0.02, times: Int = 25) {
        for _ in 0..<times { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    }

    /// Light (glyph) pixels in the DOCUMENT region (x >= 60, past the 46pt gutter) of `view` rendered
    /// from its root via the shared cacheDisplay probe. Returns -1 when the platform can't produce a
    /// bitmap (headless).
    private func documentLightPixels(_ view: NSView) -> Int {
        let rect = view.bounds
        guard rect.width > 1, let rep = EditorRender.offscreenRep(for: view) else { return -1 }
        let xStart = Int(60.0 / rect.width * Double(rep.pixelsWide))
        return EditorRender.lightPixels(rep, stride: 2, xStart: xStart)
    }

    func testGutterDoesNotBlankTheDocument() throws {
        let tmp = NSTemporaryDirectory() + "verbinal-gutter-\(getpid()).swift"
        try tallSwiftFile(1500).write(toFile: tmp, atomically: true, encoding: .utf8)
        let doc = EditorDocument()
        doc.load(path: (tmp as NSString).lastPathComponent, root: (tmp as NSString).deletingLastPathComponent)

        guard let (scroll, tv, ruler) = CodeEditorView.makeEditorScrollView() else { return XCTFail("nil factory") }
        tv.appearance = NSAppearance(named: .darkAqua)
        scroll.appearance = NSAppearance(named: .darkAqua)
        let coord = CodeEditorView.Coordinator(document: doc)
        coord.textView = tv; coord.scrollView = scroll; coord.ruler = ruler
        coord.language = .swift
        tv.delegate = coord
        tv.string = doc.text

        // Mimic NSHostingView: a layer-backed container hosting the scroll view, in a real window.
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 640))
        container.wantsLayer = true
        scroll.frame = container.bounds
        scroll.autoresizingMask = [.width, .height]
        container.addSubview(scroll)
        let window = NSWindow(contentRect: container.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        window.makeKeyAndOrderFront(nil)

        coord.appliedBufferVersion = doc.bufferVersion
        coord.onBufferReplaced()
        coord.pinViewport(hasSpotlight: false)
        spin()
        tv.layoutManager?.ensureLayout(for: tv.textContainer!)
        spin(times: 8)

        // Device-independent structural guard (always runs, even headless): the gutter must be the NARROW
        // 46pt column, not the full scroll-view width — filling an oversized rect is exactly what blanked
        // the document. And the text view must hold the source with glyphs laid out past the gutter inset.
        XCTAssertEqual(ruler.ruleThickness, LineNumberRulerView.gutterWidth, accuracy: 0.5,
                       "the line-number gutter must stay the narrow 46pt column (oversized fill = blank panel)")
        XCTAssertEqual(tv.string, doc.text, "text view did not hold the source")
        XCTAssertGreaterThan(tv.layoutManager?.numberOfGlyphs ?? 0, 0, "no glyphs laid out for the document")

        let docLight = documentLightPixels(container)
        window.orderOut(nil)
        print("[gutter-composite] document light pixels (from container root) = \(docLight)")
        try XCTSkipIf(docLight < 0, "platform cannot render offscreen bitmap (headless)")
        XCTAssertGreaterThan(docLight, 0,
            "document is blank when rendered through the gutter/scroll/host tree — the blank-panel regression")
    }
}
