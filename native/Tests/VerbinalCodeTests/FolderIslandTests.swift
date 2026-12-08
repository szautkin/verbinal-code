import XCTest
import TestSupport
@testable import VerbinalCode

/// Large repos map folders to islands — recursively, on demand: an island too large to enter (past the call-graph
/// limit itself) OPENS into islands of its sub-folders, laid out exactly like the repo's top level, and a sub-folder
/// island can be opened in turn. Smaller repos keep INFERRING their islands from coupling and never split this way.
final class FolderIslandTests: XCTestCase {

    private func files(_ spec: [(String, Int)]) -> [(path: String, weight: Int)] { spec.map { (path: $0.0, weight: $0.1) } }

    // MARK: the pure split

    private var tree: [(path: String, weight: Int)] {
        var f: [(String, Int)] = [("big/top.txt", 5), ("small/s.txt", 50), ("README.md", 3)]
        for i in 0..<12 { f.append(("big/a/f\(i).txt", 40)); f.append(("big/b/f\(i).txt", 30)) }
        for i in 0..<6 { f.append(("big/a/deep/x/g\(i).txt", 20)); f.append(("big/a/deep/y/g\(i).txt", 20)) }
        return files(f)
    }
    /// A cap of 3 = the 3 top-level islands already fill it, so nothing is split before a folder is OPENED (as in
    /// Chromium, whose 47 top-level folders fill the default cap of 24).
    private var plain: BasePartition { BaseClustering.structural(files: tree, options: .init(maxBases: 3)) }
    private var weight: [String: Int] { Dictionary(uniqueKeysWithValues: tree.map { ($0.path, $0.weight) }) }

    func testOpeningAFolderMakesItsSubFoldersIslands() {
        XCTAssertEqual(Set(plain.bases.map(\.id)), ["base:big", "base:small", "base:·root"])
        let opened = BaseClustering.openFolders(plain, opened: ["big"], weight: weight)
        let ids = Set(opened.bases.map(\.id))
        XCTAssertTrue(ids.isSuperset(of: ["base:big/a", "base:big/b", "base:big", "base:small", "base:·root"]), "\(ids.sorted())")
        XCTAssertEqual(opened.baseByFile["big/top.txt"], "base:big", "the folder's own files stay on its island")
        XCTAssertEqual(opened.baseByFile["big/b/f3.txt"], "base:big/b")
        XCTAssertEqual(opened.baseByFile["small/s.txt"], "base:small", "other islands untouched")
        XCTAssertEqual(opened.baseByFile.count, tree.count, "every file still on exactly one island")
        let b = opened.bases.first { $0.id == "base:big/b" }
        XCTAssertEqual(b?.origin, .splitFromParent("big"))
        XCTAssertEqual(b?.loc, 12 * 30)
        XCTAssertEqual(BaseClustering.openFolders(opened, opened: ["big"], weight: weight).bases.map(\.id),
                       opened.bases.map(\.id), "re-opening an opened folder changes nothing")
    }

    func testOpeningIsRecursiveAndIgnoresStaleFolders() {
        let nested = BaseClustering.openFolders(plain, opened: ["big", "big/a"], weight: weight)
        let ids = Set(nested.bases.map(\.id))
        // big/a opened in turn reads like a top level: its lone `deep` folder is split straight into x and y (the
        // split-biggest rule), `deep` itself has no files of its own so no island, and a's own files stay on `big/a`.
        XCTAssertTrue(ids.isSuperset(of: ["base:big/a/deep/x", "base:big/a/deep/y", "base:big/a", "base:big/b"]), "\(ids.sorted())")
        XCTAssertFalse(ids.contains("base:big/a/deep"))
        XCTAssertEqual(nested.bases.first { $0.id == "base:big/a" }?.files.count, 12)
        // `big/a` is not an island until `big` is opened — alone it is stale and ignored.
        XCTAssertEqual(BaseClustering.openFolders(plain, opened: ["big/a", "nope"], weight: weight), plain)
    }

    // MARK: smaller repos infer their structure

    @MainActor
    func testASmallerRepoKeepsInferredIslandsAndNeverSplits() {
        let m = AppModel(defaults: ephemeralDefaults("folders-small"))
        m.repo = RepoModel(root: "/r", files: tree.map { FileEntry(path: $0.path, loc: $0.weight, bytes: 100) })
        XCTAssertFalse(m.usesStructuralPartition)
        let inferred = BaseClustering.cluster(m.codeGraph)
        XCTAssertEqual(m.basePartition, inferred, "coupling-aware clustering, not the folder mapping")
        m.openFolder("big")
        XCTAssertTrue(m.openedFolders.isEmpty && m.foldersChanging.isEmpty, "opening is a large-repo gesture only")
        XCTAssertNil(m.folder(ofIsland: "base:big"))
    }

    // MARK: a large repo, end to end

    /// 60,002 files in 26 top-level folders (enough to fill the island cap, so nothing auto-splits — like Chromium):
    /// `big` (40,001 files in 30 sub-folders + one direct file) and 25 small ones. With the call-graph limit lowered
    /// to 30,000, `big` is too large to enter and the others are not.
    @MainActor
    private func federation() -> AppModel {
        var entries: [FileEntry] = [FileEntry(path: "big/top.txt", loc: 7, bytes: 100)]
        for i in 0..<40_000 { entries.append(FileEntry(path: "big/s\(i % 30)/f\(i).txt", loc: 5 + i % 40, bytes: 100)) }
        for i in 0..<20_001 { entries.append(FileEntry(path: "o\(i % 25)/x\(i % 3)/f\(i).txt", loc: 3 + i % 20, bytes: 100)) }
        let m = AppModel(defaults: ephemeralDefaults("folders-fed"))
        m.renderDetail = .optimized   // this test is about the Optimized path: folders as shapes, streaming
        m.callGraphFileLimit = 30_000
        m.repo = RepoModel(root: "/r-fed", files: entries)
        XCTAssertTrue(m.usesStructuralPartition)
        return m
    }
    @MainActor
    private func waitUntil(_ cond: () -> Bool) async throws {
        let deadline = Date(timeIntervalSinceNow: 20)
        while !cond(), Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(cond())
    }

    @MainActor
    func testOpeningATooLargeIslandSplitsItAndClosingMergesBack() async throws {
        let m = federation()
        XCTAssertEqual(m.callScope(forIsland: "base:big"), .tooLarge(id: "base:big", files: 40_001))
        let before = m.memberFileOffsets()

        m.setBaseCollapsed("base:big", false)          // expanding a too-large island opens it
        try await waitUntil { m.openedFolders == ["big"] }
        let ids = Set(m.basePartition.bases.map(\.id))
        XCTAssertEqual(ids.filter { $0.hasPrefix("base:big/") }.count, 30, "one island per sub-folder")
        XCTAssertTrue(ids.contains("base:big"), "its direct file keeps an island")
        XCTAssertEqual(m.callScope(forIsland: "base:big/s3"), .notEntered(id: "base:big/s3"), "a sub-folder island can be entered")

        // The opened layout adopted from the background equals what the model computes from scratch.
        let reference = federation()
        reference.openFolder("big")
        try await waitUntil { reference.openedFolders == ["big"] }
        XCTAssertEqual(m.memberFileOffsets(), reference.memberFileOffsets())
        XCTAssertEqual(m.basePartition, reference.basePartition)

        m.closeFolder("big")
        try await waitUntil { m.openedFolders.isEmpty }
        XCTAssertFalse(m.basePartition.bases.contains { $0.id.hasPrefix("base:big/") })
        XCTAssertEqual(m.memberFileOffsets(), before, "closed: back to exactly the layout it had")
        XCTAssertTrue(AppActions(model: m).closeFolder("big").contains("not an opened folder"))
    }

    /// A too-large FLAT folder (no sub-folders) has nothing to split into: expanding it just shows its files.
    @MainActor
    func testATooLargeFlatFolderExpandsInsteadOfOpening() {
        var entries = (0..<40_001).map { FileEntry(path: "flat/f\($0).txt", loc: 3, bytes: 100) }
        for i in 0..<20_001 { entries.append(FileEntry(path: "o\(i % 25)/f\(i).txt", loc: 3, bytes: 100)) }
        let m = AppModel(defaults: ephemeralDefaults("folders-flat"))
        m.renderDetail = .optimized   // this test is about the Optimized path: folders as shapes, streaming
        m.callGraphFileLimit = 30_000
        m.repo = RepoModel(root: "/r-flat", files: entries)
        guard case .tooLarge = m.callScope(forIsland: "base:flat") else { return XCTFail("flat should be past the limit") }
        XCTAssertNil(m.openableFolder(ofIsland: "base:flat"))
        m.setBaseCollapsed("base:flat", false)
        XCTAssertTrue(m.openedFolders.isEmpty && m.foldersChanging.isEmpty)
        XCTAssertFalse(m.collapsedBasesForBuild.contains("base:flat"), "expanded — its files are shown")
    }
}
