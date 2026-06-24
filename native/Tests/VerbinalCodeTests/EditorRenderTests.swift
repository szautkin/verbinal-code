import XCTest
import AppKit
import TestSupport
@testable import VerbinalCode

/// Reproduces the "blank Code panel" symptom headlessly: build a text view the way the editor
/// does, apply syntax foreground colors to its text storage, render it offscreen in dark
/// appearance, and count light (glyph) pixels. Zero light pixels == the blank panel.
///
/// Compares the `NSTextView.scrollableTextView()` factory (TextKit 2 on modern macOS) against a
/// hand-built TextKit 1 stack, to pinpoint whether the rendering path is the culprit.
final class EditorRenderTests: XCTestCase {

    private let sample = """
    import Foundation

    func greet(_ name: String) -> String {
        let message = "Hello, \\(name)!"
        return message
    }
    """

    /// Render an NSTextView offscreen and count pixels brighter than mid-gray (i.e. glyphs on the
    /// dark editor background). Returns -1 if the platform can't produce a bitmap (headless CI) — via the
    /// shared `EditorRender.offscreenRep` probe.
    private func lightPixelCount(_ tv: NSTextView, _ size: NSSize) -> Int {
        tv.frame = NSRect(origin: .zero, size: size)
        tv.textContainer?.containerSize = NSSize(width: size.width, height: CGFloat.greatestFiniteMagnitude)
        tv.layoutManager?.ensureLayout(for: tv.textContainer!)
        guard let rep = EditorRender.offscreenRep(for: tv) else { return -1 }
        return EditorRender.lightPixels(rep, stride: 2)
    }

    /// Device-independent structural guard that runs even when offscreen rendering is unavailable: after
    /// the editor configures + lays out the sample, the TextKit stack must hold the text and have laid out
    /// a non-empty glyph range with the syntax foreground color applied. A hollow text view (the blank
    /// panel's upstream cause) fails HERE without needing any pixels.
    private func assertLaidOutGlyphs(_ tv: NSTextView, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(tv.string, sample, "text view did not hold the sample source", file: file, line: line)
        guard let lm = tv.layoutManager, let tc = tv.textContainer else {
            return XCTFail("text view has no TextKit layout manager / container", file: file, line: line)
        }
        lm.ensureLayout(for: tc)
        XCTAssertGreaterThan(lm.numberOfGlyphs, 0, "no glyphs were laid out for the sample", file: file, line: line)
        var range = NSRange(location: 0, length: 0)
        let fg = tv.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: &range) as? NSColor
        XCTAssertNotNil(fg, "the syntax foreground color was not applied to the text", file: file, line: line)
    }

    private func configure(_ tv: NSTextView) {
        tv.appearance = NSAppearance(named: .darkAqua)
        tv.isEditable = true
        tv.isRichText = false
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.string = sample
        if let ts = tv.textStorage {
            ts.addAttribute(.foregroundColor, value: NSColor.textColor,
                            range: NSRange(location: 0, length: ts.length))
        }
    }

    func testScrollableFactoryTextViewRenders() throws {
        let scroll = NSTextView.scrollableTextView()
        guard let tv = scroll.documentView as? NSTextView else { return XCTFail("no doc view") }
        _ = tv.layoutManager   // mirror the ruler: forces TextKit 1 fallback
        configure(tv)
        tv.frame = NSRect(x: 0, y: 0, width: 360, height: 140)
        assertLaidOutGlyphs(tv)   // device-independent: always runs (the suite isn't hollow on a headless host)
        let n = lightPixelCount(tv, NSSize(width: 360, height: 140))
        print("[editor-render] scrollableTextView light pixels = \(n)")
        try XCTSkipIf(n < 0, "platform cannot render offscreen bitmap")
        XCTAssertGreaterThan(n, 0, "scrollableTextView() rendered no glyphs — blank-panel repro")
    }

    /// The faithful path: the editor's real factory + the real Coordinator.onBufferReplaced ->
    /// applyForeground, with a real EditorDocument. If THIS renders blank, the bug is in the apply
    /// logic; if it renders text, the bug is upstream (SwiftUI lifecycle / window appearance).
    @MainActor
    func testRealEditorPathRendersText() throws {
        let tmp = NSTemporaryDirectory() + "verbinal-render-\(getpid()).swift"
        try sample.write(toFile: tmp, atomically: true, encoding: .utf8)
        let root = (tmp as NSString).deletingLastPathComponent
        let file = (tmp as NSString).lastPathComponent

        let doc = EditorDocument()
        doc.load(path: file, root: root)
        XCTAssertFalse(doc.text.isEmpty, "document failed to load sample")

        guard let (scroll, tv, ruler) = CodeEditorView.makeEditorScrollView() else {
            return XCTFail("factory returned nil")
        }
        tv.appearance = NSAppearance(named: .darkAqua)
        scroll.appearance = NSAppearance(named: .darkAqua)
        tv.string = doc.text

        let coord = CodeEditorView.Coordinator(document: doc)
        coord.textView = tv
        coord.scrollView = scroll
        coord.ruler = ruler
        coord.language = .swift
        tv.delegate = coord
        coord.onBufferReplaced()   // real apply path (synchronous foreground; async highlight ignored)

        // Device-independent structural guard (always runs): the real apply path laid out glyphs for the
        // loaded document and the synchronous foreground attribute landed on the storage. If THIS fails the
        // apply logic is broken — independent of whether the host can rasterize a bitmap.
        tv.frame = NSRect(x: 0, y: 0, width: 360, height: 140)
        XCTAssertEqual(tv.string, doc.text, "text view did not hold the loaded document")
        if let tc = tv.textContainer { tv.layoutManager?.ensureLayout(for: tc) }
        XCTAssertGreaterThan(tv.layoutManager?.numberOfGlyphs ?? 0, 0, "real editor path laid out no glyphs")
        XCTAssertNotNil(tv.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil),
                        "real apply path set no foreground color")

        let n = lightPixelCount(tv, NSSize(width: 360, height: 140))
        print("[editor-render] REAL editor path light pixels = \(n)")
        try XCTSkipIf(n < 0, "platform cannot render offscreen bitmap")
        XCTAssertGreaterThan(n, 0, "real editor path rendered no glyphs — blank-panel repro")
    }

    func testManualTextKit1StackRenders() throws {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 360, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        let tv = NSTextView(frame: .zero, textContainer: container)
        configure(tv)
        tv.frame = NSRect(x: 0, y: 0, width: 360, height: 140)
        assertLaidOutGlyphs(tv)   // device-independent: always runs
        let n = lightPixelCount(tv, NSSize(width: 360, height: 140))
        print("[editor-render] manual TextKit1 light pixels = \(n)")
        try XCTSkipIf(n < 0, "platform cannot render offscreen bitmap")
        XCTAssertGreaterThan(n, 0, "manual TextKit1 stack rendered no glyphs")
    }
}
