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
