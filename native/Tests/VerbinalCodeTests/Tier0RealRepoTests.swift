import XCTest
import TestSupport
@testable import VerbinalCode

/// Tier 0 end to end against a REAL huge checkout (env-gated):
///
///   VERBINAL_SCALE_REPO=/path/to/chromium swift test -c release --filter Tier0RealRepoTests
///
/// `AppModel.load` with no file cap must paint the preview long before the full load lands, then replace it with
/// the real repo — whose islands are the preview's islands. Measured on Chromium (506,894 files), 2026-11-30:
/// preview at 2.7 s, real repo at 15.5 s (the preview runs beside the load, so the real board is not delayed).
@MainActor
final class Tier0RealRepoTests: XCTestCase {
    func testLoadPaintsThePreviewFirstThenTheRealRepo() async throws {
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_SCALE_REPO"] else {
            throw XCTSkip("set VERBINAL_SCALE_REPO=<large git repo> to run the Tier 0 load flow")
        }
        let defaults = ephemeralDefaults("tier0-flow")
        defaults.set(0, forKey: "VerbinalFileLimit")   // "Show all": the board will be a federation
        let m = AppModel(defaults: defaults)
        let started = Date()
        m.load(root: root)
        var previewAt: TimeInterval?
        var previewIslands: Set<String> = []
        while m.repo == nil, Date().timeIntervalSince(started) < 180 {
            if previewAt == nil, let sk = m.skeleton {
                previewAt = Date().timeIntervalSince(started)
                previewIslands = Set(sk.partition.bases.map(\.id))
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        m.analysisTask?.cancel()
        let repoAt = Date().timeIntervalSince(started)
        let shownAt = try XCTUnwrap(previewAt, "the preview never appeared")
        print(String(format: "[tier0] preview at %.2fs, real repo at %.2fs (%d files)", shownAt, repoAt, m.repo?.files.count ?? 0))

        XCTAssertLessThan(shownAt, repoAt / 2, "the preview arrives well before the full load")
        XCTAssertNil(m.skeleton, "the real repo replaced the preview")
        XCTAssertTrue(m.usesStructuralPartition)
        XCTAssertEqual(Set(m.basePartition.bases.map(\.id)), previewIslands, "the preview's islands are the real board's")
    }
}
