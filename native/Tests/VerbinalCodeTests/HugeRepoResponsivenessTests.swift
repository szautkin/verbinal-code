import XCTest
import TestSupport
@testable import VerbinalCode

/// Show all on Chromium (506,924 files), the Code view: what the main actor must never do per render or per open.
/// Sampled live — the board's key, the hidden-island counts and the View menu's skip list each rebuilt a set or a count
/// from every file on every SwiftUI render (200–500 ms each), and opening an island laid out the whole repository
/// inside `ContentView.body` (~1.2 s). Each is now once per version, or off the main actor.
@MainActor
final class HugeRepoResponsivenessTests: XCTestCase {
    private func hugeModel(_ n: Int = 120_000) -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("huge-resp"))
        m.renderDetail = .optimized   // this test is about the Optimized path: folders as shapes, streaming
        let dirs = (0..<24).map { "dir_\($0)" }
        m.repo = RepoModel(root: "/huge", files: (0..<n).map { FileEntry(path: "\(dirs[$0 % dirs.count])/s\($0 % 40)/f\($0).cc", loc: 40 + $0 % 60, bytes: 2000) })
        m.setBasesMode(true)
        return m
    }
    private func waitUntil(_ cond: () -> Bool) async throws {
        let deadline = Date(timeIntervalSinceNow: 30)
        while !cond(), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(cond())
    }

    func testOpeningAnIslandOfAHugeRepoNeverLaysOutTheRepoOnTheMainActor() async throws {
        let m = hugeModel()
        XCTAssertTrue(m.autoAggregating)
        let island = try XCTUnwrap(m.basePartition.bases.first?.id)
        _ = m.effectivePartition; _ = m.displayRepo; _ = m.slabZonesForBuild   // what the board already has by then
        m.setBaseCollapsed(island, false)
        let t = CFAbsoluteTimeGetCurrent()
        _ = m.collapsedBasesForBuild; _ = m.isAllCodeIslandsCollapsed
        XCTAssertLessThan((CFAbsoluteTimeGetCurrent() - t) * 1000, 100, "asking whether it can open is not the layout")
        // Until the off-main layout lands the island stays a district (never a frozen frame)…
        if !m.perFileLayoutReady { XCTAssertTrue(m.collapsedBasesForBuild.contains(island)) }
        // …then it opens, with every file placed.
        try await waitUntil { !m.collapsedBasesForBuild.contains(island) }
        XCTAssertFalse(m.isAllCodeIslandsCollapsed)
        XCTAssertEqual(m.memberFileOffsets().count, m.repo!.files.count, "the warmed layout places every file")
    }

    func testPerRenderQuestionsAreAnsweredOncePerVersion() {
        let m = hugeModel()
        _ = m.onBoardIslandKeys; _ = m.skippableDirs()   // the first answer is computed…
        let t = CFAbsoluteTimeGetCurrent()
        for _ in 0..<50 { _ = m.onBoardIslandKeys; _ = m.hiddenFileCount; _ = m.skippableDirs(); _ = m.islandKeys }
        let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
        print(String(format: "[perf] 50 renders' worth of island questions on 120k files: %.1f ms", ms))
        XCTAssertLessThan(ms, 250, "…every later render is a lookup, not a pass over every file")
        XCTAssertEqual(m.onBoardIslandKeys, Set(m.effectivePartition.keyByFile.values))
    }

    func testBinaryFilesAreNotCodeInTheFastStat() throws {
        let dir = try TempDir.make("verbinal-faststat-")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try Data(count: 42_000).write(to: URL(fileURLWithPath: dir + "/clip.webm"))
        try Data(count: 42_000).write(to: URL(fileURLWithPath: dir + "/main.cc"))
        XCTAssertEqual(RepoLoader.statFileFast(root: dir, path: "clip.webm")?.loc, 0, "a video is no building")
        XCTAssertEqual(RepoLoader.statFileFast(root: dir, path: "main.cc")?.loc, 1_000)
        XCTAssertTrue(RepoLoader.isBinaryByExtension("third_party/fonts/Noto.TTF"))
        XCTAssertFalse(RepoLoader.isBinaryByExtension("BUILD.gn"))
        XCTAssertFalse(RepoLoader.isBinaryByExtension(".gitignore"))
    }
}
