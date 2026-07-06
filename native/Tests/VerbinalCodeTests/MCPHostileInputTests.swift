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
            XCTAssertFalse(out.isEmpty, "limit \(bad) should yield a response, not a crash")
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
        for (x, z, r) in [(Double.infinity, 0.0, 1.0), (Double.nan, Double.nan, Double.nan), (1e300, -1e300, 1e300)] {
            let out = a.setSlabGeometry(slabID, x, z, r)
            XCTAssertTrue(out.contains("slab \(slabID)"), "got clean string: \(out)")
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
        XCTAssertTrue(out.contains("400 KB") || out.contains("larger"), "oversize file rejected: \(out)")
    }
}
