import XCTest
import Foundation
import AppKit
import SwiftUI

// Shared test helpers factored out of the duplicated copies across the suite. Removing duplication
// only — each helper reproduces the exact behaviour of the copies it replaces (the signatures are a
// superset so every call site keeps its own stride / xStart / dir / format).

/// Shell out to git for test setup (init / config / add / commit). stdout+stderr are drained to Pipes
/// so a chatty git can't block waitUntilExit; returns the exit status.
public enum TestGit {
    @discardableResult public static func git(_ args: [String], in dir: String) -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = ["-C", dir] + args
        p.standardOutput = Pipe(); p.standardError = Pipe(); try? p.run(); p.waitUntilExit(); return p.terminationStatus
    }
}

public extension XCTestCase {
    /// A unique defaults suite name that ACTUALLY disappears. `removePersistentDomain` alone clears the
    /// keys but leaves an empty plist behind in ~/Library/Preferences — 1,058 of them had accumulated on
    /// the dev machine from per-test `UserDefaults(suiteName: "x-\(UUID())")` calls. Teardown clears the
    /// domain; the bundle-end sweeper below removes the plists (a per-test file delete loses a race with
    /// cfprefsd, which can flush the emptied domain BACK to disk after the delete).
    func ephemeralDefaultsSuite(_ label: String) -> String {
        let name = EphemeralDefaults.suiteName(label)
        addTeardownBlock {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        return name
    }

    /// The common case: a throwaway UserDefaults in its own self-cleaning suite (see above).
    func ephemeralDefaults(_ label: String) -> UserDefaults {
        UserDefaults(suiteName: ephemeralDefaultsSuite(label))!
    }
}

/// Throwaway defaults for code that isn't an XCTestCase (a test rig's stored property): same `VerbinalTest.*` suite
/// name, so the bundle-end sweep removes its plist like every other.
public enum EphemeralDefaults {
    public static func suiteName(_ label: String) -> String {
        EphemeralDefaultsSweeper.registerOnce()
        return "VerbinalTest.\(label).\(UUID().uuidString)"
    }
    public static func make(_ label: String) -> UserDefaults { UserDefaults(suiteName: suiteName(label))! }
}

/// Deletes every residual `VerbinalTest.*` plist when the test bundle finishes — including stragglers
/// from PREVIOUS runs (the shared recognizable prefix makes each run sweep the last run's tail), so the
/// litter converges to ~zero instead of growing by a few files per run forever.
final class EphemeralDefaultsSweeper: NSObject, XCTestObservation {
    private static let shared = EphemeralDefaultsSweeper()
    private static var registered = false
    static func registerOnce() {
        guard !registered else { return }
        registered = true
        XCTestObservationCenter.shared.addTestObserver(shared)
    }
    func testBundleDidFinish(_ testBundle: Bundle) {
        let prefs = ("~/Library/Preferences" as NSString).expandingTildeInPath
        for f in (try? FileManager.default.contentsOfDirectory(atPath: prefs)) ?? []
        where f.hasPrefix("VerbinalTest.") && f.hasSuffix(".plist") {
            try? FileManager.default.removeItem(atPath: prefs + "/" + f)
        }
    }
}

/// A fresh, unique temp directory under NSTemporaryDirectory(), created on disk. Caller deletes it.
public enum TempDir {
    public static func make(_ prefix: String) throws -> String {
        let dir = NSTemporaryDirectory() + prefix + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// Host a SwiftUI view offscreen the way the app's dark chrome does and rasterize it — the shared
/// scaffold behind every panel/hero snapshot test (it was copy-pasted 4× before). Two details are
/// load-bearing and easy to forget: the window needs `darkAqua` (SwiftUI's `preferredColorScheme`
/// alone leaves AppKit-vended colors light) and the view needs the opaque chrome backdrop (SwiftUI
/// chrome is transparent, which rasterizes white-on-white).
public enum SnapshotHost {
    /// Render `view` at `size`. `readyWhen` (with `timeout`) spins the runloop until an async
    /// pipeline lands (e.g. a detached highlight publishing diagnostics); `settle` is the final
    /// layout/paint grace. nil when the host can't vend a backing bitmap (headless CI).
    @MainActor
    public static func render<V: View>(_ view: V, size: NSSize,
                                       settle: TimeInterval = 0.4,
                                       readyWhen: (() -> Bool)? = nil,
                                       timeout: TimeInterval = 5) -> NSBitmapImageRep? {
        let host = NSHostingView(rootView: view
            .frame(width: size.width, height: size.height)
            .background(Color(red: 0.11, green: 0.12, blue: 0.14))
            .preferredColorScheme(.dark))
        host.frame = NSRect(origin: .zero, size: size)
        host.wantsLayer = true
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        if let readyWhen {
            let deadline = Date(timeIntervalSinceNow: timeout)
            while !readyWhen(), Date() < deadline {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            }
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: settle))
        host.displayIfNeeded()
        return EditorRender.offscreenRep(for: host)
    }

    /// Render + write a PNG for eyeballing (skipping silently when there's no bitmap or no PNG rep).
    /// Returns the rep so callers can still assert on pixels.
    @discardableResult @MainActor
    public static func renderPNG<V: View>(_ view: V, size: NSSize, to path: String,
                                          settle: TimeInterval = 0.4,
                                          readyWhen: (() -> Bool)? = nil,
                                          timeout: TimeInterval = 5) -> NSBitmapImageRep? {
        guard let rep = render(view, size: size, settle: settle, readyWhen: readyWhen, timeout: timeout)
        else { return nil }
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
            print("[snapshot] wrote \(path) px=\(rep.pixelsWide)x\(rep.pixelsHigh)")
        }
        return rep
    }
}

/// Offscreen-render helpers shared by the editor render/layer/gutter tests.
public enum EditorRender {
    /// The single offscreen-render probe the editor tests share: ask the view for a caching bitmap over
    /// `rect` (defaults to the view's whole `bounds`) and rasterize the view into it via `cacheDisplay` —
    /// the path the screen's compositing uses. Returns nil when the platform can't vend a backing bitmap
    /// (a headless CI host), which the caller turns into an `XCTSkip` for the PIXEL assertion only — the
    /// structural assertions in each test run regardless. Re-introduces the helper the earlier dedup
    /// removed, now in the form the call sites actually use.
    public static func offscreenRep(for view: NSView, in rect: NSRect? = nil) -> NSBitmapImageRep? {
        let r = rect ?? view.bounds
        guard r.width > 1, r.height > 1, let rep = view.bitmapImageRepForCachingDisplay(in: r) else { return nil }
        view.cacheDisplay(in: r, to: rep)
        return rep
    }

    /// Count pixels brighter than mid-gray (glyphs on the dark editor background) in an already-rendered
    /// bitmap. `step` subsamples both axes; `xStart` skips the gutter column. Luminance: Rec. 601.
    public static func lightPixels(_ rep: NSBitmapImageRep, stride step: Int = 2, xStart: Int = 0) -> Int {
        var light = 0
        for x in Swift.stride(from: xStart, to: rep.pixelsWide, by: step) {
            for y in Swift.stride(from: 0, to: rep.pixelsHigh, by: step) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.5 { light += 1 }
            }
        }
        return light
    }
}

/// JSON-RPC framing helpers shared by the MCP tests.
public enum JSONRPC {
    public static func request(_ obj: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: obj) }

    public static func response(_ data: Data?) throws -> [String: Any]? {
        guard let data else { return nil }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// The `result` object of a successful response (XCTUnwraps the data, the JSON, and `result`).
    public static func result(_ data: Data?) throws -> [String: Any] {
        let obj = try XCTUnwrap(try response(data))
        return try XCTUnwrap(obj["result"] as? [String: Any])
    }
}
