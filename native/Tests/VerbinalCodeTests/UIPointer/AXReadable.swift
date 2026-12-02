// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import AppKit
import SwiftUI
import ApplicationServices
import XCTest
@testable import VerbinalCode

/// The tests that read the app's windows as an assistant does need macOS's
/// accessibility service to answer for this process. When it does not — it
/// hands back the application for every window, as while the screen is
/// locked, or on a runner with no screen session — they are skipped, saying why,
/// rather than failing for a reason that is not the code's.
@MainActor
enum AXReadable {
    private static var launched = false

    static func require() async throws {
        // `swift test` runs in the xctest tool, whose application never finished launching: until it has, the
        // accessibility service answers kAXErrorNotImplemented for its windows (seen 2026-12-02, screen unlocked).
        // Verbinal's tests run hosted in its app; here the tool finishes launching once, with no Dock icon.
        if !launched {
            launched = true
            NSApplication.shared.setActivationPolicy(.accessory)
            NSApp.finishLaunching()
        }
        let probe = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 200, height: 120),
                             styleMask: [.titled], backing: .buffered, defer: false)
        probe.isReleasedWhenClosed = false
        probe.contentView = NSHostingView(rootView: Text("probe"))
        probe.orderFrontRegardless()
        defer { probe.close() }
        try await Task.sleep(for: .milliseconds(150))
        if !AXElementSource.readable || !Self.probeAnswers() {
            throw XCTSkip("the accessibility service is not answering for this process's windows (is the screen locked?)")
        }
    }

    /// Whether the probe window itself reads back with a frame: on a locked screen the service lists no window at all,
    /// which `readable` (looking for stand-ins) cannot tell from a readable one.
    private static func probeAnswers() -> Bool {
        let app = AXUIElementCreateApplication(getpid())
        var windows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success,
              let list = windows as? [AXUIElement] else { return false }
        return list.contains { window in
            var size: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success, let size else { return false }
            var s = CGSize.zero
            return AXValueGetValue(size as! AXValue, .cgSize, &s) && s.width > 0
        }
    }
}
