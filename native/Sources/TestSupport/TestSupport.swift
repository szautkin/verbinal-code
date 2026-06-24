import XCTest
import Foundation
import AppKit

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

/// A fresh, unique temp directory under NSTemporaryDirectory(), created on disk. Caller deletes it.
public enum TempDir {
    public static func make(_ prefix: String) throws -> String {
        let dir = NSTemporaryDirectory() + prefix + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// Offscreen-render helpers shared by the editor render/layer/gutter tests.
public enum EditorRender {
    /// True if the platform can produce an offscreen bitmap (false on headless CI) — the probe behind
    /// each test's `-1`/XCTSkipIf headless guard.
    @MainActor public static func canRenderOffscreen() -> Bool {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 4, height: 4))
        return v.bitmapImageRepForCachingDisplay(in: v.bounds) != nil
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
