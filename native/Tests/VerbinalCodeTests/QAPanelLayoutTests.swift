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

    /// QA-10: with the selection pill, the tool pill, an assistant at work and an assistant's note all up at once,
    /// nothing at the top of the board covers anything else.
    func testTheTopOfTheBoardStacksInsteadOfOverlapping() async throws {
        try await AXReadable.require()
        let m = AppModel.shared
        let savedSel = m.selection, savedInfo = m.mcpInfo, savedTool = m.boardTool
        defer { m.selection = savedSel; m.mcpInfo = savedInfo; m.boardTool = savedTool; AgentLiveActivity.shared.dismiss() }
        m.selection = ["file:a.swift", "file:b.swift", "file:c.swift", "file:d.swift", "file:e.swift"]
        m.mcpInfo = "QA: how Verbinal Code renders a repo"
        m.boardTool = .moveFiles
        AgentLiveActivity.shared.record(origin: "qa", tool: "show_info")

        let elements = await readOnScreen(BoardTopHUD(model: m).frame(height: 400), width: 900)
        func frame(_ needle: String) throws -> CGRect {
            try XCTUnwrap(elements.first { ($0.name ?? "").contains(needle) }?.frame,
                          "\(needle) is on the board: \(elements.compactMap(\.name))")
        }
        let items = try [frame("5 selected"), frame("MOVE FILES"), frame("QA: how Verbinal Code"), frame("AI agent used")]
        for i in items.indices { for j in items.indices where j > i {
            XCTAssertFalse(items[i].intersects(items[j]), "\(items[i]) overlaps \(items[j])")
        } }
        XCTAssertLessThan(items[0].minY, items[2].minY, "the person's own state sits above the messages (screen y grows down)")
    }

    /// Lays `view` out in an on-screen window at `width` and reads it the way the UI pointer does.
    private func readOnScreen<V: View>(_ view: V, width: CGFloat) async -> [UIElement] {
        let (window, _) = Self.host(view.uiWindowPlace(.main), width: width)
        window.setFrameOrigin(NSPoint(x: 140, y: 140))
        window.orderFrontRegardless()
        defer { window.close() }
        let presenter = UIHintPresenter(store: UIHintStore(), source: AXElementSource(screenName: { _, _, _ in "qa" }),
                                        screenSignature: { "qa" })
        await presenter.ready()
        try? await Task.sleep(for: .milliseconds(300))
        return presenter.snapshot().elements
    }

    /// QA-12: in a narrow code header the file NAME stays whole; only its folder gives way.
    func testTheCodeHeaderNeverCutsTheFileName() async throws {
        try await AXReadable.require()
        let path = "native/Sources/VerbinalCode/App/AppModel.swift"
        func header() -> some View {
            HStack(spacing: 6) {
                PathTitle(path: path).layoutPriority(1)
                Spacer()
                Text("Ln 120, Col 4").font(.cadCaption)
            }
        }
        let wide = await readOnScreen(header(), width: 900)
        let narrow = await readOnScreen(header(), width: 230)
        let wideName = try XCTUnwrap(wide.first { $0.name == "AppModel.swift" }?.frame)
        let narrowName = try XCTUnwrap(narrow.first { $0.name == "AppModel.swift" }?.frame,
                                       "the name is its own text: \(narrow.compactMap(\.name))")
        XCTAssertEqual(narrowName.width, wideName.width, accuracy: 0.5, "the name keeps its full width at 230 pt")
        let wideFolder = try XCTUnwrap(wide.first { $0.name == "native/Sources/VerbinalCode/App/" }?.frame)
        let narrowFolder = try XCTUnwrap(narrow.first { $0.name == "native/Sources/VerbinalCode/App/" }?.frame)
        XCTAssertLessThan(narrowFolder.width, wideFolder.width, "the folder is what gives way")
    }
}
