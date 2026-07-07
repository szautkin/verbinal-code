import XCTest
import SwiftUI
import AppKit
import TestSupport
@testable import VerbinalCode

/// Offscreen snapshot of the SwiftUI Slabs panel (no GUI launch) — a populated model with a custom slab,
/// default islands, and the "Layout storage" footer section, written to /tmp/verbinal-slabs-panel.png
/// for eyeballing. Skips the pixel write when the host can't vend a bitmap.
final class SlabsPanelSnapshotTests: XCTestCase {
    @MainActor
    func testSlabsPanelRendersStorageSection() throws {
        let m = AppModel(defaults: ephemeralDefaults("slabs-panel"))
        m.repo = RepoModel(root: "/r", files: [
            FileEntry(path: "src/a.ts", loc: 100, bytes: 1000),
            FileEntry(path: "src/b.test.ts", loc: 40, bytes: 400),
            FileEntry(path: "lib/x.ts", loc: 80, bytes: 800),
            FileEntry(path: "lib/y.ts", loc: 70, bytes: 700),
        ])
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        let slabID = m.createSlab(name: "Tests", rule: GroupRule(query: ".test."))
        XCTAssertTrue(slabID.hasPrefix(Slab.keyPrefix))
        XCTAssertEqual(m.overlay.slabs.count, 1)
        XCTAssertEqual(m.overlay.slabs.first?.name, "Tests")
        XCTAssertEqual(m.overlay.slabs.first?.rule?.query, ".test.")
        XCTAssertEqual(m.overlay.slabs.first?.id, slabID)
        m.focusPlate(m.basePartition.bases[0].id)   // board-selected island → its row highlights + expands

        guard SnapshotHost.renderPNG(SlabsPanel(model: m), size: NSSize(width: 340, height: 640),
                                     to: "/tmp/verbinal-slabs-panel.png") != nil
        else { throw XCTSkip("host cannot rasterize a bitmap") }
    }
}
