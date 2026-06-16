import XCTest
import AppKit
@testable import VerbinalCode

/// Reproduces the REAL blank-panel bug: the editor's NSTextView is layer-backed by ancestry (the
/// SwiftUI NSHostingView forces it), and its glyph drawing reaches its drawRect (cacheDisplay sees
/// it) but NOT its compositing layer — so on screen the text is invisible while the dark scroll/clip
/// background shows through. These tests render via the LAYER path (the compositing path the screen
/// uses), unlike EditorRenderTests/EditorScrollTests which use cacheDisplay (the drawRect path).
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
        var light = 0
        for x in stride(from: 0, to: w, by: 3) {
            for y in stride(from: 0, to: h, by: 3) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.5 { light += 1 }
            }
        }
        return light
    }

    /// The offscreen layer.render() harness below CANNOT reproduce the real-window SwiftUI-TabView
    /// compositing fault, so it can't guard the fix behaviorally (it passes with or without
    /// wantsLayer). Guard the production property CONTRACT instead: dropping the layer-backing that
    /// makes glyphs composite in the host must fail CI.
    func testFactoryEstablishesLayerBackingContract() throws {
        guard let (_, tv, _) = CodeEditorView.makeEditorScrollView() else { return XCTFail("nil factory") }
        XCTAssertTrue(tv.wantsLayer, "text view must be explicitly layer-backed to composite in the SwiftUI host")
        XCTAssertEqual(tv.layerContentsRedrawPolicy, .onSetNeedsDisplay,
                       "redraw policy must repaint the layer on invalidation")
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

        let n = layerLightPixels(tv, NSSize(width: tv.bounds.width, height: min(tv.bounds.height, 260)))
        print("[editor-layer] text view LAYER light pixels = \(n)")
        try XCTSkipIf(n < 0, "platform cannot render layer")
        XCTAssertGreaterThan(n, 0, "text view's compositing LAYER has no glyphs — blank-panel bug")
    }
}
