import XCTest
@testable import VerbinalCode

/// A4 of dev_info/agent-transparency-plan.md: seeing and hearing an assistant at work — Verbinal's "AI agent is
/// working…" banner and its two sounds.
@MainActor
final class AgentActivityTests: XCTestCase {

    func testCallsInABurstShareOneBannerWithARunningCount() {
        let live = AgentLiveActivity(enabledOverride: true)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        live.record(origin: "claude-ai 0.1.0", tool: "get_current_view", at: t0)
        let first = live.banner?.id
        live.record(origin: "claude-ai 0.1.0", tool: "select_node", at: t0.addingTimeInterval(1))
        XCTAssertEqual(live.banner?.id, first, "same client, within the burst window: the same banner")
        XCTAssertEqual(live.banner?.count, 2)
        XCTAssertEqual(live.banner?.latestTool, "select_node")

        live.record(origin: "claude-ai 0.1.0", tool: "read_file", at: t0.addingTimeInterval(10))
        XCTAssertNotEqual(live.banner?.id, first, "after a pause: a new burst")
        XCTAssertEqual(live.banner?.count, 1)
        live.record(origin: "cursor 1.0", tool: "list_files", at: t0.addingTimeInterval(10.5))
        XCTAssertEqual(live.banner?.origin, "cursor 1.0", "another client: its own banner")
    }

    func testTheBannerGoesAfterTheLastCallOrWhenDismissedAndNeverShowsWhenOff() async throws {
        let live = AgentLiveActivity(enabledOverride: true)
        live.record(origin: "c", tool: "t")
        live.dismiss()
        XCTAssertNil(live.banner)
        live.record(origin: "c", tool: "t")
        try await Task.sleep(nanoseconds: 3_300_000_000)
        XCTAssertNil(live.banner, "it lingers about 3 s after the last call, then hides")
        let off = AgentLiveActivity(enabledOverride: false)
        off.record(origin: "c", tool: "t")
        XCTAssertNil(off.banner, "Settings ▸ Autonomy ▸ Show activity snackbar, off")
    }

    func testOnlyTheEdgesOfABurstAreHeard() {
        var tracker = AgentCueTracker()
        XCTAssertEqual(tracker.activity(), .started)
        XCTAssertNil(tracker.activity(), "no stutter while calls go on")
        XCTAssertEqual(tracker.idle(), .finished)
        XCTAssertNil(tracker.idle())
    }

    func testTheSoundsMarkStartingAndGoingQuietAndRespectTheSwitch() async throws {
        var heard: [AgentCue] = []
        let sounds = AgentSounds(enabledOverride: true, quiet: .milliseconds(80)) { heard.append($0) }
        sounds.agentCalled(); sounds.agentCalled(); sounds.agentCalled()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(heard, [.started, .finished])
        sounds.isEnabled = false
        sounds.agentCalled()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(heard, [.started, .finished], "switched off: silent")
    }

    func testTheSoundFilesShipInTheSourceTree() {
        let sounds = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/VerbinalCode/Resources/Sounds")
        for cue in AgentCue.allCases {
            XCTAssertTrue(FileManager.default.fileExists(atPath: sounds.appendingPathComponent(cue.fileName + ".wav").path),
                          "\(cue.fileName).wav — Verbinal's own file")
        }
    }
}
