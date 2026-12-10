import XCTest
@testable import VerbinalCode

/// The build-progress bar regressed into "fills to ~96% then freezes" because all the heavy
/// post-analysis work (call graph + I/O classification) ran under one flat `.composing = 0.96`.
/// These pin the fix: phases own non-overlapping bands so the bar is strictly monotonic and never
/// stalls near the end, and each determinate phase moves with its own work.
final class BuildProgressTests: XCTestCase {
    typealias BP = AppModel.BuildProgress

    // The order the analyzer actually emits phases in.
    private let order: [BP.Phase] = [.reading, .analyzing, .linking, .composing]

    /// No phase's band overlaps the next: the bar only ever moves forward as phases advance.
    func testPhaseBandsAreMonotonic() {
        var previousHigh = -1.0
        for phase in order {
            let low = BP(phase: phase, done: 0, total: 100).fraction
            let high = BP(phase: phase, done: 100, total: 100).fraction
            XCTAssertGreaterThanOrEqual(low, previousHigh, "\(phase) starts before the previous phase ended")
            XCTAssertGreaterThanOrEqual(high, low, "\(phase) must not run backwards within itself")
            previousHigh = high
        }
    }

    /// Within a determinate phase, more work done ⇒ a higher bar (it visibly moves — the whole point
    /// of splitting the old opaque composing step into linking + effects).
    func testFractionRisesWithinAPhase() {
        for phase in [BP.Phase.analyzing, .linking] {
            let a = BP(phase: phase, done: 10, total: 100).fraction
            let b = BP(phase: phase, done: 90, total: 100).fraction
            // `analyzing` is 0.06–0.80: each file is read once and extracted, masked, classified and its calls
            // collected in that one pass (`FileRecord.analyze`) — it is the work; the call graph then resolves from
            // the records (0.80–0.97).
            let want: [BP.Phase: (Double, Double)] = [.analyzing: (0.134, 0.726), .linking: (0.817, 0.953)]
            XCTAssertEqual(a, want[phase]!.0, accuracy: 1e-9, "\(phase) at 10%")
            XCTAssertEqual(b, want[phase]!.1, accuracy: 1e-9, "\(phase) at 90%")
        }
    }

    /// Fractions stay in [0,1]; composing shows a full bar; only the uncountable file-walk is a spinner.
    func testBoundsAndIndeterminacy() {
        for phase in order {
            let f = BP(phase: phase, done: 50, total: 100).fraction
            let atHalf: [BP.Phase: Double] = [.reading: 0.03, .analyzing: 0.43, .linking: 0.885, .composing: 1.0]
            XCTAssertEqual(f, atHalf[phase]!, accuracy: 1e-9, "\(phase) at done=50/total=100")
        }
        XCTAssertEqual(BP(phase: .composing, done: 0, total: 0).fraction, 1.0, accuracy: 0.0001)
        XCTAssertTrue(BP(phase: .reading, done: 0, total: 0).isIndeterminate)
        // `reading` is determinate once the loader can count files (it reports statted-file counts now).
        XCTAssertFalse(BP(phase: .reading, done: 1, total: 10).isIndeterminate)
        for phase in [BP.Phase.analyzing, .linking, .composing] {
            XCTAssertFalse(BP(phase: phase, done: 0, total: 10).isIndeterminate, "\(phase) drives the linear bar")
        }
    }

    /// A zero-total determinate phase never divides by zero — it sits at its band start, not NaN.
    func testZeroTotalIsBandStartNotNaN() {
        let f = BP(phase: .linking, done: 0, total: 0).fraction
        XCTAssertFalse(f.isNaN); XCTAssertEqual(f, 0.8, accuracy: 0.0001)
    }

    /// A federation's load after reading: laying out, then building the city — climbing, and never past done.
    func testAFederationsLoadClimbsThroughLayoutAndBuild() {
        let read = BP(phase: .reading, done: 100, total: 100).fraction
        let layStart = BP(phase: .laying, done: 0, total: 4).fraction, layEnd = BP(phase: .laying, done: 4, total: 4).fraction
        let build = BP(phase: .building, done: 0, total: 1).fraction
        XCTAssertLessThanOrEqual(read, layStart)
        XCTAssertLessThan(layStart, layEnd)
        XCTAssertLessThanOrEqual(layEnd, build)
        XCTAssertLessThan(build, 1.0, "the city is still on its way")
    }
}
