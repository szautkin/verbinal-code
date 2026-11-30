import XCTest
@testable import VerbinalCode

/// The progress bar has to be HONEST: it must move while work happens, in proportion to work done, and it
/// must never go backwards. The old bar emitted exactly two beats per phase — `done: 0` then `done: total` —
/// so "Analyzing files" sat at 6% for the entire extract (34 s on a 506k-file checkout) and then snapped to
/// 50%. These pin the properties that stop that recurring.
final class BuildProgressHonestyTests: XCTestCase {

    private typealias P = AppModel.BuildProgress

    // MARK: - Band arithmetic

    func testBandsAreOrderedContiguousAndMonotonic() {
        // Phase order is the order work happens in; each phase's start must equal the previous phase's end,
        // so there is no gap the bar teleports across.
        let ordered: [P.Phase] = [.reading, .analyzing, .masking, .linking, .effects]
        var previousEnd = 0.0
        for phase in ordered {
            let start = P(phase: phase, done: 0, total: 100).fraction
            let end = P(phase: phase, done: 100, total: 100).fraction
            XCTAssertEqual(start, previousEnd, accuracy: 0.0001, "\(phase) must start where the previous ended")
            XCTAssertGreaterThan(end, start, "\(phase) must own a non-empty band")
            previousEnd = end
        }
        XCTAssertEqual(P(phase: .composing).fraction, 1.0, "composing is the final full-bar beat")
    }

    func testProgressInterpolatesWithinItsBand() {
        let quarter = P(phase: .analyzing, done: 25, total: 100).fraction
        let half = P(phase: .analyzing, done: 50, total: 100).fraction
        let threeQuarters = P(phase: .analyzing, done: 75, total: 100).fraction
        XCTAssertLessThan(quarter, half)
        XCTAssertLessThan(half, threeQuarters)
        // Evenly — a beat for half the files is half way through the band.
        let start = P(phase: .analyzing, done: 0, total: 100).fraction
        let end = P(phase: .analyzing, done: 100, total: 100).fraction
        XCTAssertEqual(half, (start + end) / 2, accuracy: 0.0001)
    }

    /// With the call graph scale-gated off, its band is handed to `effects` — otherwise the bar leaps 35%
    /// over a phase that never runs, which is exactly the dishonesty this is about.
    func testSkippedLinkingBandIsAbsorbedRatherThanJumped() {
        let linkingEnd = P(phase: .linking, done: 1, total: 1).fraction
        let effectsStartNormal = P(phase: .effects, done: 0, total: 100, linkingSkipped: false).fraction
        XCTAssertEqual(effectsStartNormal, linkingEnd, accuracy: 0.0001, "normally effects follows linking")

        let analyzingEnd = P(phase: .masking, done: 1, total: 1).fraction
        let effectsStartGated = P(phase: .effects, done: 0, total: 100, linkingSkipped: true).fraction
        XCTAssertEqual(effectsStartGated, analyzingEnd, accuracy: 0.0001,
                       "gated: effects starts where masking ended — no 35% leap over skipped work")
        XCTAssertGreaterThan(P(phase: .effects, done: 100, total: 100, linkingSkipped: true).fraction,
                             effectsStartGated, "…and still advances across its (now wider) band")
    }

    func testReadingIsDeterminateOnceItCanCount() {
        XCTAssertTrue(P(phase: .reading).isIndeterminate, "before the file list exists → spinner")
        XCTAssertFalse(P(phase: .reading, done: 10, total: 100).isIndeterminate,
                       "once the loader can count files the bar is determinate")
        XCTAssertGreaterThan(P(phase: .reading, done: 50, total: 100).fraction,
                             P(phase: .reading, done: 10, total: 100).fraction)
    }

    // MARK: - The bar never moves backwards

    @MainActor
    func testPublishProgressDropsBackwardsAndSupersededBeats() {
        let m = AppModel(defaults: ephemeralDefaults("progress"))
        let gen = m.loadGen
        m.publishProgress(P(phase: .analyzing, done: 50, total: 100), gen: gen)
        let forward = m.buildProgress?.fraction
        XCTAssertNotNil(forward)

        // An out-of-order beat from a worker thread must not rewind the bar.
        m.publishProgress(P(phase: .analyzing, done: 10, total: 100), gen: gen)
        XCTAssertEqual(m.buildProgress?.fraction, forward, "a backwards beat is dropped")

        // Forward still lands.
        m.publishProgress(P(phase: .linking, done: 1, total: 100), gen: gen)
        XCTAssertGreaterThan(m.buildProgress?.fraction ?? 0, forward ?? 1)

        // A beat from a superseded load is ignored entirely.
        let stale = m.buildProgress
        m.publishProgress(P(phase: .composing), gen: gen - 1)
        XCTAssertEqual(m.buildProgress, stale, "a superseded load's beats never touch the bar")
    }

    // MARK: - Sliced work actually reports, and reports the same answer

    /// `mapReporting` must produce exactly what a single `ParallelMerge.map` produces — slicing changes only
    /// WHEN work runs, never the result or its order.
    func testMapReportingMatchesParallelMergeAndReportsMonotonically() async {
        let input = Array(0..<5_000)
        let expected = ParallelMerge.map(input) { $0 * 2 }

        actor Beats { var values: [Int] = []; func add(_ v: Int) { values.append(v) } }
        let beats = Beats()
        let got = await Analyzer.mapReporting(input, report: { await beats.add($0) }) { $0 * 2 }

        XCTAssertEqual(got, expected, "sliced output is identical, in identical order")
        let values = await beats.values
        XCTAssertGreaterThan(values.count, 10, "the bar gets many beats, not two")
        XCTAssertEqual(values, values.sorted(), "reported counts only ever increase")
        XCTAssertEqual(values.last, input.count, "the final beat accounts for every item")
    }

    func testMapReportingHandlesEmptyAndTinyInputs() async {
        let empty: [Int]? = await Analyzer.mapReporting([Int](), report: { _ in }) { $0 }
        XCTAssertEqual(empty, [], "no work → no beats, no crash")
        let tiny = await Analyzer.mapReporting([1, 2, 3], report: { _ in }) { $0 + 1 }
        XCTAssertEqual(tiny, [2, 3, 4], "fewer items than slices still maps everything exactly once")
    }

    // MARK: - End to end: a real analysis produces a smooth bar

    /// THE regression test for the reported symptom. Run a real analysis and record every fraction the bar
    /// would show: the largest single step must be small. Before this work the sequence was
    /// 0.06 → 0.50 → 0.50 → 0.85 → 0.85 → 0.97 → 1.0: a 44-point jump after 34 s of silence.
    func testRealAnalysisBarAdvancesInSmallSteps() async throws {
        let root = NSTemporaryDirectory() + "verbinal-progress-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root + "/src", withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: root) }
        var entries: [FileEntry] = []
        for i in 0..<1_200 {
            let body = """
            import { helper } from "./h\(i % 40)";
            export function run\(i)() {
              helper();
              fetch("https://example.com/\(i)");
            }
            """
            let rel = "src/f\(i).ts"
            try body.write(toFile: root + "/" + rel, atomically: true, encoding: .utf8)
            entries.append(FileEntry(path: rel, loc: 5, bytes: body.utf8.count))
        }

        actor Trace {
            var fractions: [Double] = []
            var phases: Set<String> = []
            func add(_ f: Double, _ phase: String) { fractions.append(f); phases.insert(phase) }
        }
        let trace = Trace()
        let store = FileMetaRepoStore(root: URL(fileURLWithPath: NSTemporaryDirectory() + "vp-store-" + UUID().uuidString))
        _ = await Analyzer.run(repo: RepoModel(root: root, files: entries), readRoot: root,
                               live: false, freshOnly: true, projID: nil, store: store,
                               progress: { p in await trace.add(p.fraction, p.phase.rawValue) },
                               paintWarm: { _ in })

        let fractions = await trace.fractions
        let phases = await trace.phases
        // The old bar emitted 7 beats for the whole analysis. Slice count is capped by input size (so a
        // small repo never serialises), hence this asserts "many", not an exact count — the step-size
        // assertion below is the real guarantee.
        XCTAssertGreaterThan(fractions.count, 30, "the bar gets many beats across the analysis, not a handful")
        XCTAssertEqual(fractions, fractions.sorted(), "the bar never moves backwards")

        var worstStep = 0.0, worstAt = 0.0
        for (a, b) in zip(fractions, fractions.dropFirst()) where b - a > worstStep {
            worstStep = b - a; worstAt = a
        }
        // Measured worst step is 0.030 — and that one is the deliberate final effects→composing snap at
        // 0.97. 0.05 leaves headroom for slice rounding while still failing loudly on any real freeze.
        XCTAssertLessThan(worstStep, 0.05,
                          String(format: "largest jump %.3f at %.3f — the bar must advance, not teleport",
                                 worstStep, worstAt))
        // Every band the analysis actually runs is represented.
        XCTAssertTrue(phases.contains("Analyzing files"))
        XCTAssertTrue(phases.contains("Preparing source"), "masking is visible work, not a silent gap")
        XCTAssertTrue(phases.contains("Resolving call graph"))
        XCTAssertTrue(phases.contains("Classifying I/O"))
        XCTAssertEqual(fractions.last, 1.0, "it ends full")
    }
}
