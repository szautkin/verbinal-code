import XCTest
@testable import VerbinalCode

/// The watcher's first line of "don't overload the machine": a burst of raw FS events must collapse into
/// ONE batch, and `.git`/editor junk must never trigger a rebuild. Driven by a fake clock + manual
/// scheduler so it's fully deterministic — no real sleeps.
final class ChangeBatcherTests: XCTestCase {
    private let root = "/repo"

    /// A tiny controllable clock + scheduler. `tick` advances time; `flush` runs the most recently
    /// scheduled work (the batcher always re-arms, so the latest is the live one).
    private final class Clock {
        var t: TimeInterval = 0
        var pending: [(at: TimeInterval, work: () -> Void)] = []
        func now() -> TimeInterval { t }
        func schedule(_ delay: TimeInterval, _ work: @escaping () -> Void) { pending.append((t + delay, work)) }
        /// Advance to `t` and fire every scheduled item whose deadline has passed, latest-armed first.
        func advance(to newT: TimeInterval) {
            t = newT
            let due = pending.filter { $0.at <= t }
            pending.removeAll { $0.at <= t }
            due.sorted { $0.at > $1.at }.forEach { $0.work() }
        }
    }

    private func make(_ clock: Clock, quiet: TimeInterval = 0.4, maxWait: TimeInterval = 2.5,
                      _ onBatch: @escaping (ChangeBatcher.Batch) -> Void) -> ChangeBatcher {
        ChangeBatcher(root: root, quietWindow: quiet, maxWait: maxWait,
                      now: { clock.now() }, schedule: { d, w in clock.schedule(d, w) }, onBatch: onBatch)
    }

    func testBurstCollapsesToOneBatch() {
        let clock = Clock(); var batches: [ChangeBatcher.Batch] = []
        let b = make(clock) { batches.append($0) }
        // Three saves 0.1s apart — all within the quiet window.
        b.ingest(["/repo/a.swift"]); clock.t = 0.1
        b.ingest(["/repo/b.swift"]); clock.t = 0.2
        b.ingest(["/repo/a.swift"])                  // duplicate coalesces
        XCTAssertTrue(batches.isEmpty, "nothing flushes mid-burst")
        clock.advance(to: 0.65)                       // quiet window elapses after the last event (0.2+0.4)
        XCTAssertEqual(batches.count, 1, "the whole burst is one rebuild")
        XCTAssertEqual(batches.first?.paths, ["a.swift", "b.swift"])
        XCTAssertEqual(batches.first?.structural, false)
    }

    func testQuietWindowResetsOnEachEvent() {
        let clock = Clock(); var batches: [ChangeBatcher.Batch] = []
        let b = make(clock) { batches.append($0) }
        b.ingest(["/repo/a.swift"])
        clock.advance(to: 0.3)                         // < quiet window → stale timer no-ops, nothing fires
        XCTAssertTrue(batches.isEmpty)
        b.ingest(["/repo/b.swift"])                    // re-arms from t=0.3
        clock.advance(to: 0.6)                         // 0.3 since last event — still short
        XCTAssertTrue(batches.isEmpty)
        clock.advance(to: 0.75)                        // 0.45 since last event → flush
        XCTAssertEqual(batches.count, 1)
        XCTAssertEqual(batches.first?.paths, ["a.swift", "b.swift"])
    }

    func testMaxWaitCapsAContinuousStream() {
        let clock = Clock(); var batches: [ChangeBatcher.Batch] = []
        let b = make(clock, quiet: 0.4, maxWait: 2.0) { batches.append($0) }
        // An event every 0.3s (< quiet window) would never flush on quiet alone — maxWait must force it.
        var t = 0.0
        while t < 2.2 { b.ingest(["/repo/f\(Int(t*10)).swift"]); t += 0.3; clock.advance(to: t) }
        XCTAssertEqual(batches.count, 1, "the max-wait cap flushes the non-stop stream exactly once (quiet never fires)")
    }

    func testStructuralFlagSurfacedAndDropsNoise() {
        let clock = Clock(); var batches: [ChangeBatcher.Batch] = []
        let b = make(clock) { batches.append($0) }
        b.ingest(["/repo/.git/HEAD", "/repo/.git/index", "/repo/src/x.swift", "/repo/.DS_Store"])
        clock.advance(to: 0.5)
        let batch = batches.first
        XCTAssertEqual(batch?.paths, ["src/x.swift"], "git internals + junk dropped, real change kept")
        XCTAssertEqual(batch?.structural, true, ".git/HEAD (branch switch) marks the batch structural")
    }

    func testNoBatchWhenEverythingFiltered() {
        let clock = Clock(); var batches: [ChangeBatcher.Batch] = []
        let b = make(clock) { batches.append($0) }
        b.ingest(["/repo/.git/objects/ab/cd", "/other/x.swift", "/repo/.cache.swp"])
        clock.advance(to: 1.0)
        XCTAssertTrue(batches.isEmpty, "only noise / out-of-root paths → no rebuild scheduled")
    }

    // MARK: pure helpers
    func testClassify() {
        XCTAssertEqual(ChangeBatcher.classify(".git/HEAD"), .structural)
        XCTAssertEqual(ChangeBatcher.classify(".gitignore"), .structural)
        XCTAssertEqual(ChangeBatcher.classify("sub/.gitignore"), .structural)
        XCTAssertEqual(ChangeBatcher.classify(".git/objects/x"), .ignore)
        XCTAssertEqual(ChangeBatcher.classify("a/.DS_Store"), .ignore)
        XCTAssertEqual(ChangeBatcher.classify("a/b.swift.swp"), .ignore)
        XCTAssertEqual(ChangeBatcher.classify("src/App.swift"), .relevant)
    }

    func testRelativePath() {
        XCTAssertEqual(ChangeBatcher.relativePath("/repo/a/b.swift", root: "/repo"), "a/b.swift")
        XCTAssertNil(ChangeBatcher.relativePath("/repo", root: "/repo"))          // the root itself
        XCTAssertNil(ChangeBatcher.relativePath("/elsewhere/x", root: "/repo"))   // outside
    }
}
