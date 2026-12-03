import XCTest
import AppKit
import SwiftUI
@testable import VerbinalCode

/// Settings is Verbinal's window: the same four tabs, names and icons, in order — and each tab draws.
@MainActor
final class SettingsWindowTests: XCTestCase {

    func testTheTabsAreVerbinalsInOrder() {
        XCTAssertEqual(SettingsSection.allCases.map(\.title), ["General", "AI Agent", "MCP Clients", "About"])
        for section in SettingsSection.allCases { XCTAssertNotNil(section.image, "\(section.title) has its icon") }
    }

    /// Each tab renders something (not a blank pane). Set VERBINAL_SETTINGS_PNG=dir to keep the images for a look.
    func testEveryTabDraws() throws {
        let keep = ProcessInfo.processInfo.environment["VERBINAL_SETTINGS_PNG"]
        for section in SettingsSection.allCases {
            let host = NSHostingView(rootView: section.view)
            host.frame = NSRect(x: 0, y: 0, width: 600, height: 580)
            host.appearance = NSAppearance(named: .darkAqua)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            var distinct = Set<UInt32>()
            for y in stride(from: 0, to: rep.pixelsHigh, by: 7) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 7) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    distinct.insert(UInt32(c.redComponent * 255) << 16 | UInt32(c.greenComponent * 255) << 8 | UInt32(c.blueComponent * 255))
                }
            }
            XCTAssertGreaterThan(distinct.count, 8, "\(section.title) drew a blank pane")
            if let keep, let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: keep).appendingPathComponent("settings-\(section.rawValue).png"))
            }
        }
    }
}

/// The real windows are as large as what they hold. Drawing a view into a frame of a chosen size (as the tests above
/// do) never shows it: live, 2026-12-02, Settings opened 500 pt wide around 600-pt tabs, cutting every tab's text at
/// both edges, and Pending Changes opened 128 pt tall, hiding every change and its Apply and Reject.
@MainActor
final class DialogSizeTests: XCTestCase {
    func testSettingsIsAsWideAsEachTab() throws {
        let settings = SettingsWindowController.shared
        defer { settings.close() }
        for section in SettingsSection.allCases {
            settings.show(section)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))   // the tab controller animates the window to the tab
            let window = try XCTUnwrap(NSApp.windows.first { $0.identifier?.rawValue == PointableID.Window.settings.identifier && $0.isVisible })
            XCTAssertGreaterThanOrEqual(window.contentLayoutRect.width, 600, "\(section.title): the window cuts the tab's edges")
            XCTAssertGreaterThanOrEqual(window.contentLayoutRect.height, 480, section.title)
        }
    }

    func testPendingChangesOpensTallEnoughToShowItsChanges() async throws {
        let queue = ProposalQueue()
        let window = PendingChangesWindow(queue: queue)
        for (tool, why) in [("apply_edit", "Fix the rounding bug the failing test points at, which drops a cent on every split payment."),
                            ("delete_group", "The group is empty since the adapters moved to their own island.")] {
            let p = ProposalQueue.Proposal(id: UUID(), session: UUID(), agent: "Claude", client: "claude-ai 0.1.0", tool: tool,
                                           kind: tool == "apply_edit" ? .overwriteCode : .removeNotesMarks,
                                           summary: ProposalQueue.summary(tool, ["path": "Sources/Payments/Ledger.swift"]), why: why, at: Date())
            Task { _ = await queue.propose(p, wait: .seconds(30)) { nil } }
        }
        while queue.pending.count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        try await Task.sleep(for: .milliseconds(400))
        let shown = try XCTUnwrap(NSApp.windows.first { $0.title == "Pending Changes" && $0.isVisible })
        let needs = try XCTUnwrap(shown.contentViewController?.view.fittingSize)
        XCTAssertGreaterThan(shown.contentLayoutRect.height, 280, "two changes and their buttons fit, not just the heading")
        XCTAssertGreaterThanOrEqual(shown.contentLayoutRect.height + 1, needs.height, "the window holds all it shows")
        for p in queue.pending { queue.reject(p.id) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(shown.isVisible, "it goes when nothing waits")
        _ = window
    }
}

/// The Session Logs window draws a session's log (VERBINAL_SETTINGS_PNG=dir keeps the image).
@MainActor
final class SessionLogsViewTests: XCTestCase {
    func testTheLogBrowserDrawsASession() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory() + "verbinal-logview-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = SessionLogStore(directory: dir)
        let approvals = SessionApprovals(file: nil, defaults: UserDefaults(suiteName: "logview-\(UUID().uuidString)")!)
        let request = SessionApprovals.Request(id: UUID(), client: "claude-ai 0.1.0", mcpVersion: "2025-06-18", agent: "Claude",
                                               model: "opus", purpose: "Tidy the layout of the payments islands.", askedAt: Date())
        store.started(.init(request: request, instructions: "Only read; ask before any change.", allowedAt: Date()))
        store.call(request.id, tool: "get_current_view", failed: nil, seconds: 0.004)
        store.call(request.id, tool: "select_node", failed: nil, seconds: 0.012)
        store.call(request.id, tool: "read_file", failed: "no such file: Sources/Payments/Ledger.swift", seconds: 0.002)
        store.app(request.id, "The assistant's connection closed.")

        let host = NSHostingView(rootView: SessionLogsView(store: store, approvals: approvals, selection: request.id)
            .frame(width: 960, height: 600))
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 600)
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let keep = ProcessInfo.processInfo.environment["VERBINAL_SETTINGS_PNG"], let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: keep).appendingPathComponent("session-logs.png"))
        }
        XCTAssertEqual(store.list().count, 1)
    }
}

/// B: Pending Changes and the permissions section draw (VERBINAL_SETTINGS_PNG=dir keeps the images).
@MainActor
final class PendingChangesViewTests: XCTestCase {
    private func render<V: View>(_ view: V, _ size: NSSize, _ name: String) throws {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let keep = ProcessInfo.processInfo.environment["VERBINAL_SETTINGS_PNG"], let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: keep).appendingPathComponent(name))
        }
    }

    func testPendingChangesAndPermissionsDraw() async throws {
        let queue = ProposalQueue()
        let session = UUID()
        for (tool, cls, args, why) in [
            ("apply_edit", ChangeKind.overwriteCode, ["path": "Sources/Payments/Ledger.swift", "content": String(repeating: "x", count: 2400)] as [String: Any], "Fix the rounding bug the failing test points at."),
            ("delete_group", ChangeKind.removeNotesMarks, ["group": "legacy-adapters"], "The group is empty since the adapters moved to their own island."),
        ] {
            let p = ProposalQueue.Proposal(id: UUID(), session: session, agent: "Claude", client: "claude-ai 0.1.0", tool: tool,
                                           kind: cls, summary: ProposalQueue.summary(tool, args), why: why, at: Date())
            Task { _ = await queue.propose(p, wait: .seconds(30)) { nil } }
        }
        while queue.pending.count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        try render(PendingChangesView(queue: queue), NSSize(width: 560, height: 420), "pending-changes.png")
        let perms = ChangePermissions(defaults: UserDefaults(suiteName: "perm-render-\(UUID().uuidString)")!)
        try render(Form { ChangePermissionsSection(permissions: perms) }.formStyle(.grouped), NSSize(width: 600, height: 900), "permissions.png")
        XCTAssertEqual(queue.pending.count, 2)
        for p in queue.pending { queue.reject(p.id) }
    }
}

/// Verbinal's toolbar robot: the red count badge, and the AI Agent popover (VERBINAL_SETTINGS_PNG=dir keeps them).
@MainActor
final class AgentToolbarTests: XCTestCase {
    func testTheRobotBadgeAndPopoverDraw() async throws {
        let queue = ProposalQueue()
        for (tool, cls, why) in [("rename_symbol", ChangeKind.editCode, "Clearer name across the module."),
                                 ("reset_layout", ChangeKind.everythingAtOnce, "Start the arrangement over.")] {
            let p = ProposalQueue.Proposal(id: UUID(), session: UUID(), agent: "Claude", client: "claude-ai 0.1.0", tool: tool, kind: cls,
                                           summary: ProposalQueue.summary(tool, ["name": "x"]), why: why, at: Date())
            Task { _ = await queue.propose(p, wait: .seconds(30)) { nil } }
        }
        while queue.pending.count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        for (view, size, name) in [(AnyView(AgentToolbarButton(queue: queue).padding(14)), NSSize(width: 80, height: 50), "robot-badge.png"),
                                   (AnyView(AgentPopover(queue: queue, model: .shared)), NSSize(width: 420, height: 380), "robot-popover.png")] {
            let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
            host.frame = NSRect(origin: .zero, size: size)
            host.appearance = NSAppearance(named: .darkAqua)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 400_000_000)
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            if let keep = ProcessInfo.processInfo.environment["VERBINAL_SETTINGS_PNG"], let png = rep.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: keep).appendingPathComponent(name))
            }
        }
        for p in queue.pending { queue.reject(p.id) }
    }
}

/// The drawn robot (where there is no asset catalog) is Verbinal's glyph — kept for a side-by-side look.
@MainActor
final class RobotGlyphTests: XCTestCase {
    func testTheGlyphDraws() throws {
        let image = NSImage(size: NSSize(width: 180, height: 180), flipped: true) { r in
            NSColor.white.setFill(); r.fill()
            let ctx = NSGraphicsContext.current!.cgContext
            ctx.addPath(RobotGlyph().path(in: r.insetBy(dx: 20, dy: 20)).cgPath)
            ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath(using: .evenOdd)
            return true
        }
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        var dark = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 4) { for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
            if (rep.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.5 { dark += 1 } } }
        XCTAssertGreaterThan(dark, 50, "the robot is drawn")
        if let keep = ProcessInfo.processInfo.environment["VERBINAL_SETTINGS_PNG"], let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: keep).appendingPathComponent("robot-glyph.png"))
        }
        XCTAssertNotNil(AgentIcon.nsImage)
    }
}

/// K-b: Settings ▸ AI Agent's Activity History, Recent Activity and Diagnostics' audit row.
@MainActor
final class ActivitySectionsTests: XCTestCase {
    /// Activity History, Recent Activity and the audit row draw their entries (VERBINAL_SETTINGS_PNG=dir keeps the image).
    func testActivitySectionsDraw() throws {
        let history = AgentActivityHistory(file: nil), audit = AgentAudit()
        let session = UUID()
        history.append(AgentActivityEntry(at: Date().addingTimeInterval(-3600), session: session, agent: "Claude", tool: "set_spray",
                                          kind: .notesMarks, summary: "set_spray — path: Sources/App.swift · text: TODO", outcome: .applied))
        history.append(AgentActivityEntry(at: Date().addingTimeInterval(-60), session: session, agent: "Claude", tool: "apply_edit",
                                          kind: .overwriteCode, summary: "apply_edit — path: Sources/Model.swift", outcome: .rejected))
        for (tool, outcome, ms) in [("get_repo_summary", "done", 12), ("apply_edit", "held", 4), ("set_spray", "done", 3)] {
            audit.record(AuditEntry(call: UUID(), at: Date(), session: session, origin: "claude-ai", tool: tool, toolClass: "read",
                                    outcome: outcome, ms: ms, hash: AuditEntry.hash(["tool": tool])))
        }
        let view = Form {
            ActivityHistorySection(history: history)
            RecentActivitySection(audit: audit)
            Section("Diagnostics") { AuditStreamRow() }
        }.formStyle(.grouped)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 620)
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let keep = ProcessInfo.processInfo.environment["VERBINAL_SETTINGS_PNG"], let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: keep).appendingPathComponent("settings-activity.png"))
        }
        XCTAssertEqual(history.entries.count, 2)
    }
}
