import XCTest
@testable import VerbinalCode

/// Why a whole-repo load of a federated monorepo gets SIGKILLed in "Resolving call graph".
///
/// `CallGraph.edges(forFile:)` resolves a called name to ALL same-named functions when the calling file has
/// none of its own — the documented over-linking approximation. That is harmless when a name has a handful
/// of definitions and quadratic when it has thousands, which is exactly what a repo-of-repos produces: an
/// `Init` in `third_party/zlib` and an `Init` in `v8` are unrelated, but every call site links to both.
///
/// This COUNTS the edges that would be emitted without allocating them, so the blow-up can be measured on a
/// machine it would otherwise kill:
///
///   VERBINAL_SCALE_REPO=/path/to/chromium swift test -c release --filter CallGraphBlowUpTests
final class CallGraphBlowUpTests: XCTestCase {

    /// The cap in isolation: a call to a name with a huge definition set emits NOTHING (we cannot say which
    /// one is meant), while same-file resolution and ordinary cross-file resolution are untouched.
    func testFanOutCapDropsAmbiguousCrossFileCallsOnly() {
        let cap = CallGraph.maxCrossFileFanOut
        func sym(_ file: String, _ name: String) -> FunctionSymbol {
            FunctionSymbol(name: name, filePath: file, startLine: 1, endLine: 3, kind: .impure, isAsync: false, isExported: true)
        }
        // `ubiquitous` is defined in cap+1 files; `rare` in two. One caller references both.
        var functionsByFile: [String: [FunctionSymbol]] = [:]
        for i in 0...cap { functionsByFile["lib/u\(i).ts"] = [sym("lib/u\(i).ts", "ubiquitous")] }
        functionsByFile["lib/r0.ts"] = [sym("lib/r0.ts", "rare")]
        functionsByFile["lib/r1.ts"] = [sym("lib/r1.ts", "rare")]
        functionsByFile["app/caller.ts"] = [sym("app/caller.ts", "caller"), sym("app/caller.ts", "sibling")]

        let index = CallGraph.buildIndex(functionsByFile: functionsByFile)
        XCTAssertEqual(index.symbolsByName["ubiquitous"]?.count, cap + 1, "over the cap by exactly one")

        let body = ["function caller() {", "  ubiquitous(); rare(); sibling();", "}"]
        let edges = CallGraph.edges(forFile: "app/caller.ts",
                                    symbols: [functionsByFile["app/caller.ts"]![0]],
                                    contentsByFile: ["app/caller.ts": body], index: index)
        let targets = Set(edges.map(\.toID))
        XCTAssertTrue(targets.contains { $0.hasPrefix("app/caller.ts#sibling") }, "same-file call always resolves")
        XCTAssertEqual(targets.filter { $0.contains("#rare#") }.count, 2, "an ordinary cross-file name still fans out")
        XCTAssertTrue(targets.filter { $0.contains("#ubiquitous#") }.isEmpty,
                      "past the cap the name identifies nothing — emit no edge rather than \(cap + 1) of them")
    }

    /// Same-file resolution is exempt from the cap: a file that legitimately defines many overloads of one
    /// name still links within itself.
    func testSameFileResolutionIsNeverCapped() {
        let cap = CallGraph.maxCrossFileFanOut
        // Distinct `occurrence` values — `FunctionSymbol.id` is keyed on it, so same-named symbols in one
        // file are only distinct targets once it is set (which is what FunctionExtractor does).
        let many: [FunctionSymbol] = (0...cap).map { i in
            var s = FunctionSymbol(name: "over", filePath: "a.ts", startLine: i * 3 + 1, endLine: i * 3 + 2,
                                   kind: .impure, isAsync: false, isExported: true)
            s.occurrence = i
            return s
        }
        var functionsByFile: [String: [FunctionSymbol]] = ["a.ts": many]
        functionsByFile["a.ts"]!.append(FunctionSymbol(name: "caller", filePath: "a.ts", startLine: 900, endLine: 902,
                                                       kind: .impure, isAsync: false, isExported: true))
        let index = CallGraph.buildIndex(functionsByFile: functionsByFile)
        var lines = Array(repeating: "", count: 901)
        lines.append("  over();")
        let caller = functionsByFile["a.ts"]!.last!
        let edges = CallGraph.edges(forFile: "a.ts", symbols: [caller],
                                    contentsByFile: ["a.ts": lines], index: index)
        XCTAssertEqual(edges.count, cap + 1, "all \(cap + 1) same-file definitions stay linked")
    }

    func testMeasureFanOut() throws {
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_SCALE_REPO"],
              FileManager.default.fileExists(atPath: root) else {
            throw XCTSkip("set VERBINAL_SCALE_REPO=<repo path> to measure call-graph fan-out")
        }
        let repo = try XCTUnwrap(RepoLoader.loadOutcome(root: root, maxFiles: RepoLoader.noFileLimit)).model

        // Pass 1 — functions only; file contents are read and DROPPED so this pass stays bounded.
        struct FE: Sendable { let path: String; let syms: [FunctionSymbol] }
        let extracted: [FE] = ParallelMerge.map(repo.files) { f in
            guard let data = FileManager.default.contents(atPath: root + "/" + f.path), data.count < 1_500_000,
                  let content = String(data: data, encoding: .utf8) else { return FE(path: f.path, syms: []) }
            return FE(path: f.path, syms: FunctionExtractor.extract(path: f.path, content: content))
        }
        var functionsByFile: [String: [FunctionSymbol]] = [:]
        for fe in extracted where !fe.syms.isEmpty { functionsByFile[fe.path] = fe.syms }
        let index = CallGraph.buildIndex(functionsByFile: functionsByFile)
        let totalFunctions = functionsByFile.values.reduce(0) { $0 + $1.count }

        // Name multiplicity — how many definitions share one name.
        let multiplicities = index.symbolsByName.map { ($0.key, $0.value.count) }.sorted { $0.1 > $1.1 }
        let worst = multiplicities.prefix(12)

        print("=== CALL GRAPH FAN-OUT: \(root) ===")
        print("files=\(repo.files.count)  files-with-functions=\(functionsByFile.count)  functions=\(totalFunctions)")
        print("distinct names=\(index.symbolsByName.count)  qualifying(>=3 chars)=\(index.qualifyingNames.count)")
        print("worst name multiplicities:")
        for (name, n) in worst { print("  \(name)  ×\(n)") }

        // Pass 2 — on a bounded SAMPLE of files, count the edges `edges(forFile:)` would emit, against the
        // FULL index (so the fan-out is the real one), then scale to the whole repo. Counting instead of
        // inserting into a Set is what keeps this survivable.
        let sampleSize = 1500
        let withFns = functionsByFile.keys.sorted()
        let stride = max(1, withFns.count / sampleSize)
        let sample = Swift.stride(from: 0, to: withFns.count, by: stride).map { withFns[$0] }

        // Sweep a FAN-OUT CAP: when the cross-file fallback would resolve to more than K same-named
        // targets, we do not know which one is meant — emitting all K is noise, not information. Measure
        // what each K would cost so the cap is chosen from data.
        let caps = [8, 16, 32, 64, 128, Int.max]
        var cappedEdges = [Int: Int](uniqueKeysWithValues: caps.map { ($0, 0) })
        var sampledEdges = 0, sampledFns = 0, maxSingleFn = 0
        for path in sample {
            guard let data = FileManager.default.contents(atPath: root + "/" + path), data.count < 1_500_000,
                  let content = String(data: data, encoding: .utf8) else { continue }
            let lines = content.components(separatedBy: "\n")
            for fn in functionsByFile[path] ?? [] {
                sampledFns += 1
                guard let body = Self.bodyString(lines: lines, start: fn.startLine, end: fn.endLine) else { continue }
                var forThisFn = 0
                for name in CallGraph.calledNames(in: body, qualifyingNames: index.qualifyingNames) {
                    guard let targets = index.symbolsByName[name] else { continue }
                    let sameFile = targets.filter { $0.filePath == fn.filePath }
                    let n = sameFile.isEmpty ? targets.count : sameFile.count
                    forThisFn += n
                    // Same-file resolution is always kept — it is unambiguous. Only the cross-file
                    // fallback is subject to the cap.
                    for k in caps where sameFile.isEmpty ? n <= k : true { cappedEdges[k]! += n }
                }
                sampledEdges += forThisFn
                maxSingleFn = max(maxSingleFn, forThisFn)
            }
        }

        let perFunction = Double(sampledEdges) / Double(max(1, sampledFns))
        let projected = perFunction * Double(totalFunctions)
        // A CallEdge is two String ids; even at a conservative 80 bytes each inside a Set, the total is the
        // number that matters for whether the process survives.
        let projectedGB = projected * 80 / 1_073_741_824
        print(String(format: "sample: files=%d functions=%d edges=%d  → %.1f edges/function (worst single fn: %d)",
                     sample.count, sampledFns, sampledEdges, perFunction, maxSingleFn))
        print(String(format: "PROJECTED WHOLE-REPO EDGES ≈ %.0f  (≈ %.1f GB at 80 B/edge)", projected, projectedGB))
        print("fan-out cap sweep (projected whole-repo edges):")
        for k in caps {
            let per = Double(cappedEdges[k]!) / Double(max(1, sampledFns))
            let proj = per * Double(totalFunctions)
            let label = k == Int.max ? "none" : String(k)
            print(String(format: "  cap=%-5@  %7.1f edges/fn  → %12.0f edges  (%.2f GB)",
                         label as NSString, per, proj, proj * 80 / 1_073_741_824))
        }

        XCTAssertGreaterThan(totalFunctions, 0, "the repo should yield some functions")
    }

    /// Mirrors `CallGraph.bodyString` (private) so the probe needs no production visibility change.
    private static func bodyString(lines: [String], start: Int, end: Int) -> String? {
        guard !lines.isEmpty else { return nil }
        let lower = max(0, start - 1)
        let upper = min(lines.count, end)
        guard lower < upper else { return nil }
        return lines[lower..<upper].joined(separator: "\n")
    }
}
