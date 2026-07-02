import XCTest
import SwiftUI
import AppKit
import TestSupport
@testable import VerbinalCode

/// Offscreen snapshot of the SwiftUI Selection panel (no GUI launch) — hosts `SelectionPanel` over a
/// populated AppModel with a mixed selection (an auto-placed file, a slab-claimed file, a base-pinned
/// file) so the "Move to" menu button and the per-row island · pin badges render, writing
/// /tmp/verbinal-selection-panel.png for eyeballing. Skips the pixel write when no bitmap is available.
final class SelectionPanelSnapshotTests: XCTestCase {
    @MainActor
    func testSelectionPanelRendersIslandBadges() throws {
        let m = AppModel(defaults: UserDefaults(suiteName: "sel-panel-\(UUID().uuidString)")!)
        m.repo = RepoModel(root: "/r", files: [
            FileEntry(path: "src/a.ts", loc: 100, bytes: 1000),
            FileEntry(path: "src/b.test.ts", loc: 40, bytes: 400),
            FileEntry(path: "lib/x.ts", loc: 80, bytes: 800),
            FileEntry(path: "lib/y.ts", loc: 70, bytes: 700),
        ])
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        _ = m.createSlab(name: "Tests", rule: GroupRule(query: ".test."))          // slab-claimed → pin badge
        if let other = m.basePartition.bases.first(where: { $0.id != m.basePartition.baseByFile["lib/x.ts"] }) {
            m.pinFilesToBase(other.id, ["file:lib/x.ts"])                          // base-pinned → pin badge
        }
        m.selection = ["file:src/a.ts", "file:src/b.test.ts", "file:lib/x.ts"]

        // The rows must have island info to badge: auto (no pin), slab + pin, pinned base + pin.
        XCTAssertEqual(m.fileIsland("src/a.ts")?.overridden, false)
        XCTAssertEqual(m.fileIsland("src/b.test.ts")?.overridden, true)
        XCTAssertEqual(m.fileIsland("lib/x.ts")?.overridden, true)

        let size = NSSize(width: 340, height: 480)
        let host = NSHostingView(rootView:
            SelectionPanel(model: m)
                .frame(width: size.width, height: size.height)
                .background(Color(red: 0.11, green: 0.12, blue: 0.14))
                .preferredColorScheme(.dark))
        host.frame = NSRect(origin: .zero, size: size)
        host.wantsLayer = true
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))   // let SwiftUI lay out + render
        host.displayIfNeeded()

        guard let rep = EditorRender.offscreenRep(for: host) else { throw XCTSkip("host cannot rasterize a bitmap") }
        if let data = rep.representation(using: .png, properties: [:]) {
            try data.write(to: URL(fileURLWithPath: "/tmp/verbinal-selection-panel.png"))
            print("[selection-panel] wrote /tmp/verbinal-selection-panel.png px=\(rep.pixelsWide)x\(rep.pixelsHigh)")
        }
    }
}
