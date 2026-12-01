import XCTest
import TestSupport
@testable import VerbinalCode

/// The longest MAIN-ACTOR stall while a huge repo opens end to end (env-gated, like the other real-repo probes):
///
///   VERBINAL_SCALE_REPO=/path/to/chromium swift test -c release --filter MainThreadStallRealRepoTests
///
/// Drives the real `AppModel.load` with no file cap and keeps a main-actor heartbeat; whenever the repo or the
/// analysis changes it recomputes the board's inputs on the main actor, exactly as `ContentView.body` would, so
/// that work shows up as stalls. Reports the worst gap between heartbeats across: the Tier 0 preview, the real
/// repo landing, and the analysis landing.
@MainActor
final class MainThreadStallRealRepoTests: XCTestCase {
    func testOpeningAHugeRepoNeverFreezesTheMainActorForLong() async throws {
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_SCALE_REPO"] else {
            throw XCTSkip("set VERBINAL_SCALE_REPO=<large git repo> to measure main-actor stalls while it opens")
        }
        let defaults = ephemeralDefaults("stall")
        defaults.set(0, forKey: "VerbinalFileLimit")   // "Show all"
        let m = AppModel(defaults: defaults)

        func boardInputs() {   // what the board reads on the main actor to request a build
            _ = m.memberFileOffsets(); _ = m.baseKeyByFile; _ = m.baseLinksForBuild; _ = m.collapsedBasesForBuild
            _ = m.plateAutoCaptionsForBuild; _ = m.memberFileElevations(); _ = m.globalTreemap
        }
        let started = Date()
        var last = Date(), worst: TimeInterval = 0, worstAt = ""
        var finishing = 0   // heartbeats left after the open completes, so its last work is still measured
        var seenRepo: String?, seenAnalysis = -1, previewAt: TimeInterval?, repoAt: TimeInterval?, analysisAt: TimeInterval?
        m.load(root: root)
        while Date().timeIntervalSince(started) < 240 {
            try await Task.sleep(nanoseconds: 10_000_000)
            let now = Date(), gap = now.timeIntervalSince(last)
            last = now   // stamp at WAKE: work done below (the board inputs) delays the next wake and is counted
            let phase = m.repo == nil ? (m.skeleton == nil ? "loading" : "preview") : (m.importsByFile.isEmpty ? "repo" : "analysis")
            if gap > worst { worst = gap; worstAt = phase }
            if finishing > 0 { finishing -= 1; if finishing == 0 { break }; continue }
            if previewAt == nil, m.skeleton != nil { previewAt = now.timeIntervalSince(started) }
            if m.repo?.root != seenRepo { seenRepo = m.repo?.root; repoAt = now.timeIntervalSince(started); boardInputs() }
            if m.repo != nil, m.analysisVersion != seenAnalysis { seenAnalysis = m.analysisVersion; boardInputs() }
            if analysisAt == nil, m.repo != nil, !m.importsByFile.isEmpty, m.buildProgress == nil {
                analysisAt = now.timeIntervalSince(started)
                finishing = 5
            }
        }
        m.analysisTask?.cancel()
        print(String(format: "[stall] preview %@ · repo %@ · analysis %@ · worst main-actor stall %.0f ms (during %@) · seed adopted: %@",
                     previewAt.map { String(format: "%.1fs", $0) } ?? "-", repoAt.map { String(format: "%.1fs", $0) } ?? "-",
                     analysisAt.map { String(format: "%.1fs", $0) } ?? "-", worst * 1000, worstAt, m.lastSeedAdopted ? "yes" : "NO"))
        XCTAssertNotNil(analysisAt, "the open completed")
        XCTAssertTrue(m.lastSeedAdopted, "the load task's layout was adopted")
        XCTAssertLessThan(worst, 1.5, "no main-actor stall over 1.5 s while a huge repo opens")
    }
}
