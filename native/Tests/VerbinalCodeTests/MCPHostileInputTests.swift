import XCTest
import Foundation
import TestSupport
@testable import VerbinalCode

/// Adversarial-input hardening for the MCP surface (production-readiness audit, 2026-07-06): an agent's
/// JSON args are untrusted, so numeric coercion and bounded reads must NEVER trap the whole app. Each test
/// dispatches a real `tools/call` frame (or the handler directly) with a hostile value and asserts we get a
/// clean response instead of a crash.
@MainActor
final class MCPHostileInputTests: XCTestCase {

    private func freshModel() -> AppModel {
        let suite = "verbinal.hostile.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let m = AppModel(defaults: UserDefaults(suiteName: suite)!)
        m.repo = RepoModel(root: "/r", files: (0..<5).map { FileEntry(path: "f\($0).ts", loc: 10, bytes: 100) })
        return m
    }

    private func call(_ server: MCPServer, _ name: String, _ args: [String: Any]) throws -> String {
        let params: [String: Any] = ["name": name, "arguments": args]
        let frame = try JSONRPC.request(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": params])
        let result = try JSONRPC.result(server.handle(frame))
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        return content.compactMap { $0["text"] as? String }.joined()
    }

    /// A Double arg that overflows Int over the WIRE (valid JSON, e.g. 1e300) must not trap
    /// `Int.init(Double)`. `list_files` limit is the shortest path; the fix lives in the shared `int()`
    /// helper (NaN/inf aren't valid JSON so can't arrive here — they're covered on the Double? path below).
    func testHugeNumericArgsOverTheWireDoNotCrash() throws {
        let server = MCPServer(tools: VerbinalTools.all(model: freshModel()))
        for bad in [1e300, -1e300] {
            let out = try call(server, "list_files", ["limit": bad])
            // int() rejects the non-representable Double (Int(exactly:) -> nil) -> default limit 200 -> all 5 fixture files.
            XCTAssertEqual(out, "[\"f0.ts\",\"f1.ts\",\"f2.ts\",\"f3.ts\",\"f4.ts\"]",
                           "overflow arg falls back to the default limit, not 0/empty/crash")
        }
        _ = try call(server, "get_structure", ["depth": 1e18])
        _ = try call(server, "find_nodes", ["limit": 1e300])
    }

    /// A plainly negative limit must not trap `prefix(_:)` (its count precondition is >= 0).
    func testNegativeLimitClamps() {
        let a = AppActions(model: freshModel())
        XCTAssertEqual(a.listFiles(-1), "[]", "negative limit -> empty, not a precondition crash")
        XCTAssertEqual(a.listFiles(-999999), "[]")
    }

    /// set_slab_geometry with NaN/inf/huge coordinates must neither trap the Int() confirmation string nor
    /// feed inf into the layout.
    func testSlabGeometryRejectsWildNumbers() {
        let m = freshModel()
        let slabID = m.createSlab(name: "Z")   // raw slab: id
        let a = AppActions(model: m)
        // Huge FINITE inputs clamp EXACTLY to the ±100_000 board bounds — the sanitization contract.
        XCTAssertEqual(a.setSlabGeometry(slabID, 1e300, -1e300, 1e300),
                       "slab \(slabID): centre=(100000,-100000) radius=100000",
                       "huge finite coords clamp to ±100_000, radius to 100_000")
        // Non-finite inputs must not crash, must never surface inf/NaN, and (per san's fallback) preserve
        // the slab's current centre rather than moving it — assert crash-free + inf/NaN-free output.
        for (x, z, r) in [(Double.infinity, 0.0, 5.0), (Double.nan, Double.nan, Double.nan)] {
            let out = a.setSlabGeometry(slabID, x, z, r)
            XCTAssertTrue(out.hasPrefix("slab \(slabID): centre=("), "clean, non-crashing result: \(out)")
            XCTAssertFalse(out.lowercased().contains("inf") || out.lowercased().contains("nan"),
                           "sanitized output carries no inf/NaN: \(out)")
        }
    }

    /// read_file must reject an oversized file BEFORE loading it into RAM (size cap), and confine to the repo.
    func testReadFileSizeCap() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let big = dir.appendingPathComponent("big.txt")
        try Data(count: 500_000).write(to: big)   // > 400 KB cap
        let m = freshModel(); m.repo = RepoModel(root: dir.path, files: [FileEntry(path: "big.txt", loc: 1, bytes: 500_000)])
        let out = AppActions(model: m).readFile("big.txt", nil, nil)
        XCTAssertEqual(out, "could not read big.txt (larger than ~400 KB)", "oversize file rejected before load")
    }
}
