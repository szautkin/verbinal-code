import XCTest
import SwiftUI
import AppKit
import TestSupport
@testable import VerbinalCode

/// Offscreen snapshot of the SwiftUI Bases panel (no GUI launch) — hosts `BasesPanel` over a populated
/// AppModel and rasterizes it via the shared cacheDisplay probe, writing /tmp/verbinal-bases-panel.png so
/// the layout/polish can be eyeballed. Skips the pixel write on a host that can't vend a backing bitmap.
final class BasesPanelSnapshotTests: XCTestCase {
    @MainActor
    func testBasesPanelRendersOffscreen() throws {
        let m = AppModel(defaults: UserDefaults(suiteName: "bases-panel-\(UUID().uuidString)")!)
        // A glaciarius-shaped sample: a store hub + decoupled role/shared islands.
        let paths = [
            "src/store/slices/a", "src/store/sagas/b", "src/store/selectors/c",
            "src/roles/guardian/home", "src/roles/guardian/card",
            "src/roles/coach/home", "src/roles/skater/home",
            "src/shared/ui", "src/shared/forms",
        ]
        m.repo = RepoModel(root: "/r", files: paths.map { FileEntry(path: $0 + ".ts", loc: 240, bytes: 5000) })
        func fn(_ p: String) -> FunctionSymbol { FunctionSymbol(name: "fn", filePath: p + ".ts", startLine: 1, endLine: 40, kind: .impure, isAsync: false, isExported: true) }
        m.functionsByFile = Dictionary(grouping: paths.map { fn($0) }, by: { $0.filePath })
        let id: (String) -> String = { "\($0).ts#fn#0" }
        var calls = [
            CallEdge(fromID: id("src/store/slices/a"), toID: id("src/store/sagas/b")),
            CallEdge(fromID: id("src/store/sagas/b"), toID: id("src/store/selectors/c")),
            CallEdge(fromID: id("src/roles/guardian/home"), toID: id("src/roles/guardian/card")),
        ]
        for r in ["src/roles/guardian/home", "src/roles/coach/home", "src/roles/skater/home", "src/shared/ui"] {
            calls.append(CallEdge(fromID: id(r), toID: id("src/store/slices/a")))
        }
        m.callEdges = calls
        m.setBasesMode(true)
        _ = m.basePartition                              // force the cluster
        m.setBaseCollapsed("base:src/shared", true)      // show a collapsed-island chevron too
        XCTAssertGreaterThanOrEqual(m.basePartition.bases.count, 3)
        XCTAssertEqual(m.basePartition.baseByFile.count, 9, "all 9 input files are assigned to a base")

        let size = NSSize(width: 340, height: 640)
        let host = NSHostingView(rootView:
            BasesPanel(model: m)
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
            try data.write(to: URL(fileURLWithPath: "/tmp/verbinal-bases-panel.png"))
            print("[bases-panel] wrote /tmp/verbinal-bases-panel.png  bases=\(m.basePartition.bases.count) px=\(rep.pixelsWide)x\(rep.pixelsHigh)")
        }
    }
}
