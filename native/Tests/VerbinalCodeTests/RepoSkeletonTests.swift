import XCTest
import SwiftUI
import TestSupport
@testable import VerbinalCode

/// Tier 0: a huge repo's islands painted from git's index before the full load reads a single file. The parts —
/// the index reader, the skeleton builder, the decision to paint, the model's preview state — each pinned here;
/// `StructuralPartitionRealRepoTests` and the Chromium measurements behind `RepoSkeleton`'s comment cover scale.
final class RepoSkeletonTests: XCTestCase {

    // MARK: git's index → (path, size)

    private func block(_ path: String, size: Int) -> String {
        path + "\0" + "  ctime: 1789569039:280119776\n  mtime: 1789569039:280119776\n  dev: 16777233\tino: 27775454\n"
            + "  uid: 501\tgid: 20\n  size: \(size)\tflags: 0\n"
    }

    func testIndexEntriesParseGitsDebugListing() throws {
        let raw = block("a/b.swift", size: 1961) + block("dir with space/ü.md", size: 0)
            + block("a/b.swift", size: 5)        // a conflicted file's second index stage: kept once, first wins
        let entries = try XCTUnwrap(GitParse.indexEntries(raw))
        XCTAssertEqual(entries.map(\.path), ["a/b.swift", "dir with space/ü.md"])
        XCTAssertEqual(entries.map(\.size), [1961, 0])
        XCTAssertEqual(GitParse.indexEntries("")?.count, 0)
    }

    /// Strict: any block that is not git's fixed five lines means a format this parser does not know — nil, so
    /// the load falls back to normal instead of painting from misread sizes.
    func testIndexEntriesRejectAnUnexpectedShape() {
        XCTAssertNil(GitParse.indexEntries("a.swift\0  size: 3\tflags: 0\n"), "missing the ctime…uid lines")
        XCTAssertNil(GitParse.indexEntries(block("a.swift", size: 3).replacingOccurrences(of: "  size: 3", with: "  size: x")))
        XCTAssertNil(GitParse.indexEntries(String(block("a.swift", size: 3).dropLast())), "truncated mid-block")
        XCTAssertNil(GitParse.indexEntries("no-nul-terminator"))
    }

    /// Against a real repo: tracked files with their sizes, from the index alone. An untracked file is not in the
    /// index — the preview does not show it; the full load that follows does.
    func testIndexEntriesReadARealRepo() throws {
        let dir = try TempDir.make("verbinal-index-")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        XCTAssertEqual(TestGit.git(["init", "-q"], in: dir), 0)
        try FileManager.default.createDirectory(atPath: dir + "/src", withIntermediateDirectories: true)
        try String(repeating: "x", count: 1234).write(toFile: dir + "/src/a.swift", atomically: true, encoding: .utf8)
        try "hi".write(toFile: dir + "/README.md", atomically: true, encoding: .utf8)
        XCTAssertEqual(TestGit.git(["add", "."], in: dir), 0)
        try "later".write(toFile: dir + "/untracked.txt", atomically: true, encoding: .utf8)

        let entries = try XCTUnwrap(RepoLoader.indexEntries(root: dir))
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: entries.map { ($0.path, $0.size) }), ["README.md": 2, "src/a.swift": 1234])
        XCTAssertNil(RepoLoader.indexEntries(root: try TempDir.make("verbinal-index-nogit-")), "not a git repo → no preview")
    }

    // MARK: the skeleton

    private var entries: [(path: String, size: Int)] {
        var e: [(String, Int)] = []
        for i in 0..<60 { e.append(("big/f\(i).cc", 50_000)) }      // the dominant island
        for i in 0..<20 { e.append(("mid/f\(i).cc", 20_000)) }
        for i in 0..<5 { e.append(("small/f\(i).cc", 1_000)) }
        e += [("tiny/one.txt", 12), (".github/ci.yml", 400), ("README.md", 900)]
        return e
    }
    private let skip: (String) -> Bool = { AppModel.isExcluded($0, excludedDirs: [], includedDirs: []) }

    func testSkeletonIslandsAreTheStructuralPartitionOfTheIndex() {
        let sk = RepoSkeleton.build(root: "/r", entries: entries, isExcluded: skip)
        let kept = entries.filter { !skip($0.path) }
        XCTAssertEqual(sk.partition, BaseClustering.structural(files: kept.map { (path: $0.path, weight: $0.size) }))
        XCTAssertEqual(sk.fileCount, kept.count)
        XCTAssertFalse(sk.partition.bases.contains { $0.id == "base:.github" }, "the board's skip policy applies")
    }

    func testSkeletonDrawsEveryIslandAsANamedSlabAndNothingToPick() {
        let sk = RepoSkeleton.build(root: "/r", entries: entries, isExcluded: skip)
        let ids = Set(sk.partition.bases.map(\.id))
        XCTAssertEqual(Set(sk.board.plateCenters.keys), ids, "one slab per island — the 12-byte one included")
        XCTAssertEqual(sk.board.packageLabels.count, ids.count, "every island carries its name")
        XCTAssertTrue(sk.board.picks.isEmpty, "a preview has nothing to hover or select")
        XCTAssertTrue(sk.board.pickIsland.isEmpty)
        let width = { (id: String) in sk.board.plateBounds[id]?.w ?? 0 }
        XCTAssertGreaterThan(width("base:big"), width("base:mid"), "sized by share of the bytes")
        XCTAssertGreaterThan(width("base:mid"), width("base:small"))
    }

    func testSkeletonIsDeterministic() {
        let a = RepoSkeleton.build(root: "/r", entries: entries, isExcluded: skip)
        let b = RepoSkeleton.build(root: "/r", entries: entries.reversed(), isExcluded: skip)
        XCTAssertEqual(a.partition, b.partition)
        XCTAssertEqual(a.board.plateCenters, b.board.plateCenters, "input order never moves an island")
    }

    // MARK: when to paint, and the model's preview state

    func testPaintsOnlyWhenTheLoadEndsInAFederation() {
        XCTAssertTrue(AppModel.paintsSkeleton(indexedFiles: 500_000, fileCap: RepoLoader.noFileLimit, threshold: 60_000))
        XCTAssertFalse(AppModel.paintsSkeleton(indexedFiles: 500_000, fileCap: 6_000, threshold: 60_000), "a capped board is small")
        XCTAssertFalse(AppModel.paintsSkeleton(indexedFiles: 40_000, fileCap: RepoLoader.noFileLimit, threshold: 60_000))
        XCTAssertTrue(AppModel.paintsSkeleton(indexedFiles: 500_000, fileCap: 100_000, threshold: 60_000), "the cap still leaves a federation")
    }

    @MainActor
    func testPreviewIsGatedByLoadAndReplacedByTheRealRepo() throws {
        let m = AppModel(defaults: ephemeralDefaults("skeleton"))
        let sk = RepoSkeleton.build(root: "/r", entries: entries, isExcluded: skip)
        m.showSkeleton(sk, gen: m.loadGen - 1)
        XCTAssertNil(m.skeleton, "a superseded load's preview is dropped")
        m.showSkeleton(sk, gen: m.loadGen)
        XCTAssertEqual(m.skeleton?.root, "/r")
        XCTAssertTrue(RepoScaleNotices.isShowing(m), "the preview says what it is")

        let dir = try TempDir.make("verbinal-skeleton-")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        m.setRepo(RepoModel(root: dir, files: [FileEntry(path: "a.swift", loc: 1, bytes: 2)]), watch: false)
        XCTAssertNil(m.skeleton, "the real board replaces the preview")
    }

    @MainActor
    func testPreviewNoticeRenders() throws {
        let sk = RepoSkeleton.build(root: "/r", entries: entries, isExcluded: skip)
        guard SnapshotHost.renderPNG(VStack { SkeletonPreviewBanner(skeleton: sk); Spacer() },
                                     size: NSSize(width: 760, height: 120), to: "/tmp/verbinal-tier0-notice.png") != nil
        else { throw XCTSkip("host cannot rasterize a bitmap") }
    }
}
