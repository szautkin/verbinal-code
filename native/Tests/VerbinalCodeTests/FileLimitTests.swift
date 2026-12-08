import XCTest
@testable import VerbinalCode

/// "Show all" for large repos: the file cap is a DEFAULT the user can lift, the loader reports the repo's
/// real size so the banner can name it, and an unlimited walk stays O(n log n) instead of degenerating.
final class FileLimitTests: XCTestCase {

    private func makeTree(_ n: Int) throws -> String {
        let root = NSTemporaryDirectory() + "verbinal-filelimit-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root + "/src", withIntermediateDirectories: true)
        for i in 0..<n {
            try "line\nline\n".write(toFile: root + "/src/f\(String(format: "%05d", i)).txt",
                                     atomically: true, encoding: .utf8)
        }
        addTeardownBlock { try? FileManager.default.removeItem(atPath: root) }
        return root
    }

    /// The cap slices, reports truncation, AND reports the true total — the banner needs the real number.
    func testTruncatedLoadReportsRealTotal() throws {
        let root = try makeTree(40)
        let capped = try XCTUnwrap(RepoLoader.loadOutcome(root: root, maxFiles: 10))
        XCTAssertEqual(capped.model.files.count, 10)
        XCTAssertTrue(capped.truncated)
        XCTAssertEqual(capped.totalFiles, 40, "the banner must be able to say '10 of 40'")
    }

    /// No cap → every file, still deterministic (sorted), and not truncated.
    func testUnlimitedLoadShowsEveryFile() throws {
        let root = try makeTree(40)
        let all = try XCTUnwrap(RepoLoader.loadOutcome(root: root, maxFiles: RepoLoader.noFileLimit))
        XCTAssertEqual(all.model.files.count, 40)
        XCTAssertFalse(all.truncated)
        XCTAssertEqual(all.model.files.map(\.path), all.model.files.map(\.path).sorted(),
                       "unlimited keeps the same sorted order the capped slice has")
    }

    /// The capped slice must be the lexicographic PREFIX of the unlimited load — same board, just fewer
    /// files, so lifting the cap adds files rather than swapping which ones are shown.
    func testCappedSliceIsAPrefixOfTheFullLoad() throws {
        let root = try makeTree(40)
        let capped = try XCTUnwrap(RepoLoader.loadOutcome(root: root, maxFiles: 10))
        let all = try XCTUnwrap(RepoLoader.loadOutcome(root: root, maxFiles: RepoLoader.noFileLimit))
        XCTAssertEqual(capped.model.files.map(\.path), Array(all.model.files.map(\.path).prefix(10)))
    }

    /// `BoundedSmallest` keeps its window by inserting into an array — O(n) per file, which is right at cap
    /// 6000 and quadratic with no cap. The unlimited walk must take the sort-once path instead; this would
    /// take minutes rather than a moment if it regressed to the insert path.
    func testUnlimitedWalkIsNotQuadratic() throws {
        let root = try makeTree(4000)
        let started = Date()
        let walked = RepoLoader.walk(root: root, maxFiles: RepoLoader.noFileLimit)
        XCTAssertEqual(walked.paths.count, 4000)
        XCTAssertFalse(walked.truncated)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20, "unlimited walk must not be quadratic")
    }

    /// Parallel stat is order-preserving and drops unreadable paths — identical output to the serial map.
    func testStatFilesMatchesSerialOrder() throws {
        let root = try makeTree(30)
        let paths = RepoLoader.walk(root: root, maxFiles: RepoLoader.noFileLimit).paths
        let parallel = RepoLoader.statFiles(root: root, paths: paths)
        let serial = paths.compactMap { RepoLoader.statFile(root: root, path: $0) }
        XCTAssertEqual(parallel.map(\.path), serial.map(\.path))
        XCTAssertEqual(parallel.map(\.loc), serial.map(\.loc))
        XCTAssertEqual(RepoLoader.statFiles(root: root, paths: paths + ["does/not/exist.txt"]).count, 30,
                       "an unreadable path drops out rather than shifting the rest")
    }

    // MARK: - AppModel: the cap is a default, and huge repos aggregate

    @MainActor
    func testEffectiveFileLimitAndShowAll() {
        let m = AppModel(defaults: ephemeralDefaults("filelimit"))
        m.limitFiles(to: 6000)
        XCTAssertEqual(m.effectiveFileLimit, 6000)
        m.showAllFiles()                                   // no repo open → just flips the setting
        XCTAssertEqual(m.fileLimit, 0)
        XCTAssertEqual(m.effectiveFileLimit, RepoLoader.noFileLimit, "0 means no cap")
        m.limitFiles(to: 6000)                             // and back again
        XCTAssertEqual(m.effectiveFileLimit, 6000)
    }

    /// End to end through a REAL load: a capped load raises the banner and names the true total; lifting the
    /// cap loads the rest and lowers it again.
    @MainActor
    func testShowAllLoadsTheRestAndClearsTheBanner() async throws {
        let root = try makeTree(40)
        let m = AppModel(defaults: ephemeralDefaults("filelimit-e2e"))
        m.limitFiles(to: 10)
        m.load(root: root, interactive: false)
        await m.analysisTask?.value
        XCTAssertEqual(m.repo?.files.count, 10)
        XCTAssertEqual(m.repoTotalFiles, 40)
        XCTAssertTrue(m.isRepoTruncated)
        XCTAssertEqual(m.omittedFileCount, 30)

        m.showAllFiles()
        await m.analysisTask?.value
        XCTAssertEqual(m.repo?.files.count, 40, "every file is on the board")
        XCTAssertFalse(m.isRepoTruncated, "nothing omitted → no banner")
        XCTAssertEqual(m.omittedFileCount, 0)
    }

    /// Aggregation is a default for huge repos, not a clamp — and it inverts the collapse verb so opening one
    /// island sticks.
    @MainActor
    func testHugeRepoAggregatesUntilTurnedOff() {
        let m = AppModel(defaults: ephemeralDefaults("filelimit-agg"))
        m.renderDetail = .optimized   // this test is about the Optimized path: folders as shapes, streaming
        m.repo = RepoModel(root: "/r", files: (0..<10).map { FileEntry(path: "src/f\($0).ts", loc: 1, bytes: 10) })
        XCTAssertFalse(m.autoAggregating, "a small repo renders every glyph")

        let huge = AppModel.aggregateAboveFiles + 1
        m.repo = RepoModel(root: "/r", files: (0..<huge).map { FileEntry(path: "src/f\($0).ts", loc: 1, bytes: 10) })
        XCTAssertEqual(m.basesMode, true, "archipelago is the default layout")
        XCTAssertTrue(m.autoAggregating, "past the threshold the board aggregates islands")
        XCTAssertFalse(m.collapsedBasesForBuild.isEmpty, "…so every island builds as a bare slab")

        // Expanding one island sticks (the verb is inverted while aggregating).
        let island = try? XCTUnwrap(m.basePartition.bases.first?.id)
        if let island = island ?? nil {
            m.setBaseCollapsed(island, false)
            XCTAssertFalse(m.collapsedBasesForBuild.contains(island), "the opened island stays open")
        }

        m.aggregateHugeRepos = false
        XCTAssertFalse(m.autoAggregating, "turn it off to render every glyph and find the real ceiling")
        XCTAssertTrue(m.collapsedBasesForBuild.isEmpty)
    }

    /// Chromium-cap repos (6,000 files — past `aggregateVisualAboveFiles` = 2,500, below the 60k federation gate)
    /// must also start in crisp District Overview so Code mode stays 60 FPS and expands districts on demand.
    @MainActor
    func testSixThousandFileRepoAutoAggregatesInCodeModeAndBuildsFast() {
        let m = AppModel(defaults: ephemeralDefaults("filelimit-6k"))
        m.renderDetail = .optimized   // this test is about the Optimized path: folders as shapes, streaming
        let dirs = ["agents", "android_webview", "apps", "ash/app_list", "ash/ambient", "ash/capture_mode", "ash/display", "ash/constants"]
        m.repo = RepoModel(root: "/chromium", files: (0..<6000).map {
            FileEntry(path: "\(dirs[$0 % dirs.count])/f\($0).cc", loc: 80 + ($0 % 40), bytes: 2048)
        })
        XCTAssertTrue(m.autoAggregating, "6,000-file repo starts in District Overview for smooth Code mode")
        XCTAssertFalse(m.usesStructuralPartition, "6,000-file repo stays below the 60k federation gate")
        let collapsed = m.collapsedBasesForBuild
        XCTAssertFalse(collapsed.isEmpty)

        let t0 = CFAbsoluteTimeGetCurrent()
        let board = BoardScene.build(BoardBuildRequest(
            repo: m.repo!, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
            platesActive: true, baseOf: m.baseKeyByFile, baseLinks: m.baseLinksForBuild,
            collapsedBases: collapsed, mode: .function, globalTreemap: m.globalTreemap,
            precomputedClassifications: m.classifications))
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        let totalSolids = board.instancesByClass.values.reduce(0) { $0 + $1.count }
        print(String(format: "[perf] 6000-file Code mode District Overview build: %.1f ms (solids=%d, picks=%d)", ms, totalSolids, board.picks.count))
        XCTAssertLessThan(totalSolids, 100, "District Overview emits bare island slabs, not 6,000+ sub-pixel file cubes")
        XCTAssertLessThan(ms, 500, "District Overview build on 6,000 files stays snappy")
    }

    /// 100,000-file federation (Chromium-style): collapsed islands must emit ZERO underground package cylinders and
    /// ZERO sky channel capsules, bypass the 100k-file treemap/offsets completely via `collapsedPlateCenters`, and
    /// declutter dense inter-island webs cleanly.
    @MainActor
    func testHundredThousandFileFederationEmitsZeroCollapsedBasementOrSkyAndBuildsFast() {
        let m = AppModel(defaults: ephemeralDefaults("filelimit-100k"))
        m.renderDetail = .optimized   // this test is about the Optimized path: folders as shapes, streaming
        let dirs = (0..<30).map { "dir_\($0)" }
        let files = (0..<100_000).map { i in
            FileEntry(path: "\(dirs[i % dirs.count])/f\(i).cc", loc: 50 + (i % 100), bytes: 1024)
        }
        m.repo = RepoModel(root: "/chromium-full", files: files)
        XCTAssertTrue(m.isAllCodeIslandsCollapsed)

        // Seed external imports + external sky refs on collapsed files to prove collapsed islands skip them.
        var imports: [String: [ImportSpec]] = [:]
        var extRefs: [ExternalRef] = []
        for i in 0..<2000 {
            let p = files[i].path
            imports[p] = [ImportSpec(module: "abseil_\(i % 50)", isExternal: true)]
            extRefs.append(ExternalRef(functionID: "\(p)#fn\(i)", channel: .network, outbound: true))
        }
        // Seed 400 dense inter-island links across 30 districts to verify declutter cap.
        let ids = m.basePartition.bases.map(\.id)
        var denseLinks: [BaseLink] = []
        for i in 0..<ids.count {
            for j in 0..<ids.count where i != j && denseLinks.count < 400 {
                denseLinks.append(BaseLink(from: ids[i], to: ids[j], weight: (i + j + 1) * 3))
            }
        }

        let t0 = CFAbsoluteTimeGetCurrent()
        let centers = m.collapsedBaseCentersForBuild
        let board = BoardScene.build(BoardBuildRequest(
            repo: m.repo!, functionsByFile: [:], importsByFile: imports, callEdges: [], externalRefs: extRefs,
            platesActive: true, baseOf: m.baseKeyByFile, baseLinks: denseLinks,
            collapsedBases: m.collapsedBasesForBuild, mode: .file,
            collapsedPlateCenters: centers))
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        let totalSolids = board.instancesByClass.values.reduce(0) { $0 + $1.count }
        let skyCapsules = board.instancesByClass[.capsule]?.count ?? 0
        print(String(format: "[perf] 100,000-file federation District Overview build: %.1f ms (solids=%d, picks=%d, sky=%d, segs=%d)",
                     ms, totalSolids, board.picks.count, skyCapsules, board.segments.count))
        XCTAssertEqual(totalSolids, ids.count, "collapsed federation emits ONLY one bare slab per district — zero underground packages or sky capsules")
        XCTAssertEqual(skyCapsules, 0, "collapsed districts emit zero sky beacons")
        XCTAssertEqual(board.picks.count, ids.count, "collapsed districts register only one pick per slab")
        XCTAssertLessThan(ms, 1500, "100,000-file District Overview build stays fast with O(islands) layout")
    }
}
