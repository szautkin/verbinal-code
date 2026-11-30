import XCTest
@testable import VerbinalCode

/// Isolates the edge-dedup dictionary in `CodeGraph.build`: interpolated `"from|to|kind"` String key vs the
/// `EdgeKey` struct that replaced it. A whole-repo Chromium graph feeds ~10M call edges through this loop, so
/// a constant-factor difference here is minutes of wall time.
///
///   PERF=1 swift test -c release --filter EdgeKeyBenchTests
final class EdgeKeyBenchTests: XCTestCase {

    private struct EdgeKey: Hashable { let from: String; let to: String; let kind: EdgeKind }

    func testCompareKeyStrategies() throws {
        guard ProcessInfo.processInfo.environment["PERF"] == "1" else {
            throw XCTSkip("opt-in benchmark — set PERF=1")
        }
        let n = Int(ProcessInfo.processInfo.environment["BENCH_EDGES"] ?? "") ?? 2_000_000

        // Ids shaped like the real ones: "some/dir/file.ts#functionName#0", ~35-45 chars.
        var froms: [String] = [], tos: [String] = []
        froms.reserveCapacity(n); tos.reserveCapacity(n)
        for i in 0..<n {
            froms.append("src/module\(i % 4000)/file\(i % 40000).ts#handler\(i % 97)#0")
            tos.append("src/module\(i % 3000)/other\(i % 30000).ts#target\(i % 89)#0")
        }

        var stringMS = 0.0, structMS = 0.0
        do {
            let t = Date()
            var d: [String: Int] = [:]
            for i in 0..<n {
                let k = "\(froms[i])|\(tos[i])|calls"
                d[k] = (d[k] ?? 0) + 1
            }
            stringMS = Date().timeIntervalSince(t) * 1000
            print("String key : \(d.count) entries in \(Int(stringMS)) ms")
        }
        do {
            let t = Date()
            var d: [EdgeKey: Int] = [:]
            for i in 0..<n {
                let k = EdgeKey(from: froms[i], to: tos[i], kind: .calls)
                d[k] = (d[k] ?? 0) + 1
            }
            structMS = Date().timeIntervalSince(t) * 1000
            print("Struct key : \(d.count) entries in \(Int(structMS)) ms")
        }
        print(String(format: "ratio struct/string = %.2f×", structMS / max(0.001, stringMS)))
    }

    /// `CodeGraph.build` groups every edge into `outByNode` / `inByNode` with
    /// `dict[key, default: []].append(e)`. If that is not an in-place `_modify` the array is copied on every
    /// append — O(edges × degree) — which a skewed graph turns quadratic. Run two sizes: linear scaling means
    /// the pattern is fine, superlinear means this is the whole-repo bottleneck.
    func testAdjacencyGroupingScaling() throws {
        guard ProcessInfo.processInfo.environment["PERF"] == "1" else {
            throw XCTSkip("opt-in benchmark — set PERF=1")
        }
        func run(_ n: Int, hubs: Int) -> Double {
            // `hubs` distinct targets ⇒ average in-degree n/hubs. Few hubs = the skew a real graph has.
            var edges: [GraphEdge] = []
            edges.reserveCapacity(n)
            for i in 0..<n {
                edges.append(GraphEdge(from: "src/f\(i % 50000).ts#fn\(i % 91)#0",
                                       to: "src/t\(i % hubs).ts#target\(i % 7)#0", kind: .calls, weight: 1))
            }
            let t = Date()
            var outByNode: [String: [GraphEdge]] = [:]
            var inByNode: [String: [GraphEdge]] = [:]
            for e in edges { outByNode[e.from, default: []].append(e); inByNode[e.to, default: []].append(e) }
            let ms = Date().timeIntervalSince(t) * 1000
            print("  n=\(n) hubs=\(hubs) → \(Int(ms)) ms  (out=\(outByNode.count) in=\(inByNode.count))")
            return ms
        }
        print("adjacency grouping, SKEWED (few hubs ⇒ long per-node arrays):")
        let a = run(500_000, hubs: 50)
        let b = run(1_000_000, hubs: 50)
        print(String(format: "  2× the edges → %.2f× the time%@", b / max(0.001, a),
                     (b / max(0.001, a) > 3 ? "   <<< SUPERLINEAR" : "") as NSString))
        print("adjacency grouping, FLAT (many targets ⇒ short arrays):")
        let c = run(500_000, hubs: 50_000)
        let d = run(1_000_000, hubs: 50_000)
        print(String(format: "  2× the edges → %.2f× the time", d / max(0.001, c)))
    }

    /// `CodeGraph.build` itself, at two edge counts. Whole-repo Chromium feeds it ~10M call edges and it took
    /// 627 s — 140× the 4.4 s it takes with no call edges. If this scales superlinearly the cause is inside
    /// build, not in the edge count.
    func testCodeGraphBuildScaling() throws {
        guard ProcessInfo.processInfo.environment["PERF"] == "1" else {
            throw XCTSkip("opt-in benchmark — set PERF=1")
        }
        func run(_ edgeCount: Int) -> Double {
            let fileCount = 20_000
            let files = (0..<fileCount).map {
                FileEntry(path: "src/m\($0 % 500)/f\($0).ts", loc: 120, bytes: 2400)
            }
            var functionsByFile: [String: [FunctionSymbol]] = [:]
            for f in files {
                functionsByFile[f.path] = (0..<8).map { i in
                    var s = FunctionSymbol(name: "fn\(i)", filePath: f.path, startLine: i * 10 + 1,
                                           endLine: i * 10 + 8, kind: .impure, isAsync: false, isExported: true)
                    s.occurrence = 0
                    return s
                }
            }
            let ids = functionsByFile.keys.sorted().flatMap { functionsByFile[$0]!.map(\.id) }
            var callEdges: [CallEdge] = []
            callEdges.reserveCapacity(edgeCount)
            for i in 0..<edgeCount {
                callEdges.append(CallEdge(fromID: ids[i % ids.count], toID: ids[(i * 7919) % ids.count]))
            }
            let repo = RepoModel(root: "/r", files: files)
            let t = Date()
            _ = CodeGraph.build(repo: repo, functionsByFile: functionsByFile, importsByFile: [:],
                                callEdges: callEdges, externalRefs: [])
            let ms = Date().timeIntervalSince(t) * 1000
            print("  callEdges=\(edgeCount) → \(Int(ms)) ms")
            return ms
        }
        print("CodeGraph.build scaling:")
        let a = run(250_000)
        let b = run(500_000)
        let c = run(1_000_000)
        print(String(format: "  250k→500k: %.2f×   500k→1M: %.2f×%@", b / max(0.001, a), c / max(0.001, b),
                     (c / max(0.001, b) > 3 ? "   <<< SUPERLINEAR" : "") as NSString))
    }
}
