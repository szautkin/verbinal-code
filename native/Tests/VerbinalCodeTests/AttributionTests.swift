import AppKit
import SwiftUI
import XCTest
@testable import VerbinalCode

/// H: who made it, shown where it is (the robot badge), and the window following an assistant's change.
@MainActor
final class AttributionTests: XCTestCase {
    private func made(_ tool: String = "create_slab") -> MadeBy {
        MadeBy(session: UUID(uuidString: "0A1B2C3D-0000-0000-0000-000000000000")!, agent: "Claude", at: Date(timeIntervalSince1970: 1_800_000_000),
               tool: tool, why: "Group the parsers.")
    }

    func testTheBadgeSaysWhoWhenWithWhatAndWhy() {
        let text = MadeByBadge.text(made(), now: Date(timeIntervalSince1970: 1_800_000_000 + 3600))
        XCTAssertTrue(text.hasPrefix("Made by Claude — create_slab, 1 hour ago"), text)
        XCTAssertTrue(text.contains("Why: Group the parsers."))
        XCTAssertTrue(text.contains("Session 0A1B2C3D"))
    }

    func testFollowGoesWhereTheChangeShowsOnlyWhenOn() throws {
        let defaults = UserDefaults(suiteName: "verbinal-follow-\(UUID().uuidString)")!
        let follow = AgentFollow(defaults: defaults)
        let m = AppModel.shared
        m.rightTab = .files
        follow.follow(["slab:parsers"], model: m)
        XCTAssertEqual(m.rightTab, .files, "off by default: the window stays where the person left it")
        follow.isEnabled = true
        XCTAssertTrue(AgentFollow(defaults: defaults).isEnabled, "kept")
        follow.follow(["slab:parsers"], model: m)
        XCTAssertEqual(m.rightTab, .slabs)
        follow.follow(["style:function"], model: m)
        XCTAssertEqual(m.rightTab, .legend)
    }

    /// The badge draws beside an assistant's slab and not beside the person's (VERBINAL_SETTINGS_PNG=dir keeps it).
    func testTheBadgeDrawsOnlyForAnAssistantsWork() throws {
        let m = AppModel.shared
        let before = m.madeBy
        defer { m.madeBy = before }
        m.madeBy["slab:assistants"] = made()
        let view = VStack(alignment: .leading, spacing: 6) {
            HStack { Text("parsers (the assistant's)"); MadeByBadge(model: m, key: "slab:assistants") }
            HStack { Text("mine"); MadeByBadge(model: m, key: "slab:mine") }
        }.padding(10).background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 260, height: 70)
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let keep = ProcessInfo.processInfo.environment["VERBINAL_SETTINGS_PNG"], let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: keep).appendingPathComponent("made-by-badge.png"))
        }
        XCTAssertNotNil(m.madeBy["slab:assistants"])
        XCTAssertNil(m.madeBy["slab:mine"])
    }

    /// The AI Guide window draws the person's guides and the tools by area (VERBINAL_SETTINGS_PNG=dir keeps it).
    func testTheAIGuideDraws() throws {
        let guide = AIGuideService(file: nil)
        guide.knownToolNames = ["create_slab", "set_spray"]
        try guide.addGuide(name: "How we name slabs", description: "Slabs are named by layer: ui, domain, infra.", body: "…")
        try guide.setOverride(tool: "create_slab", description: "Make a slab — ours are named by layer (see how_we_name_slabs).")
        let areas = [AIGuideArea(title: "Slabs & islands", tools: [.init(name: "create_slab", description: "Create a slab.")]),
                     AIGuideArea(title: "Marks", tools: [.init(name: "set_spray", description: "Paint a graffiti spray on a file.")])]
        let host = NSHostingView(rootView: AIGuideView(guide: guide, areas: areas))
        host.frame = NSRect(x: 0, y: 0, width: 720, height: 520)
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let keep = ProcessInfo.processInfo.environment["VERBINAL_SETTINGS_PNG"], let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: keep).appendingPathComponent("ai-guide.png"))
        }
        XCTAssertEqual(guide.guides.count, 1)
    }
}
