import XCTest
@testable import VerbinalCode

/// The source-line cache is the single biggest allocation in a mega-repo load: one `[String]` per file means
/// one heap allocation PER LINE, and a 506k-file checkout is ~4 GB of text (≈2× that once boxed). These pin
/// the two rules that keep it bounded — retain lines only for files analysis actually re-reads, and cap the
/// retained cache by TOTAL bytes, not just per file.
final class ContentsCacheBudgetTests: XCTestCase {

    private func lines(_ bytes: Int) -> [String] {
        let line = String(repeating: "x", count: 99)      // 99 + newline = 100 B per line
        return Array(repeating: line, count: max(1, bytes / 100))
    }

    // Small injected limits: 10 KB per file, 100 KB total. The production defaults are 512 KB / 256 MB —
    // exercising the same admission rules without allocating a quarter of a gigabyte per test.
    private let fileCap = 10_000
    private let budget = 100_000

    /// The per-file cap alone is no bound on a mega-repo: individually small files are all "small enough",
    /// so half a million of them were all kept. The TOTAL budget is what actually bounds it.
    func testTotalBudgetBoundsTheCache() {
        var c: [String: [String]] = [:]
        for i in 0..<40 { c[String(format: "f%03d.ts", i)] = lines(5_000) }   // 200 KB offered, 100 KB allowed
        let trimmed = AppModel.trimmedContentsCache(c, maxFileBytes: fileCap, totalBudget: budget)
        XCTAssertLessThan(trimmed.count, c.count, "the total budget must drop something")
        let retained = trimmed.values.reduce(0) { $0 + $1.reduce(0) { $0 + $1.utf8.count + 1 } }
        XCTAssertLessThanOrEqual(retained, budget, "retained bytes stay within budget")
        XCTAssertFalse(trimmed.isEmpty, "…but it still caches what fits")
    }

    /// A single oversize file is dropped by the per-file cap, and does not consume the shared budget.
    func testOversizeFileIsDroppedAndDoesNotSpendTheBudget() {
        let c: [String: [String]] = ["a_huge.ts": lines(fileCap * 3), "b_small.ts": lines(1_000)]
        let trimmed = AppModel.trimmedContentsCache(c, maxFileBytes: fileCap, totalBudget: budget)
        XCTAssertNil(trimmed["a_huge.ts"], "over the per-file cap → not cached")
        XCTAssertNotNil(trimmed["b_small.ts"], "…and the small file still fits")
    }

    /// Admission is deterministic: the same input yields the same retained set, run to run. (A dictionary's
    /// own iteration order is not stable, so admission walks sorted keys.)
    func testAdmissionIsDeterministic() {
        var c: [String: [String]] = [:]
        for i in 0..<40 { c[String(format: "f%03d.ts", i)] = lines(5_000) }
        let a = AppModel.trimmedContentsCache(c, maxFileBytes: fileCap, totalBudget: budget)
        let b = AppModel.trimmedContentsCache(c, maxFileBytes: fileCap, totalBudget: budget)
        XCTAssertEqual(Set(a.keys), Set(b.keys))
        XCTAssertEqual(Set(a.keys.sorted().prefix(3)), Set(["f000.ts", "f001.ts", "f002.ts"]),
                       "sorted admission order, so the retained set is predictable")
    }

    /// A later SMALL file still gets in after one that did not fit — the budget skips, it does not stop.
    func testBudgetSkipsRatherThanStops() {
        let c: [String: [String]] = [
            "a_fills.ts": lines(9_000),     // admitted
            "b_toobig.ts": lines(9_500),    // would exceed a tight budget set just above a_fills
            "c_tiny.ts": lines(200),        // still fits the remainder
        ]
        let trimmed = AppModel.trimmedContentsCache(c, maxFileBytes: fileCap, totalBudget: 9_400)
        XCTAssertNotNil(trimmed["a_fills.ts"])
        XCTAssertNil(trimmed["b_toobig.ts"], "does not fit the remaining budget")
        XCTAssertNotNil(trimmed["c_tiny.ts"], "a later small file is still admitted")
    }

    /// Production defaults are actually wired (a regression that reverted them would pass every test above).
    func testProductionDefaultsAreBounded() {
        XCTAssertEqual(AppModel.maxCachedFileBytes, 524_288)
        XCTAssertEqual(AppModel.maxCachedTotalBytes, 256 * 1_024 * 1_024)
        let c = ["a.ts": lines(1_000)]
        XCTAssertNotNil(AppModel.trimmedContentsCache(c)["a.ts"], "defaults admit an ordinary file")
    }

    /// `SourceRead.content` is the no-split read the analyzer uses; `lines` stays its splitting wrapper, and
    /// both honour the oversize gate identically.
    func testSourceReadContentMatchesLines() throws {
        let dir = NSTemporaryDirectory() + "verbinal-srcread-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/a.ts"
        try "one\ntwo\nthree\n".write(toFile: path, atomically: true, encoding: .utf8)

        XCTAssertEqual(SourceRead.content(fullPath: path), "one\ntwo\nthree\n")
        XCTAssertEqual(SourceRead.lines(fullPath: path), ["one", "two", "three", ""])
        XCTAssertEqual(SourceRead.content(fullPath: path)?.components(separatedBy: "\n"),
                       SourceRead.lines(fullPath: path), "the wrapper is exactly a split of the content")
        XCTAssertNil(SourceRead.content(fullPath: path, bytes: SourceRead.maxAnalyzedBytes),
                     "the oversize gate applies to the no-split read too")
        XCTAssertNil(SourceRead.lines(fullPath: path, bytes: SourceRead.maxAnalyzedBytes))
    }
}
