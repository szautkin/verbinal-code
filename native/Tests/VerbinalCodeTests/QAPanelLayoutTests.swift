import AppKit
import SwiftUI
import XCTest
@testable import VerbinalCode

/// QA 2026-12-02 (dev_info/qa-2026-12-02-dev-plan.md, phase A): panel text that was cut off or covered, checked on
/// the real AppKit views SwiftUI lays out — frames, not pixels.
@MainActor
final class QAPanelLayoutTests: XCTestCase {
    /// Every view under `root`, depth first.
    static func descendants(of root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// Hosts `view` at `width`, lays it out in a window (some AppKit controls only size themselves once in one).
    static func host<V: View>(_ view: V, width: CGFloat) -> (NSWindow, NSView) {
        let hosting = NSHostingView(rootView: view.frame(width: width))
        let size = hosting.fittingSize
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: max(size.height, 40)),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
    }

    /// QA-09: the slab's colour well never covers the start of its name, and the `under` field keeps the folder's
    /// leaf when the path doesn't fit.
    func testTheSlabSwatchClearsTheNameAndUnderKeepsTheLeaf() throws {
        let slab = Slab(id: Slab.keyPrefix + "qa", name: "MCP & Agent",
                        rule: GroupRule(kind: nil, query: nil, under: "native/Sources/VerbinalCode/MCP", importsModule: nil),
                        members: [], colorHex: "#EC4899", order: 0)
        let row = SlabRow(model: AppModel.shared, slab: slab, fileCount: 24, zoneRadius: 6,
                          canMoveUp: false, canMoveDown: false, onMoveUp: {}, onMoveDown: {})
        let (window, root) = Self.host(row, width: 300)
        defer { window.close() }
        let views = Self.descendants(of: root)
        let well = try XCTUnwrap(views.first { $0 is NSColorWell }, "the swatch is a colour well")
        let fields = views.compactMap { $0 as? NSTextField }.filter { $0.isEditable }
        let name = try XCTUnwrap(fields.first { $0.stringValue == "MCP & Agent" })
        let wellFrame = well.convert(well.bounds, to: nil), nameFrame = name.convert(name.bounds, to: nil)
        XCTAssertLessThanOrEqual(wellFrame.maxX, nameFrame.minX, "the swatch ends before the name starts: \(wellFrame) vs \(nameFrame)")

        let under = try XCTUnwrap(fields.first { $0.stringValue == "native/Sources/VerbinalCode/MCP" })
        XCTAssertEqual(under.cell?.lineBreakMode, .byTruncatingHead, "a long folder loses its start, not its leaf")
        let contains = try XCTUnwrap(fields.first { $0.placeholderString == "e.g. .test." })
        XCTAssertGreaterThan(under.frame.width, contains.frame.width, "the folder gets the room")
    }
}
