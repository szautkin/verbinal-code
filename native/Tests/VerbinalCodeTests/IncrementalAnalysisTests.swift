import XCTest
@testable import VerbinalCode

/// The incremental re-analysis core: patch only changed files, keep the call graph correct. Uses the
/// REAL extractors so function ids match production exactly, which is what decides the cheap "splice"
/// path vs the safe global rebuild.
final class IncrementalAnalysisTests: XCTestCase {
    private func lines(_ s: String) -> [String] { s.components(separatedBy: "\n") }

    /// a.swift(alpha → beta) + b.swift(beta), analyzed from scratch so ids are production-real.
    private func base(aSrc: String, bSrc: String) -> IncrementalAnalysis.Result {
        let fbf = ["a.swift": FunctionExtractor.extract(path: "a.swift", content: aSrc),
                   "b.swift": FunctionExtractor.extract(path: "b.swift", content: bSrc)]
        let cbf = ["a.swift": lines(aSrc), "b.swift": lines(bSrc)]
        return IncrementalAnalysis.Result(
            functionsByFile: fbf, importsByFile: [:], contentsByFile: cbf,
            callEdges: CallGraph.extract(functionsByFile: fbf, contentsByFile: cbf), externalRefs: [])
    }
    private let aCalls = "func alpha() {\n  beta()\n}"
    private let aNoCall = "func alpha() {\n}"
    private let bDef = "func beta() {\n}"

    /// Body-only edit (function ids unchanged) → splice path; the dropped call edge disappears and the
    /// untouched file's parse is byte-identical (never re-read).
    func testModifyBodyDropsEdgeViaSplice() {
        let b = base(aSrc: aCalls, bSrc: bDef)
        XCTAssertTrue(b.callEdges.contains { $0.fromID.hasPrefix("a.swift#alpha") }, "precondition: alpha→beta")
        let r = IncrementalAnalysis.apply(touched: ["a.swift"], removed: [], base: b) { f in
            f == "a.swift" ? self.lines(self.aNoCall) : nil
        }
        XCTAssertFalse(r.callEdges.contains { $0.fromID.hasPrefix("a.swift#alpha") }, "alpha no longer calls beta")
        XCTAssertEqual(r.functionsByFile["b.swift"]?.map(\.id), b.functionsByFile["b.swift"]?.map(\.id),
                       "untouched file unchanged")
        XCTAssertEqual(r.contentsByFile["a.swift"], lines(aNoCall), "touched file's contents updated")
    }

    /// A line shift above a caller (same functions, same calls) keeps the function ids stable (occurrence-
    /// based), so the splice fast-path fires and the call edge survives unchanged — no full rebuild, no
    /// dangling edge. This is the #18 fix.
    func testLineShiftPreservesEdgesViaSplice() {
        let b = base(aSrc: aCalls, bSrc: bDef)              // a.swift: alpha → beta
        let shifted = "\n\n" + aCalls                       // two blank lines pushed alpha down
        let r = IncrementalAnalysis.apply(touched: ["a.swift"], removed: [], base: b) { f in
            f == "a.swift" ? self.lines(shifted) : nil
        }
        XCTAssertEqual(Set(r.functionsByFile["a.swift"]?.map(\.id) ?? []),
                       Set(b.functionsByFile["a.swift"]?.map(\.id) ?? []),
                       "a.swift's function ids unchanged by the line shift (→ splice, not global rebuild)")
        XCTAssertTrue(r.callEdges.contains { $0.fromID.hasPrefix("a.swift#alpha") },
                      "the alpha→beta edge survives the line shift")
    }

    /// Removing a file with a callee must drop edges INTO it from untouched files (no dangling toID) —
    /// the identity-set changed, so the graph rebuilds globally.
    func testRemoveFileDropsInboundEdges() {
        let b = base(aSrc: aCalls, bSrc: bDef)
        let r = IncrementalAnalysis.apply(touched: [], removed: ["b.swift"], base: b) { _ in nil }
        XCTAssertNil(r.functionsByFile["b.swift"])
        XCTAssertNil(r.contentsByFile["b.swift"])
        XCTAssertTrue(r.callEdges.isEmpty, "the alpha→beta edge is gone, not left dangling")
    }

    /// Adding a file surfaces its functions (and triggers a global rebuild since ids changed).
    func testAddFileAppearsInMaps() {
        let b = base(aSrc: aNoCall, bSrc: bDef)
        let r = IncrementalAnalysis.apply(touched: ["c.swift"], removed: [], base: b) { f in
            f == "c.swift" ? self.lines("func gamma() {\n}") : nil
        }
        XCTAssertEqual(r.functionsByFile["c.swift"]?.first?.name, "gamma")
        XCTAssertEqual(r.functionsByFile.keys.sorted(), ["a.swift", "b.swift", "c.swift"])
    }

    /// Renaming a callee in one file must update an UNTOUCHED caller's edges — only the global rebuild
    /// branch gets this right (the splice would leave a stale edge).
    func testRenameCalleeUpdatesUntouchedCaller() {
        let b = base(aSrc: aCalls, bSrc: bDef)                  // alpha calls beta
        let r = IncrementalAnalysis.apply(touched: ["b.swift"], removed: [], base: b) { f in
            f == "b.swift" ? self.lines("func betaRenamed() {\n}") : nil
        }
        XCTAssertTrue(r.callEdges.isEmpty, "alpha→beta is gone; no stale edge to the renamed function")
        XCTAssertEqual(r.functionsByFile["b.swift"]?.first?.name, "betaRenamed")
    }

    /// An unreadable touched file (e.g. deleted between the event and the read) drops cleanly.
    func testUnreadableTouchedFileIsDropped() {
        let b = base(aSrc: aCalls, bSrc: bDef)
        let r = IncrementalAnalysis.apply(touched: ["a.swift"], removed: [], base: b) { _ in nil }
        XCTAssertNil(r.functionsByFile["a.swift"])
        XCTAssertNil(r.contentsByFile["a.swift"])
    }
}
