import XCTest
@testable import VerbinalCode

/// The build-progress bar regressed into "fills to ~96% then freezes" because all the heavy
/// post-analysis work (call graph + I/O classification) ran under one flat `.composing = 0.96`.
/// These pin the fix: phases own non-overlapping bands so the bar is strictly monotonic and never
/// stalls near the end, and each determinate phase moves with its own work.
final class BuildProgressTests: XCTestCase {
    typealias BP = AppModel.BuildProgress

    // The order the analyzer actually emits phases in.
    private let order: [BP.Phase] = [.reading, .analyzing, .linking, .effects, .composing]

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
        for phase in [BP.Phase.analyzing, .linking, .effects] {
            let a = BP(phase: phase, done: 10, total: 100).fraction
            let b = BP(phase: phase, done: 90, total: 100).fraction
            XCTAssertGreaterThan(b, a, "\(phase) should advance as files are processed")
        }
    }

    /// Fractions stay in [0,1]; composing shows a full bar; only the uncountable file-walk is a spinner.
    func testBoundsAndIndeterminacy() {
        for phase in order {
            let f = BP(phase: phase, done: 50, total: 100).fraction
            XCTAssertGreaterThanOrEqual(f, 0); XCTAssertLessThanOrEqual(f, 1)
        }
        XCTAssertEqual(BP(phase: .composing, done: 0, total: 0).fraction, 1.0, accuracy: 0.0001)
        XCTAssertTrue(BP(phase: .reading, done: 0, total: 0).isIndeterminate)
        for phase in [BP.Phase.analyzing, .linking, .effects, .composing] {
            XCTAssertFalse(BP(phase: phase, done: 0, total: 10).isIndeterminate, "\(phase) drives the linear bar")
        }
    }

    /// A zero-total determinate phase never divides by zero — it sits at its band start, not NaN.
    func testZeroTotalIsBandStartNotNaN() {
        let f = BP(phase: .linking, done: 0, total: 0).fraction
        XCTAssertFalse(f.isNaN); XCTAssertGreaterThan(f, 0.49); XCTAssertLessThan(f, 0.86)
    }
}
