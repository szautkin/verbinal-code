import AppKit
import SwiftUI
import XCTest
import TestSupport
@testable import VerbinalCode

/// open_ui on what a control opens — the robot's "AI Agent", "Lights" — pressed once, as the person's click would, and
/// closed by close_ui; and the system's tooltip never read as a window of the app. Both seen live, 2026-12-02: open_ui
/// "Lights" matched the toolbar item's own group of that name and opened nothing; with the gear's tip showing,
/// Settings read as an empty, nameless window.
@MainActor
final class OpenUIOpenersTests: XCTestCase {
    /// A control inside a group of the same name — as a toolbar item holds its button — that opens a popover by that name.
    private struct Opener: View {
        @State private var show = false
        var body: some View {
            VStack {
                Button { show.toggle() } label: { Image(systemName: "lightbulb") }
                    .accessibilityLabel("Lamp")
                    .popover(isPresented: $show) { Text("Inside the lamp").padding() }
                    .pointable("test.lamp", opens: "Lamp")
                    .uiPresented("Lamp", .popover, isPresented: $show)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Lamp")
            .padding(40)
            .frame(width: 400, height: 240)
            .uiWindowPlace(.main)
        }
    }

    func testOpenUIPressesTheControlThatOpensItAndCloseUICloses() async throws {
        try await AXReadable.require()
        let window = NSWindow(contentRect: NSRect(x: 240, y: 240, width: 400, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Opener())
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))

        let service = UIPointerService.shared
        let opened = await service.setOpen(["target": "Lamp"], open: true)
        XCTAssertTrue(opened.contains("\"done\":true"), opened)
        XCTAssertTrue(opened.contains("presented:Lamp"), "the popover, not the group named like it: \(opened)")
        XCTAssertNotNil(UIPresentations.shared.shown(named: "Lamp"))
        let again = await service.setOpen(["target": "Lamp"], open: true)
        XCTAssertTrue(again.contains("already open"), again)

        let closed = await service.setOpen(["target": "Lamp"], open: false)
        XCTAssertTrue(closed.contains("\"done\":true"), closed)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(UIPresentations.shared.shown(named: "Lamp"))
    }

    // QA4-02: the board's status pills open their lists for an assistant as they do for the person.
    func testTheStatusPillsListsOpenAndClose() async throws {
        try await AXReadable.require()
        let m = AppModel(defaults: ephemeralDefaults("pills"), autoLoadOnInit: false, liveWatcher: false)
        m.repo = RepoModel(root: "/r", files: [FileEntry(path: "a/x.swift", loc: 10, bytes: 100)])
        m.selection = ["file:a/x.swift"]
        let window = NSWindow(contentRect: NSRect(x: 240, y: 240, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SelectionPill(model: m).padding(40).frame(width: 400, height: 200).uiWindowPlace(.main))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        let service = UIPointerService.shared
        let opened = await service.setOpen(["target": "Selection"], open: true)
        XCTAssertTrue(opened.contains("\"done\":true"), opened)
        XCTAssertNotNil(UIPresentations.shared.shown(named: "Selection"))
        let closed = await service.setOpen(["target": "Selection"], open: false)
        XCTAssertTrue(closed.contains("\"done\":true"), closed)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(UIPresentations.shared.shown(named: "Selection"))
    }

    func testTheSystemTooltipIsNeverAWindowOfTheApp() throws {
        let tooltipClass = try XCTUnwrap(NSClassFromString("NSToolTipPanel") as? NSObject.Type, "AppKit's tooltip panel")
        let tip = try XCTUnwrap(tooltipClass.init() as? NSWindow)
        XCTAssertTrue(AXElementSource.isTooltip(tip))
        XCTAssertFalse(AXElementSource.isTooltip(NSWindow()))
        XCTAssertFalse(AXElementSource.isTooltip(NSPanel()))
    }
}

/// Every control on the toolbar is a target by a hand tag (`toolbar.*`), and is called by what it does — never by its
/// icon. Live, 2026-12-02: the pointer read "Light Bulb — Lights", "Split View Horizontally Right — Inspector", and the
/// project switcher as "Move"; VoiceOver read the same.
@MainActor
final class ToolbarTargetsTests: XCTestCase {
    func testEveryToolbarControlHasATagAndANameOfItsOwn() async throws {
        try await AXReadable.require()
        let window = NSWindow(contentRect: NSRect(x: 60, y: 300, width: 1500, height: 200),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.toolbar = AppToolbarController.shared.makeToolbar()
        window.contentView = NSHostingView(rootView: Color.clear.frame(width: 1500, height: 200).uiWindowPlace(.main))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let presenter = UIHintPresenter(store: UIHintStore(),
                                        source: AXElementSource(screenName: { _, _, _ in "toolbar" }),
                                        screenSignature: { "toolbar" })
        await presenter.ready()
        try await Task.sleep(for: .milliseconds(400))
        let controls = presenter.snapshot().elements.filter { $0.kind.isControl && $0.kind != .item }
        // Each by its tag, called by what it does: what VoiceOver says and the pointing tools match.
        let project = AppModel.shared.repo.map { ($0.root as NSString).lastPathComponent } ?? "Open Repository"
        let names = ["toolbar.project": project, "toolbar.back": "Back", "toolbar.frame": "Frame Selection",
                     "toolbar.tool.select": "Select", "toolbar.tool.moveFiles": "Move Files", "toolbar.tool.move": "Move",
                     "toolbar.tool.rotate": "Rotate", "toolbar.tool.resize": "Resize", "toolbar.arrange": "Arrange",
                     "toolbar.snapshot": "Export Image", "toolbar.lights": "Lights", "toolbar.edit": "Edit Shapes",
                     "toolbar.view": "View Options", "toolbar.help": "CodeWorld Controls", "toolbar.agent": "AI Agent",
                     "toolbar.inspector": "Inspector", "toolbar.settings": "Settings", "toolbar.about": "About Verbinal Code"]
        let read = Dictionary(controls.filter(\.stable).map { ($0.id, $0.name ?? "") }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(read, names)
        // The granularity picker's segments are called by their words; nothing else is untagged.
        XCTAssertEqual(controls.filter { !$0.stable }.map(\.name), ["Files", "Functions"])
        XCTAssertEqual(controls.first { $0.id == "toolbar.lights" }?.presents, "Lights")
        XCTAssertEqual(controls.first { $0.id == "toolbar.help" }?.presents, "CodeWorld Controls")

        // Grouped by what the person is doing (2026-12-02, Norman's conceptual model): where · lens · arrange · scene ·
        // app, left to right — Edit Shapes restyles, so it sits with the scene, and Help leads Verbinal's cluster.
        let leftToRight = controls.filter(\.stable).sorted { $0.frame.minX < $1.frame.minX }.map(\.id)
        XCTAssertEqual(leftToRight, ["toolbar.project", "toolbar.back", "toolbar.frame",
                                     "toolbar.tool.select", "toolbar.tool.moveFiles", "toolbar.tool.move", "toolbar.tool.rotate",
                                     "toolbar.tool.resize", "toolbar.arrange",
                                     "toolbar.lights", "toolbar.edit", "toolbar.view", "toolbar.snapshot",
                                     "toolbar.help", "toolbar.agent", "toolbar.inspector", "toolbar.settings", "toolbar.about"])
        // A tool that cannot be used says what would let it (NN/g), where the person looks — its tip.
        for tool in controls where tool.id.hasPrefix("toolbar.tool.") && !tool.enabled {
            XCTAssertTrue(tool.help?.hasSuffix(" first") == true, "\(tool.id): \(tool.help ?? "no tip")")
        }
    }
}

/// Nothing reads the screen from inside the app's own press. AppKit performs it inline — a segmented control's click
/// runs an event loop of its own — and a read made in there waits on the lock the press holds. Live, 2026-12-02:
/// select_ui "Legend" while a hint was followed, and the app hung for good (its follow timer fired inside the click).
@MainActor
final class NoReadInsideAnActionTests: XCTestCase {
    @MainActor final class Probe {
        var actingInside: Bool?
        var readInside: UISnapshot?
        weak var presenter: UIHintPresenter?
    }

    private struct Segments: View {
        let probe: Probe
        @State private var side = 0
        var body: some View {
            Picker("Side", selection: Binding(get: { side }, set: { value in
                side = value
                probe.actingInside = AXElementSource.isActing
                probe.readInside = probe.presenter?.snapshot()   // what the follow timer did: hung, before
            })) {
                Text("Left").tag(0)
                Text("Right").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(40)
            .frame(width: 400, height: 200)
            .uiWindowPlace(.main)
        }
    }

    func testAReadFromInsideAPressAnswersAtOnceWithTheLastReading() async throws {
        try await AXReadable.require()
        let probe = Probe()
        let window = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 400, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Segments(probe: probe))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let presenter = UIHintPresenter(store: UIHintStore(),
                                        source: AXElementSource(screenName: { _, _, _ in "segments" }),
                                        screenSignature: { "segments" })
        probe.presenter = presenter
        await presenter.ready()
        try await Task.sleep(for: .milliseconds(300))
        let before = presenter.snapshot()
        let right = try XCTUnwrap(before.elements.first { $0.kind == .segment && $0.name == "Right" })

        let (_, selected) = await presenter.select(right)
        XCTAssertTrue(selected)
        XCTAssertEqual(probe.actingInside, true, "the control's action runs inside the press")
        XCTAssertEqual(probe.readInside, before, "answered with the last reading, not read — and not hung")
        XCTAssertFalse(AXElementSource.isActing, "over with the press")
    }
}
