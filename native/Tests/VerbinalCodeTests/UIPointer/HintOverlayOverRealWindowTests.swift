import AppKit
import SwiftUI
import XCTest
@testable import VerbinalCode

/// D, the half of the pointer that needs no accessibility service: hints drawn over a real Verbinal Code window — the
/// overlay panel attached as the window's child, a ring round the element, a bubble with the words beside it, the rest
/// dimmed. (Finding elements by reading the windows is UIHintPresenterTests, which need an unlocked screen.)
/// VERBINAL_SETTINGS_PNG=dir keeps the composite.
@MainActor
final class HintOverlayOverRealWindowTests: XCTestCase {
    func testAHintIsDrawnOverTheSettingsWindow() throws {
        _ = NSApplication.shared   // the overlay finds its window through NSApp
        SettingsWindowController.shared.show(.agent)
        defer { SettingsWindowController.shared.close() }
        let window = try XCTUnwrap(NSApp.windows.first { $0.identifier?.rawValue == PointableID.Window.settings.identifier })
        let size = try XCTUnwrap(window.contentView?.bounds.size)
        // Where Settings ▸ AI Agent's switch sits, in the window's top-left points (the presenter gets this from the
        // accessibility read; here it is given).
        let target = CGRect(x: 40, y: 92, width: size.width - 80, height: 26)
        let hint = UIHint(id: "settings.agent.allow", set: "s1", style: .bubble, title: "AI agents",
                          text: "Turn this on to let assistants connect — each asks you for a session first.", number: nil,
                          frame: target, kind: .toggle, screen: "settings.agent", window: window.windowNumber)
        let scene = UIHintScene.build(hints: [hint], sets: ["s1": UIHintSet(id: "s1", numbered: false, dim: true, seconds: nil)],
                                      size: window.frame.size, controls: [], images: [], previous: [:], measure: UIHintMeasure())
        XCTAssertEqual(scene.rings.map(\.id), ["settings.agent.allow"])
        XCTAssertEqual(scene.bubbles.map(\.id), ["settings.agent.allow"], "the words go in a bubble beside it")
        XCTAssertTrue(scene.dim)
        let bubble = try XCTUnwrap(scene.bubbles.first)
        XCTAssertFalse(bubble.frame.intersects(target), "the bubble never covers what it points at")
        XCTAssertTrue(CGRect(origin: .zero, size: window.frame.size).contains(bubble.frame), "and stays in the window")

        var closed: [String] = []
        let overlay = UIHintOverlay(actions: UIHintActions(close: { closed.append($0) }, closeAll: { _ in }, hover: { _ in }))
        overlay.render([window.windowNumber: scene])
        defer { overlay.removeAll() }
        let panel = try XCTUnwrap(window.childWindows?.first { $0.identifier?.rawValue == PointableID.Window.hints.identifier },
                                  "the overlay is the window's child, so it moves with it")
        XCTAssertEqual(panel.frame, window.frame)
        XCTAssertTrue(panel.ignoresMouseEvents, "clicks go through to the app, except on a bubble")
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        // Draw the window, then the overlay over it — what the person sees.
        let base = try XCTUnwrap(window.contentView), top = try XCTUnwrap(panel.contentView)
        let baseRep = try XCTUnwrap(base.bitmapImageRepForCachingDisplay(in: base.bounds))
        base.cacheDisplay(in: base.bounds, to: baseRep)
        let topRep = try XCTUnwrap(top.bitmapImageRepForCachingDisplay(in: top.bounds))
        top.cacheDisplay(in: top.bounds, to: topRep)
        // The overlay draws: something opaque at the ring's edge and inside the bubble, where the window alone does not.
        let scale = CGFloat(topRep.pixelsWide) / top.bounds.width
        func alpha(_ p: CGPoint) -> CGFloat { topRep.colorAt(x: Int(p.x * scale), y: Int(p.y * scale))?.alphaComponent ?? 0 }
        let ring = try XCTUnwrap(scene.rings.first).frame
        // The stroke sits on the ring's edge (outset from the element): the most opaque point in a small box round each
        // edge's middle.
        func strongest(near p: CGPoint) -> CGFloat {
            var best: CGFloat = 0
            for dx in stride(from: -6, through: 6, by: 1) { for dy in stride(from: -6, through: 6, by: 1) {
                best = max(best, alpha(CGPoint(x: p.x + CGFloat(dx), y: p.y + CGFloat(dy))))
            } }
            return best
        }
        for edge in [CGPoint(x: ring.minX, y: ring.midY), CGPoint(x: ring.maxX, y: ring.midY), CGPoint(x: ring.midX, y: ring.minY)] {
            XCTAssertGreaterThan(strongest(near: edge), 0.5, "the ring is drawn round the element at \(edge)")
        }
        XCTAssertGreaterThan(alpha(CGPoint(x: bubble.frame.midX, y: bubble.frame.midY)), 0.5, "the bubble is drawn")
        XCTAssertGreaterThan(alpha(CGPoint(x: 4, y: size.height - 4)), 0.05, "the rest of the window is dimmed")

        if let keep = ProcessInfo.processInfo.environment["VERBINAL_SETTINGS_PNG"] {
            let image = NSImage(size: top.bounds.size)
            image.lockFocus()
            let offset = top.bounds.height - base.bounds.height   // the panel covers the title bar too
            NSImage(cgImage: baseRep.cgImage!, size: base.bounds.size).draw(in: CGRect(x: 0, y: 0, width: base.bounds.width, height: base.bounds.height))
            NSImage(cgImage: topRep.cgImage!, size: top.bounds.size).draw(in: CGRect(x: 0, y: 0, width: top.bounds.width, height: top.bounds.height))
            _ = offset
            image.unlockFocus()
            if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try png.write(to: URL(fileURLWithPath: keep).appendingPathComponent("hint-over-settings.png"))
            }
        }
        XCTAssertTrue(closed.isEmpty)
    }
}
