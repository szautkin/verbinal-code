import XCTest
import AppKit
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
    /// from its root via cacheDisplay. Returns -1 when the platform can't produce a bitmap (headless).
    private func documentLightPixels(_ view: NSView) -> Int {
        let rect = view.bounds
        guard rect.width > 1, rect.height > 1,
              let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return -1 }
        view.cacheDisplay(in: rect, to: rep)
        let xStart = Int(60.0 / rect.width * Double(rep.pixelsWide))
        var light = 0
        for x in stride(from: xStart, to: rep.pixelsWide, by: 2) {
            for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.5 { light += 1 }
            }
        }
        return light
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

        let docLight = documentLightPixels(container)
        window.orderOut(nil)
        print("[gutter-composite] document light pixels (from container root) = \(docLight)")
        try XCTSkipIf(docLight < 0, "platform cannot render offscreen bitmap (headless)")
        XCTAssertGreaterThan(docLight, 0,
            "document is blank when rendered through the gutter/scroll/host tree — the blank-panel regression")
    }
}
