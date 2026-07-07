import XCTest
import SwiftUI
import AppKit
import TestSupport
import ParserKit
@testable import VerbinalCode

/// Offscreen snapshot of the WHOLE Code tab (`SourceView`: header chrome + jump-bar + the live
/// NSTextView editor) over a real on-disk Python file — syntax colors, the diagnostic squiggle +
/// badge, and the selected-function spotlight all land through the REAL pipeline (EditorDocument
/// load → coordinator → detached ParserKit highlight). Writes /tmp/verbinal-editor-hero.png for
/// eyeballing; asserts the pipeline outcomes so it's a regression net, not just a picture.
final class EditorHeroSnapshotTests: XCTestCase {

    private static let sample = """
    \"\"\"Job runner — editor hero sample.\"\"\"
    from dataclasses import dataclass
    import os

    MAX_RETRIES = 3   # module constant


    @dataclass
    class Job:
        name: str
        attempts: int = 0

        def run(self, payload):
            \"\"\"Run the job with retries.\"\"\"
            for attempt in range(MAX_RETRIES):
                try:
                    return self._send(payload, attempt)
                except OSError as err:
                    print(f"retry {attempt}: {err}")
            return None

        def _send(self, payload, attempt):
            path = os.path.join("/tmp", f"{self.name}-{attempt}.out")
            with open(path, "w") as fh:
                fh.write(str(payload)
            return path
    """

    @MainActor
    func testEditorHeroRendersColorsSpotlightAndDiagnostics() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("editor-hero-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.sample.write(to: root.appendingPathComponent("job.py"), atomically: true, encoding: .utf8)

        let m = AppModel(defaults: ephemeralDefaults("editor-hero"))
        m.repo = RepoModel(root: root.path, files: [FileEntry(path: "job.py", loc: 28, bytes: 700)])
        let run = FunctionSymbol(name: "run", filePath: "job.py", startLine: 13, endLine: 20,
                                 kind: .impure, isAsync: false, isExported: false)
        let send = FunctionSymbol(name: "_send", filePath: "job.py", startLine: 22, endLine: 26,
                                  kind: .impure, isAsync: false, isExported: false)
        m.functionsByFile = ["job.py": [run, send]]
        m.selectedPath = "job.py"
        m.selectedFunction = run          // → header label + jump-bar + editor spotlight

        let size = NSSize(width: 560, height: 720)
        let host = NSHostingView(rootView:
            SourceView(model: m)
                .frame(width: size.width, height: size.height)
                .background(Color(red: 0.11, green: 0.12, blue: 0.14))   // the app's dark chrome behind the panel
                .preferredColorScheme(.dark))
        host.frame = NSRect(origin: .zero, size: size)
        host.wantsLayer = true
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)   // match the real app window (AppDelegate)
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        // Let SwiftUI mount (SourceView.onAppear → syncEditor loads the file), then wait for the
        // DETACHED ParserKit highlight to land its diagnostics (the unclosed paren in _send).
        let deadline = Date(timeIntervalSinceNow: 5)
        while m.document.diagnostics.isEmpty, Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))   // settle layout + attribute passes
        host.displayIfNeeded()

        XCTAssertEqual(m.document.path, "job.py", "the editor followed the selection")
        XCTAssertFalse(m.document.diagnostics.isEmpty, "the deliberate unclosed paren produced a diagnostic")
        XCTAssertEqual(m.document.caret, .init(line: 1, col: 1), "the Ln/Col readout published on load")

        guard let rep = EditorRender.offscreenRep(for: host) else { throw XCTSkip("host cannot rasterize a bitmap") }
        if let data = rep.representation(using: .png, properties: [:]) {
            try data.write(to: URL(fileURLWithPath: "/tmp/verbinal-editor-hero.png"))
            print("[editor-hero] wrote /tmp/verbinal-editor-hero.png px=\(rep.pixelsWide)x\(rep.pixelsHigh) diags=\(m.document.diagnostics.count)")
        }
    }
}
