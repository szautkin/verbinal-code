import XCTest
@testable import VerbinalCode

/// The version-keyed memo that replaced AppModel's five hand-rolled `(version, x)?` caches. Pins the
/// contract every one of those caches relied on: compute once per version, serve the cache while the
/// version holds, recompute (exactly once) when it moves.
final class MemoizedTests: XCTestCase {

    func testComputesOnceThenServesCacheUntilVersionMoves() {
        var memo = Memoized<Int>()
        var computeCount = 0
        let compute: () -> Int = { computeCount += 1; return computeCount * 10 }

        XCTAssertEqual(memo.value(at: 1, compute), 10)   // first miss → computes
        XCTAssertEqual(memo.value(at: 1, compute), 10)   // hit → cached value, no recompute
        XCTAssertEqual(memo.value(at: 1, compute), 10)
        XCTAssertEqual(computeCount, 1, "same version is computed exactly once")

        XCTAssertEqual(memo.value(at: 2, compute), 20)   // version moved → recompute
        XCTAssertEqual(computeCount, 2)
        XCTAssertEqual(memo.value(at: 2, compute), 20)   // and is cached again
        XCTAssertEqual(computeCount, 2)
    }

    func testGoingBackToAnOldVersionStillRecomputes() {
        // The memo holds only the LAST (version, value) — it doesn't remember version 1 once it's on 2.
        var memo = Memoized<String>()
        var n = 0
        let compute: () -> String = { n += 1; return "v\(n)" }
        XCTAssertEqual(memo.value(at: 1, compute), "v1")
        XCTAssertEqual(memo.value(at: 2, compute), "v2")
        XCTAssertEqual(memo.value(at: 1, compute), "v3", "no longer cached at version 1 → recompute")
    }

    func testWorksWithOptionalValueType() {
        // displayRepo memoizes a `RepoModel?` — nil must cache like any other value.
        var memo = Memoized<Int?>()
        var computeCount = 0
        let compute: () -> Int? = { computeCount += 1; return nil }
        XCTAssertNil(memo.value(at: 5, compute))
        XCTAssertNil(memo.value(at: 5, compute))
        XCTAssertEqual(computeCount, 1, "a cached nil is still a cache hit")
    }
}
