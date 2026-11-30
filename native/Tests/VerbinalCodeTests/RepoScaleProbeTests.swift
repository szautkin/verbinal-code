import XCTest
@testable import VerbinalCode

/// Where does "show the WHOLE repo" actually break? Point `VERBINAL_SCALE_REPO` at a large checkout and
/// this times each stage at a ladder of file caps, so the ceiling is measured rather than guessed:
///
///   VERBINAL_SCALE_REPO=/path/to/chromium VERBINAL_SCALE_CAPS=6000,25000,100000 \
///     swift test -c release --filter RepoScaleProbeTests
///
/// Stages mirror what opening a repo runs: load (git listing + per-file stat/LOC), per-file extract
/// (FunctionExtractor + ImportExtractor), CodeGraph.build, BaseClustering.cluster, BoardScene.build.
/// Reports wall time + resident memory per stage. Release config matters — debug is several times slower.
final class RepoScaleProbeTests: XCTestCase {

    func testScaleLadder() throws {
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_SCALE_REPO"],
              FileManager.default.fileExists(atPath: root) else {
            throw XCTSkip("set VERBINAL_SCALE_REPO=<repo path> to run the scale probe")
        }
        let caps = (ProcessInfo.processInfo.environment["VERBINAL_SCALE_CAPS"] ?? "6000")
            .split(separator: ",").compactMap { Int($0) }
        print("=== REPO SCALE PROBE: \(root) ===")
        print(String(format: "%9s %9s %9s %9s %9s %9s %9s %9s",
                     ("cap" as NSString).utf8String!, ("files" as NSString).utf8String!,
                     ("load_s" as NSString).utf8String!, ("extract_s" as NSString).utf8String!,
                     ("graph_s" as NSString).utf8String!, ("clust_s" as NSString).utf8String!,
                     ("scene_s" as NSString).utf8String!, ("rss_MB" as NSString).utf8String!))

        for cap in caps {
            let tLoad = Date()
            guard let outcome = RepoLoader.loadOutcome(root: root, maxFiles: cap) else {
                XCTFail("could not load \(root)"); return
            }
            let repo = outcome.model
            let load = Date().timeIntervalSince(tLoad)

            let tEx = Date()
            // Mirror the analyzer: only files some extractor handles are opened at all.
            let analyzable = repo.files.filter {
                FunctionExtractor.handles(path: $0.path) || ImportExtractor.handles(path: $0.path)
            }
            var functionsByFile: [String: [FunctionSymbol]] = [:]
            var importsByFile: [String: [ImportSpec]] = [:]
            struct FE: Sendable { let path: String; let syms: [FunctionSymbol]; let imps: [ImportSpec] }
            let extracted: [FE] = ParallelMerge.map(analyzable) { f in
                guard let data = FileManager.default.contents(atPath: root + "/" + f.path), data.count < 1_500_000,
                      let content = String(data: data, encoding: .utf8) else { return FE(path: f.path, syms: [], imps: []) }
                return FE(path: f.path,
                          syms: FunctionExtractor.extract(path: f.path, content: content),
                          imps: ImportExtractor.extract(path: f.path, content: content))
            }
            for fe in extracted {
                if !fe.syms.isEmpty { functionsByFile[fe.path] = fe.syms }
                if !fe.imps.isEmpty { importsByFile[fe.path] = fe.imps }
            }
            let extract = Date().timeIntervalSince(tEx)
            print(String(format: "          extract: opened %d of %d files (%.0f%% skipped, no extractor)",
                         analyzable.count, repo.files.count,
                         100.0 * Double(repo.files.count - analyzable.count) / Double(max(1, repo.files.count))))

            // Call graph — the stage that used to SIGKILL. Needs bodies, so contents are held only for the
            // files that actually have functions (6% of a Chromium checkout).
            let tCG = Date()
            // Mirror the app: above `Analyzer.maxCallGraphFiles` no whole-repo call graph is built, and the
            // source lines it would need are never read either.
            let gated = repo.files.count > Analyzer.maxCallGraphFiles
            var contentsByFile: [String: [String]] = [:]
            let withFns = gated ? [] : functionsByFile.keys.sorted()
            for path in withFns {
                if let data = FileManager.default.contents(atPath: root + "/" + path), data.count < 1_500_000,
                   let text = String(data: data, encoding: .utf8) {
                    contentsByFile[path] = FunctionExtractor.maskedLines(text.components(separatedBy: "\n"), path: path)
                }
            }
            let callEdges = gated ? [] : CallGraph.extract(functionsByFile: functionsByFile, contentsByFile: contentsByFile)
            let callT = Date().timeIntervalSince(tCG)
            print(String(format: "          callgraph: %d edges in %.2fs  (rss %.0f MB)%@",
                         callEdges.count, callT, residentMB(),
                         (gated ? "   [SCALE-GATED: skipped]" : "") as NSString))

            let tG = Date()
            let graph = CodeGraph.build(repo: repo, functionsByFile: functionsByFile,
                                        importsByFile: importsByFile, callEdges: callEdges, externalRefs: [])
            let graphT = Date().timeIntervalSince(tG)

            let tC = Date()
            let partition = BaseClustering.cluster(graph)
            let clust = Date().timeIntervalSince(tC)

            // The global treemap runs over EVERY file even when every island is collapsed — measure how much
            // of an aggregated rebuild that alone accounts for.
            let tT = Date()
            let cells = TreemapLayout.compute(files: repo.files, rect: Rect(x: -50, z: -50, w: 100, d: 100))
            print(String(format: "          treemap: %d cells in %.2fs", cells.0.count, Date().timeIntervalSince(tT)))

            let tS = Date()
            let board = BoardScene.build(repo: repo, functionsByFile: functionsByFile,
                                         importsByFile: importsByFile, callEdges: [], externalRefs: [],
                                         platesActive: true,
                                         baseOf: partition.baseByFile, baseLinks: partition.links, mode: .file)
            let scene = Date().timeIntervalSince(tS)

            print(String(format: "%9d %9d %9.2f %9.2f %9.2f %9.2f %9.2f %9.0f",
                         cap, repo.files.count, load, extract, graphT, clust, scene, residentMB()))
            let instances = board.instancesByClass.values.reduce(0) { $0 + $1.count }
            // Aggregated build: every island collapsed to a bare slab — what `AppModel.autoAggregating`
            // feeds the renderer past the threshold.
            let tA = Date()
            let agg = BoardScene.build(repo: repo, functionsByFile: functionsByFile,
                                       importsByFile: importsByFile, callEdges: [], externalRefs: [],
                                       platesActive: true, baseOf: partition.baseByFile,
                                       baseLinks: partition.links,
                                       collapsedBases: Set(partition.bases.map(\.id)), mode: .file)
            let aggInstances = agg.instancesByClass.values.reduce(0) { $0 + $1.count }
            print(String(format: "          AGGREGATED: instances=%d (%.1f%% of full)  build=%.2fs",
                         aggInstances, 100.0 * Double(aggInstances) / Double(max(1, instances)),
                         Date().timeIntervalSince(tA)))
            print(String(format: "          nodes=%d  bases=%d  instances=%d  picks=%d  segments=%d",
                         graph.nodes.count, partition.bases.count, instances, board.picks.count, board.segments.count))
        }
    }

    private func residentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kerr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return kerr == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
    }
}
