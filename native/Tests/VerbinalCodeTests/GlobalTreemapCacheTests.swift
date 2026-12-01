import XCTest
import TestSupport
@testable import VerbinalCode

/// The whole-board treemap is computed once per file list (`AppModel.globalTreemap`) and handed to both the
/// offsets and the off-main scene build, instead of each recomputing it on every scene change. That is only a
/// valid optimisation if it changes nothing: same offsets, same board, and a cache that follows the file list
/// exactly — re-keyed by a skip edit or a noise-mode change, NOT by selection / overlay / collapse bumps.
final class GlobalTreemapCacheTests: XCTestCase {

    private func repo() -> RepoModel {
        var files: [FileEntry] = []
        for (d, n) in [("app/feature", 7), ("app/core", 5), ("lib/net", 6), ("lib/util", 3), ("docs", 2)] {
            for i in 0..<n { files.append(FileEntry(path: "\(d)/f\(i).ts", loc: 40 + i * 37, bytes: 900)) }
        }
        files.append(FileEntry(path: "README.md", loc: 12, bytes: 300))
        return RepoModel(root: "/r", files: files)
    }

    /// Position fingerprint over every instance + pick AABB — any drift in geometry changes it.
    private func fingerprint(_ b: BuiltBoard) -> [Double] {
        var fp = 0.0
        for (_, insts) in b.instancesByClass { for i in insts { let t = i.model.columns.3; fp += Double(t.x) * 3 + Double(t.y) * 5 + Double(t.z) * 7 } }
        for p in b.picks { fp += Double(p.mn.x + p.mn.z) * 11 + Double(p.mx.x + p.mx.z) * 13 }
        return [fp, Double(b.picks.count), Double(b.instancesByClass.values.reduce(0) { $0 + $1.count }), Double(b.segments.count)]
    }

    func testOffsetsAreIdenticalWithTheCachedCenters() {
        let r = repo()
        let p = BaseClustering.structural(files: r.files.map { (path: $0.path, weight: $0.loc) }, options: .init(maxBases: 6))
        let centers = GlobalTreemap(repo: r).centers
        XCTAssertEqual(BoardLayout.baseFileOffsets(repo: r, baseByFile: p.baseByFile, centers: centers),
                       BoardLayout.baseFileOffsets(repo: r, baseByFile: p.baseByFile))
        XCTAssertEqual(BoardLayout.plateFileOffsets(repo: r, centers: centers), BoardLayout.plateFileOffsets(repo: r))
        XCTAssertEqual(BoardLayout.galaxyFileOffsets(repo: r, functionsByFile: [:], externalRefs: [], centers: centers),
                       BoardLayout.galaxyFileOffsets(repo: r, functionsByFile: [:], externalRefs: []))
    }

    /// Islands (collapsed and expanded), plates, and the bare treemap: the board is byte-for-byte the same
    /// whether `BoardScene` computes the treemap or is handed it.
    func testSceneIsIdenticalWithTheCachedTreemap() {
        let r = repo()
        let tree = GlobalTreemap(repo: r)
        let p = BaseClustering.structural(files: r.files.map { (path: $0.path, weight: $0.loc) }, options: .init(maxBases: 6))
        let offs = BoardLayout.baseFileOffsets(repo: r, baseByFile: p.baseByFile) ?? [:]
        let ids = p.bases.map(\.id)
        let requests: [BoardBuildRequest] = [
            BoardBuildRequest(repo: r, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [], mode: .file),
            BoardBuildRequest(repo: r, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
                              offsets: BoardLayout.plateFileOffsets(repo: r) ?? [:], platesActive: true, mode: .file),
            BoardBuildRequest(repo: r, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
                              offsets: offs, platesActive: true, baseOf: p.baseByFile, mode: .file),
            BoardBuildRequest(repo: r, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
                              offsets: offs, platesActive: true, baseOf: p.baseByFile,
                              collapsedBases: Set(ids.prefix(2)), mode: .file),
        ]
        for (i, var req) in requests.enumerated() {
            let computed = BoardScene.build(req)
            req.globalTreemap = tree
            XCTAssertEqual(fingerprint(BoardScene.build(req)), fingerprint(computed), "request \(i)")
        }
    }

    /// A treemap of a DIFFERENT file list is never trusted — the build computes its own.
    func testAMismatchedTreemapIsIgnored() {
        let r = repo()
        let other = RepoModel(root: "/r", files: Array(r.files.dropLast()))
        XCTAssertTrue(GlobalTreemap(repo: r).matches(r))
        XCTAssertFalse(GlobalTreemap(repo: other).matches(r))
        var req = BoardBuildRequest(repo: r, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [], mode: .file)
        let truth = fingerprint(BoardScene.build(req))
        req.globalTreemap = GlobalTreemap(repo: other)
        XCTAssertEqual(fingerprint(BoardScene.build(req)), truth)
    }

    /// The cache follows the FILE LIST: a scene bump (selection, overlay, collapse) keeps it; a skip edit or a
    /// noise-mode change re-keys it, and the new treemap is of the new list.
    @MainActor
    func testTheModelsTreemapFollowsTheFileListNotSceneBumps() {
        let m = AppModel(defaults: ephemeralDefaults("treemap-cache"))
        m.repo = repo()
        let first = m.layoutInputs
        XCTAssertEqual(m.globalTreemap?.files.count, m.displayRepo?.files.count)

        m.sceneVersion += 1
        XCTAssertEqual(m.layoutInputs, first, "a scene bump does not touch the file list")

        m.importsByFile = ["app/core/f0.ts": [ImportSpec(module: "./f1", isExternal: false)]]   // analysis arriving
        m.functionsByFile = [:]
        XCTAssertEqual(m.layoutInputs, first, "nor does an analysis landing — the files are the same files")

        m.setDirExcluded("docs", true)
        XCTAssertNotEqual(m.layoutInputs, first, "a skip edit re-keys the cache")
        XCTAssertFalse(m.displayRepo?.files.contains { $0.path.hasPrefix("docs/") } ?? true)
        XCTAssertTrue(m.globalTreemap?.matches(m.displayRepo!) ?? false, "…and the treemap is of the new list")

        let beforeNoise = m.layoutInputs
        m.setNoiseDisplay(m.noiseDisplay == .real ? .hidden : .real)
        XCTAssertNotEqual(m.layoutInputs, beforeNoise, "a noise-mode change re-keys it too")
        XCTAssertTrue(m.globalTreemap?.matches(m.displayRepo!) ?? false)

        let beforeReload = m.layoutInputs
        m.repo = RepoModel(root: "/r", files: Array(repo().files.prefix(5)))   // a load / watcher batch
        XCTAssertNotEqual(m.layoutInputs, beforeReload, "a new file list re-keys it")
        XCTAssertEqual(m.globalTreemap?.files.count, m.displayRepo?.files.count)
    }
}
