import AppKit
import SwiftUI
import XCTest
import TestSupport
@testable import VerbinalCode

/// QA2-05b: opening a file "at line 40" lands on line 40 — even when that file is not the one in the editor yet.
/// The real SourceView in a window: the reveal is asked for at once, the file's text arrives a moment later.
@MainActor
final class RevealLineTests: XCTestCase {
    private func lines(_ n: Int, _ tag: String) -> String { (1...n).map { "// \(tag) line \($0)" }.joined(separator: "\n") + "\n" }

    func testOpeningAnotherFileAtALineLandsOnThatLine() throws {
        let root = try TempDir.make("verbinal-reveal-")
        defer { try? FileManager.default.removeItem(atPath: root) }
        try lines(12, "a").write(toFile: root + "/a.swift", atomically: true, encoding: .utf8)
        try lines(160, "b").write(toFile: root + "/b.swift", atomically: true, encoding: .utf8)
        let m = AppModel(defaults: ephemeralDefaults("reveal"),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: root + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.repo = RepoModel(root: root, files: [FileEntry(path: "a.swift", loc: 12, bytes: 200), FileEntry(path: "b.swift", loc: 160, bytes: 3000)])
        let hosting = NSHostingView(rootView: SourceView(model: m).frame(width: 640, height: 420))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.6)) }

        m.revealInCode(path: "a.swift", line: 3)   // a file is in the editor
        settle()
        m.revealInCode(path: "b.swift", line: 120) // another one, at a line far below the first screen
        settle()

        let tv = try XCTUnwrap(QAPanelLayoutTests.descendants(of: hosting).compactMap { $0 as? NSTextView }.first)
        XCTAssertTrue(tv.string.hasPrefix("// b line 1\n"), "b.swift is in the editor")
        let lineStart = (tv.string as NSString).range(of: "// b line 120\n").location
        XCTAssertEqual(tv.selectedRange().location, lineStart, "the caret is on line 120")
        let lm = try XCTUnwrap(tv.layoutManager), tc = try XCTUnwrap(tv.textContainer)
        let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: lineStart, length: 1), actualCharacterRange: nil)
        let rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
        XCTAssertTrue(tv.visibleRect.intersects(rect), "line 120 is on screen (visible \(tv.visibleRect), line at \(rect))")
    }
}
