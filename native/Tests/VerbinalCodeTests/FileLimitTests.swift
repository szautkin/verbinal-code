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
}
