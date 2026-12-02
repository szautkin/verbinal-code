import AppKit
import SwiftUI
import XCTest
@testable import VerbinalCode

/// I2 — another copy of the app running here; I3 — the setup wizard.
@MainActor
final class SetupAndCopiesTests: XCTestCase {
    func testOtherCopiesAreTheAppsOwnOthersOldestFirst() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let running: [OtherCopies.Running] = [
            .init(pid: 10, launched: t0, path: "/me", bundleID: nil, executable: "VerbinalCode", regular: true),          // me
            .init(pid: 11, launched: t0.addingTimeInterval(60), path: "/Applications/Verbinal Code.app", bundleID: OtherCopies.bundleID,
                  executable: "Verbinal Code", regular: true),
            .init(pid: 12, launched: t0.addingTimeInterval(-60), path: "/dev/.build/debug/VerbinalCode", bundleID: nil,
                  executable: "VerbinalCode", regular: true),
            .init(pid: 13, launched: t0, path: "/bridge", bundleID: nil, executable: "VerbinalCode", regular: false),       // a bridge
            .init(pid: 14, launched: t0, path: "/Applications/Verbinal.app", bundleID: "com.codebg.Verbinal",
                  executable: "Verbinal", regular: true),                                                                   // another app
        ]
        let others = OtherCopies.others(running, me: 10)
        XCTAssertEqual(others?.map(\.pid), [12, 11], "oldest first; never me, a bridge, or another app")
        XCTAssertTrue(OtherCopies.warning(others!).contains("(and 1 more)"))
        XCTAssertTrue(OtherCopies.warning(others!).contains("/dev/.build/debug/VerbinalCode"))
        XCTAssertNil(OtherCopies.others([running[0], running[3]], me: 10), "none: nil")
        let unknownStart = OtherCopies.others([.init(pid: 20, launched: nil, path: "/x/VerbinalCode", bundleID: nil, executable: "VerbinalCode", regular: true)], me: 10)!
        XCTAssertNil(unknownStart[0].since)
        XCTAssertFalse(OtherCopies.warning(unknownStart).contains("since"), "no made-up start time")
    }

    /// Each step of the wizard draws (VERBINAL_SETTINGS_PNG=dir keeps them).
    func testTheWizardsStepsDraw() throws {
        let host = NSHostingView(rootView: AgentSetupWizard(model: .shared))
        host.frame = NSRect(x: 0, y: 0, width: 580, height: 560)
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let keep = ProcessInfo.processInfo.environment["VERBINAL_SETTINGS_PNG"], let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: keep).appendingPathComponent("setup-wizard.png"))
        }
        var distinct = Set<UInt32>()
        for y in stride(from: 0, to: rep.pixelsHigh, by: 9) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 9) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                distinct.insert(UInt32(c.redComponent * 255) << 16 | UInt32(c.greenComponent * 255) << 8 | UInt32(c.blueComponent * 255))
            }
        }
        XCTAssertGreaterThan(distinct.count, 8, "the wizard drew")
    }
}
