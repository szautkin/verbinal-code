import XCTest
import TestSupport
@testable import VerbinalCode

/// The certification review's hardening pins: NaN/inf can never enter through MCP numeric args or
/// leave UserDefaults into render state; search I/O is byte-budgeted; the retained line cache is
/// memory-capped with a correct re-read fallback.
@MainActor
final class RobustnessHardeningTests: XCTestCase {

    /// `Double("nan")`/`"inf"` PARSE in Swift — one such value through a lighting tool used to
    /// persist NaN into @Persisted floats (a black board that survives restart). The dbl() gate
    /// refuses at the door, for every numeric-arg tool at once.
    func testMCPNumericIngressRejectsNonFinite() {
        let m = AppModel.shared
        let saved = m.keyIntensity
        defer { m.setKeyIntensity(saved) }
        let server = MCPServer(tools: VerbinalTools.all(model: m))
        func call(_ value: Any) -> Data? {
            server.handle(try! JSONRPC.request([
                "jsonrpc": "2.0", "id": 9, "method": "tools/call",
                "params": ["name": "set_light_param",
                           "arguments": ["param": "key", "value": value] as [String: Any]],
            ]))
        }
        _ = call("nan")
        XCTAssertTrue(m.keyIntensity.isFinite, "a \"nan\" string must never reach the lighting state")
        _ = call("inf")
        XCTAssertTrue(m.keyIntensity.isFinite)
        XCTAssertEqual(m.keyIntensity, saved, "rejected values change nothing")
        _ = call(2.5)
        XCTAssertEqual(m.keyIntensity, 2.5, "finite values still flow")
    }

    /// Read-side sanitization: garbage in UserDefaults (a String, a NaN) yields the CODED default,
    /// never 0 (keyIntensity 0 = a near-black board with no visible cause) and never NaN.
    func testPersistedFloatSurvivesCorruptedDefaults() {
        let d = ephemeralDefaults("nan-defaults")
        d.set("garbage", forKey: "VerbinalKeyI")
        let m1 = AppModel(defaults: d)
        XCTAssertEqual(m1.keyIntensity, 3.4, accuracy: 0.001, "a String falls back to the coded default, not 0")
        d.set(Float.nan, forKey: "VerbinalKeyI")
        let m2 = AppModel(defaults: d)
        XCTAssertTrue(m2.keyIntensity.isFinite, "a persisted NaN must never reach the uniforms")
        XCTAssertEqual(m2.keyIntensity, 3.4, accuracy: 0.001)
    }

    /// The scan budget bounds I/O, not just results: a no-match query stops at maxScanBytes and
    /// says `truncated` instead of reading the whole repo.
    func testProjectSearchByteBudget() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("budget-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var paths: [String] = []
        for i in 0..<6 {
            let name = "f\(i).txt"
            try String(repeating: "a", count: 10_000).write(to: dir.appendingPathComponent(name),
                                                            atomically: true, encoding: .utf8)
            paths.append(name)
        }
        let r = ProjectSearch.run(root: dir.path, paths: paths, query: "zz-not-here", maxScanBytes: 25_000)
        XCTAssertTrue(r.truncated, "the byte budget stops the scan and admits it")
        XCTAssertEqual(r.totalHits, 0)
        let full = ProjectSearch.run(root: dir.path, paths: paths, query: "zz-not-here")
        XCTAssertFalse(full.truncated, "within budget → full scan, honest result")
    }

    /// The retained line cache drops huge files (memory cap); the incremental full-rebuild path
    /// re-reads misses from disk so no call edges are lost.
    func testContentsCacheCapAndIncrementalFallback() {
        let small = ["let a = 1"]
        let big = [String(repeating: "x", count: 600_000)]
        let trimmed = AppModel.trimmedContentsCache(["small.swift": small, "big.swift": big])
        XCTAssertNotNil(trimmed["small.swift"])
        XCTAssertNil(trimmed["big.swift"], "above ~512KB isn't retained")

        // A full rebuild (function identities changed) with a cache MISS must consult readLines.
        var reReads: [String] = []
        let base = IncrementalAnalysis.Result(
            functionsByFile: ["missing.py": [fnSymbol("gone_fn", path: "missing.py", lines: 1...2)]],
            importsByFile: [:], contentsByFile: [:],   // cache miss for missing.py
            callEdges: [], externalRefs: [])
        _ = IncrementalAnalysis.apply(touched: ["new.py"], removed: [], base: base) { rel in
            reReads.append(rel)
            return rel == "new.py" ? ["def brand_new():", "    gone_fn()"] : ["def gone_fn():", "    pass"]
        }
        XCTAssertTrue(reReads.contains("missing.py"),
                      "the rebuild re-read the uncached file instead of silently dropping its edges")
    }
}
