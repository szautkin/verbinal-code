import XCTest
@testable import VerbinalCode

/// The federation path against a REAL huge checkout (env-gated, like `RealRepoIncludeTests`):
///
///   VERBINAL_SCALE_REPO=/path/to/chromium swift test -c release --filter StructuralPartitionRealRepoTests
///
/// A repo past `AppModel.aggregateAboveFiles` takes its islands from `BaseClustering.structural` and its links
/// from `importEdges` + `bundleLinks`, skipping the per-file `CodeGraph`. That is only sound if it draws what the
/// graph route would have drawn. Measured on Chromium (506,894 files, 1.17M resolved includes), 2026-11-30:
/// identical bases and identical links (565, weights included); 3.7 s against 13.3 s.
final class StructuralPartitionRealRepoTests: XCTestCase {
    func testFederationPathMatchesTheGraphRoute() throws {
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_SCALE_REPO"] else {
            throw XCTSkip("set VERBINAL_SCALE_REPO=<large repo> to compare the federation path with the graph route")
        }
        let repo = try XCTUnwrap(RepoLoader.loadOutcome(root: root, maxFiles: RepoLoader.noFileLimit)?.model)
        let analyzable = repo.files.filter { ImportExtractor.handles(path: $0.path) }
        struct FI: Sendable { let path: String; let imps: [ImportSpec] }
        let extracted: [FI] = ParallelMerge.map(analyzable) { f in
            guard let d = FileManager.default.contents(atPath: root + "/" + f.path), d.count < SourceRead.maxAnalyzedBytes,
                  let s = String(data: d, encoding: .utf8) else { return FI(path: f.path, imps: []) }
            return FI(path: f.path, imps: ImportExtractor.extract(path: f.path, content: s))
        }
        var imports: [String: [ImportSpec]] = [:]
        for e in extracted where !e.imps.isEmpty { imports[e.path] = e.imps }

        var t = Date()
        let structural = BaseClustering.structural(files: repo.files.map { (path: $0.path, weight: $0.loc) })
        let edges = BaseClustering.importEdges(imports, knownFiles: Set(repo.files.map(\.path)))
        let links = BaseClustering.bundleLinks(edges, assignment: structural.baseByFile)
        let federation = Date().timeIntervalSince(t)

        t = Date()
        let graph = CodeGraph.build(repo: repo, functionsByFile: [:], importsByFile: imports, callEdges: [], externalRefs: [])
        let clustered = BaseClustering.cluster(graph)
        let graphRoute = Date().timeIntervalSince(t)
        print(String(format: "[federation] %d files: structural+imports %.2fs (%d edges, %d links) vs graph route %.2fs",
                     repo.files.count, federation, edges.count, links.count, graphRoute))

        XCTAssertEqual(structural.bases, clustered.bases, "same islands")
        XCTAssertEqual(structural.baseByFile, clustered.baseByFile)
        XCTAssertEqual(links, clustered.links, "same links, weights included")
    }
}
