import XCTest
@testable import VerbinalCode

/// Optional real-repo clustering validation (E4). Point `VERBINAL_REAL_REPO` at a checkout and this runs the
/// SAME per-file extraction the app's `Analyzer` uses (FunctionExtractor + ImportExtractor + CallGraph),
/// builds the CodeGraph, clusters it, and prints the base partition — so the clustering defaults can be
/// judged and tuned on actual code. Skips when the env var is unset, so CI / other machines are unaffected.
final class RealRepoClusteringTests: XCTestCase {
    func testRealRepoClustering() throws {
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_REAL_REPO"],
              FileManager.default.fileExists(atPath: root) else {
            throw XCTSkip("set VERBINAL_REAL_REPO=<repo path> to run the real-repo clustering validation")
        }
        let repo = try XCTUnwrap(RepoLoader.load(root: root), "could not load a repo at \(root)")

        // ── Per-file extraction (mirrors Analyzer.run) ──
        var functionsByFile: [String: [FunctionSymbol]] = [:]
        var importsByFile: [String: [ImportSpec]] = [:]
        var contentsByFile: [String: [String]] = [:]
        for f in repo.files {
            guard let data = FileManager.default.contents(atPath: root + "/" + f.path), data.count < 1_500_000,
                  let content = String(data: data, encoding: .utf8) else { continue }
            let syms = FunctionExtractor.extract(path: f.path, content: content)
            if !syms.isEmpty { functionsByFile[f.path] = syms }
            let imps = ImportExtractor.extract(path: f.path, content: content)
            if !imps.isEmpty { importsByFile[f.path] = imps }
            contentsByFile[f.path] = content.components(separatedBy: "\n")
        }
        var maskedByFile: [String: [String]] = [:]
        for key in functionsByFile.keys { maskedByFile[key] = FunctionExtractor.maskedLines(contentsByFile[key] ?? [], path: key) }
        let index = CallGraph.buildIndex(functionsByFile: functionsByFile)
        var callEdges: [CallEdge] = []
        for key in functionsByFile.keys.sorted() {
            callEdges += CallGraph.edges(forFile: key, symbols: functionsByFile[key] ?? [], contentsByFile: maskedByFile, index: index)
        }

        let graph = CodeGraph.build(repo: repo, functionsByFile: functionsByFile, importsByFile: importsByFile, callEdges: callEdges, externalRefs: [])
        let p = BaseClustering.cluster(graph)

        let fnCount = functionsByFile.values.reduce(0) { $0 + $1.count }
        let impCount = importsByFile.values.reduce(0) { $0 + $1.count }
        print("=== REAL REPO CLUSTERING: \(root) ===")
        print("files=\(repo.files.count) functions=\(fnCount) callEdges=\(callEdges.count) imports=\(impCount)")
        print("bases=\(p.bases.count) hubs=\(p.bases.filter { $0.isHub }.count):")
        for b in p.bases.sorted(by: { $0.loc > $1.loc }) {
            print("  \(b.rootPath ?? b.name)  files=\(b.files.count) loc=\(b.loc)\(b.isHub ? "   <<< HUB" : "")")
        }
        print("top inter-base links:")
        for l in p.links.sorted(by: { $0.weight > $1.weight }).prefix(18) {
            print("  \(l.from)  ->  \(l.to)   w=\(l.weight)")
        }
        // A real code repo should split into a non-trivial, deterministic archipelago.
        XCTAssertGreaterThanOrEqual(p.bases.count, 3, "a real repo clusters into several islands")
        XCTAssertEqual(BaseClustering.cluster(graph), p, "clustering is deterministic on real input")

        // With the "Skip directories" feature applied to the obvious non-code top-level dirs → a cleaner,
        // code-only archipelago (the same filter AppModel.analysisRepo applies).
        let skip = ProcessInfo.processInfo.environment["VERBINAL_SKIP_DIRS"]?.split(separator: ",").map(String.init) ?? []
        if !skip.isEmpty {
            let kept = RepoModel(root: repo.root, files: repo.files.filter { f in !skip.contains { f.path == $0 || f.path.hasPrefix($0 + "/") } })
            let pf = BaseClustering.cluster(CodeGraph.build(repo: kept, functionsByFile: functionsByFile, importsByFile: importsByFile, callEdges: callEdges, externalRefs: []))
            print("=== with \(skip.count) dirs skipped → bases=\(pf.bases.count) hubs=\(pf.bases.filter { $0.isHub }.count) ===")
            for b in pf.bases.sorted(by: { $0.loc > $1.loc }) {
                print("  \(b.rootPath ?? b.name)  files=\(b.files.count) loc=\(b.loc)\(b.isHub ? "   <<< HUB" : "")")
            }
        }
    }
}
