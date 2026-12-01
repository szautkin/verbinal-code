import XCTest
import TestSupport
@testable import VerbinalCode

/// Tier 2 against a REAL huge checkout (env-gated):
///
///   VERBINAL_SCALE_REPO=/path/to/chromium VERBINAL_ENTER_ISLAND=base:tools \
///     swift test -c release --filter IslandCallGraphRealRepoTests
///
/// Opens the whole repo the way the app does (no file cap → the whole-repo call graph is gated off), waits for the
/// analysis, then ENTERS one island and times its own call graph.
@MainActor
final class IslandCallGraphRealRepoTests: XCTestCase {
    func testEnteringAnIslandOfAHugeRepoGivesItsCalls() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["VERBINAL_SCALE_REPO"] else { throw XCTSkip("set VERBINAL_SCALE_REPO=<large git repo>") }
        let island = env["VERBINAL_ENTER_ISLAND"] ?? "base:tools"
        let defaults = ephemeralDefaults("island-real")
        defaults.set(0, forKey: "VerbinalFileLimit")
        let m = AppModel(defaults: defaults)
        m.load(root: root)
        var deadline = Date(timeIntervalSinceNow: 240)
        while (m.repo == nil || m.functionsByFile.isEmpty || m.buildProgress != nil), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(m.callGraphOff, "the whole repo is past the gate")
        XCTAssertEqual(m.callScope(forIsland: island), .notEntered(id: island))

        let started = Date()
        m.setBaseCollapsed(island, false)              // the user opens the island (expanding enters it)
        let openMain = Date().timeIntervalSince(started)   // the synchronous, main-actor part of opening it
        deadline = Date(timeIntervalSinceNow: 120)
        while m.islandCallEdges[island] == nil, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        let edges = try XCTUnwrap(m.islandCallEdges[island], "the island's graph was built")
        let built = Date().timeIntervalSince(started)
        let t = Date()
        _ = m.effectiveCallEdges; _ = m.memberFileOffsets(); _ = m.baseKeyByFile; _ = m.collapsedBasesForBuild
        let firstRead = Date().timeIntervalSince(t)      // what the board reads on the main actor once it lands
        let files = m.basePartition.bases.first { $0.id == island }?.files.count ?? 0
        let fns = m.basePartition.bases.first { $0.id == island }?.files.reduce(0) { $0 + (m.functionsByFile[$1]?.count ?? 0) } ?? 0
        print(String(format: "[island] %@: %d files, %d functions → %d call links in %.2fs (off the main actor); main actor: open %.0f ms, first board read %.0f ms",
                     island as NSString, files, fns, edges.count, built, openMain * 1000, firstRead * 1000))
        XCTAssertLessThan(openMain, 0.25, "opening an island never blocks the main actor")
        XCTAssertLessThan(firstRead, 0.25)
        XCTAssertGreaterThan(edges.count, 0)
        XCTAssertEqual(m.callScope(forIsland: island), .island(id: island))
        let ids = Set(m.basePartition.bases.first { $0.id == island }?.files ?? [])
        XCTAssertTrue(edges.allSatisfy { e in ids.contains(String(e.fromID.split(separator: "#").first!))
                                           && ids.contains(String(e.toID.split(separator: "#").first!)) },
                      "every link stays inside the island")
        m.analysisTask?.cancel()
    }

    /// Large repos map folders to islands recursively: an island too large to enter (Chromium's `chrome`, 88,783
    /// files) OPENS into islands of its sub-folders; one of those (`chrome/browser`, 52,482) is then entered.
    func testOpeningATooLargeIslandThenEnteringASubFolder() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["VERBINAL_SCALE_REPO"] else { throw XCTSkip("set VERBINAL_SCALE_REPO=<large git repo>") }
        let big = env["VERBINAL_OPEN_ISLAND"] ?? "base:chrome", sub = env["VERBINAL_ENTER_SUB"] ?? "base:chrome/browser"
        let defaults = ephemeralDefaults("folder-real")
        defaults.set(0, forKey: "VerbinalFileLimit")
        let m = AppModel(defaults: defaults)
        m.load(root: root)
        var deadline = Date(timeIntervalSinceNow: 240)
        while (m.repo == nil || m.functionsByFile.isEmpty || m.buildProgress != nil), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard case .tooLarge = m.callScope(forIsland: big) else { return XCTFail("\(big) should be past the limit") }
        let before = m.basePartition.bases.count

        var t = Date()
        m.setBaseCollapsed(big, false)                   // too large → opens into its sub-folders
        let openMain = Date().timeIntervalSince(t)
        deadline = Date(timeIntervalSinceNow: 60)
        while m.openedFolders.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        let opened = Date().timeIntervalSince(t)
        t = Date()
        _ = m.memberFileOffsets(); _ = m.baseKeyByFile; _ = m.baseLinksForBuild; _ = m.collapsedBasesForBuild
        let firstRead = Date().timeIntervalSince(t)
        let subs = m.basePartition.bases.filter { $0.id.hasPrefix(big + "/") }
        print(String(format: "[folder] %@ → %d sub-folder islands (%d → %d islands) in %.2fs off-main; main actor: open %.0f ms, first board read %.0f ms",
                     big as NSString, subs.count, before, m.basePartition.bases.count, opened, openMain * 1000, firstRead * 1000))
        XCTAssertGreaterThan(subs.count, 1)
        XCTAssertLessThan(openMain, 0.25); XCTAssertLessThan(firstRead, 0.25)

        t = Date()
        m.setBaseCollapsed(sub, false)                   // a sub-folder island under the limit → entered
        deadline = Date(timeIntervalSinceNow: 120)
        while m.islandCallEdges[sub] == nil, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        let edges = try XCTUnwrap(m.islandCallEdges[sub])
        let fns = m.basePartition.bases.first { $0.id == sub }?.files.reduce(0) { $0 + (m.functionsByFile[$1]?.count ?? 0) } ?? 0
        print(String(format: "[folder] entered %@: %d functions → %d call links in %.2fs", sub as NSString, fns, edges.count, Date().timeIntervalSince(t)))
        m.analysisTask?.cancel()
    }
}
