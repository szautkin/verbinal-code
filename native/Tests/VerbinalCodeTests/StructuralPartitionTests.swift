import XCTest
import TestSupport
@testable import VerbinalCode

/// `BaseClustering.structural(files:)` — the structure-only partition huge repos and the Tier 0 skeleton use —
/// and the `DirectoryIndex` that prices its candidate partitions from directory totals.
///
/// The contract that matters: `structural` IS `cluster` on an edge-free graph. Both run the same
/// `splitAndPrune` + `materialize`; these pin that the inputs they derive (top dirs, child dirs, owned weights,
/// owners) agree, on fixtures shaped to exercise the split loop, the prune loop, the root catch-all and the
/// string-prefix trap. (On a real 506,894-file Chromium checkout the two were also compared and are equal.)
final class StructuralPartitionTests: XCTestCase {

    private func files(_ spec: [(String, Int)]) -> [FileEntry] { spec.map { FileEntry(path: $0.0, loc: $0.1, bytes: $0.1 * 20) } }

    private func clusterNoEdges(_ fs: [FileEntry], _ o: BaseClustering.Options = .default) -> BasePartition {
        BaseClustering.cluster(CodeGraph.build(repo: RepoModel(root: "/r", files: fs), functionsByFile: [:],
                                               importsByFile: [:], callEdges: [], externalRefs: []), options: o)
    }
    private func structural(_ fs: [FileEntry], _ o: BaseClustering.Options = .default) -> BasePartition {
        BaseClustering.structural(files: fs.map { (path: $0.path, weight: $0.loc) }, options: o)
    }

    // MARK: fixtures

    /// One dominant top dir with decoupled children → the split loop descends into it; small leftovers prune.
    private var splitting: [FileEntry] {
        var spec: [(String, Int)] = []
        for (dir, n) in [("app/feature/a", 6), ("app/feature/b", 6), ("app/feature/c", 5), ("app/core", 8), ("app/ui", 7)] {
            for i in 0..<n { spec.append(("\(dir)/f\(i).ts", 120)) }
        }
        spec += [("app/main.ts", 40), ("docs/readme.md", 30), ("tools/x/run.py", 15), ("tools/y/run.py", 15),
                 ("README.md", 10), ("package.json", 5)]
        return files(spec)
    }

    /// `a/b` vs `a/bc`: a string prefix that is NOT a directory prefix. `a/bc/x` must never land on `a/b`.
    private var prefixTrap: [FileEntry] {
        files([("a/b/one.ts", 300), ("a/b/two.ts", 300), ("a/bc/x.ts", 300), ("a/bc/y.ts", 300),
               ("a/bd/z.ts", 300), ("q/r.ts", 50)])
    }

    // MARK: structural ≡ cluster(edge-free graph)

    func testStructuralEqualsClusterOnAnEdgeFreeGraph() {
        for fs in [splitting, prefixTrap, files([("only.ts", 10)]), files([("a/x.ts", 1), ("b/y.ts", 1)])] {
            XCTAssertEqual(structural(fs), clusterNoEdges(fs), "fixture: \(fs.map(\.path))")
        }
        // Forcing a small island cap and a big minShare exercises both loops harder.
        let tight = BaseClustering.Options(minShare: 0.05, maxBases: 4)
        XCTAssertEqual(structural(splitting, tight), clusterNoEdges(splitting, tight))
        let wide = BaseClustering.Options(maxBases: 40)
        XCTAssertEqual(structural(splitting, wide), clusterNoEdges(splitting, wide))
    }

    func testStructuralSplitsTheDominantDirAndKeepsTheRootCatchAll() {
        let p = structural(splitting, .init(maxBases: 6))
        let ids = Set(p.bases.map(\.id))
        XCTAssertTrue(ids.contains("base:app/feature") || ids.contains("base:app/core"),
                      "the dominant top dir was split into its children: \(ids.sorted())")
        XCTAssertTrue(ids.contains(BaseClustering.rootBaseID), "loose root files keep a catch-all island")
        XCTAssertEqual(p.links, [], "structure only — callers bundle their own links")
        XCTAssertEqual(p.baseByFile.count, splitting.count, "every file is assigned exactly once")
    }

    func testPrefixTrapNeverAssignsAcrossSiblingDirs() {
        let p = structural(prefixTrap, .init(minShare: 0, maxBases: 10))
        XCTAssertEqual(p.baseByFile["a/bc/x.ts"], "base:a/bc")
        XCTAssertEqual(p.baseByFile["a/b/one.ts"], "base:a/b")
        XCTAssertEqual(DirectoryIndex.owner(of: "a/bc/x.ts", in: ["a/b"]), BaseClustering.rootBaseID,
                       "`a/b` is a string prefix of `a/bc/…`, not a directory prefix")
        XCTAssertEqual(DirectoryIndex.owner(of: "a/bc/x.ts", in: ["a", "a/bc"]), "base:a/bc", "deepest wins")
        XCTAssertEqual(DirectoryIndex.owner(of: "top.ts", in: ["a"]), BaseClustering.rootBaseID)
    }

    // MARK: DirectoryIndex

    func testDirectoryIndexShape() {
        let idx = DirectoryIndex(files: prefixTrap.map(\.path), weight: Dictionary(uniqueKeysWithValues: prefixTrap.map { ($0.path, $0.loc) }))
        XCTAssertEqual(idx.topDirs, ["a", "q"])
        XCTAssertEqual(idx.children(of: "a"), ["a/b", "a/bc", "a/bd"])
        XCTAssertEqual(idx.children(of: "a/b"), [])
        XCTAssertEqual(idx.subtree("a"), 1500)
        XCTAssertEqual(idx.subtree("a/bc"), 600)
        XCTAssertEqual(idx.totalWeight, 1550)
        XCTAssertEqual(idx.fileCount, 6)
    }

    /// `ownedWeight` must equal the brute-force per-file sum for ANY base set — including nested bases, bases
    /// with no files of their own, and partitions that leave files to the root — with an entry exactly for
    /// the owners of at least one file. Checked over many random base sets.
    func testOwnedWeightMatchesPerFileSumForRandomBaseSets() {
        let fs = splitting + files([("app/feature/a/deep/z.ts", 0), ("empty/sub/k.ts", 0)])   // zero-weight owners too
        let weight = Dictionary(uniqueKeysWithValues: fs.map { ($0.path, $0.loc) })
        let idx = DirectoryIndex(files: fs.map(\.path), weight: weight)
        var allDirs = Set<String>()
        for f in fs { var parts = f.path.split(separator: "/").dropLast().map(String.init); while !parts.isEmpty { allDirs.insert(parts.joined(separator: "/")); parts.removeLast() } }
        let dirs = allDirs.sorted()

        var rng = SplitMix(seed: 42)
        for _ in 0..<300 {
            let baseDirs = Set(dirs.filter { _ in rng.next() % 3 == 0 })
            var brute: [String: Int] = [:]
            for f in fs { brute[DirectoryIndex.owner(of: f.path, in: baseDirs), default: 0] += weight[f.path] ?? 0 }
            XCTAssertEqual(idx.ownedWeight(baseDirs), brute, "bases: \(baseDirs.sorted())")
        }
    }
}

// MARK: imports without a graph, and the federation path through AppModel

extension StructuralPartitionTests {

    /// `importEdges` resolves the same internal imports `fileEdges` does through a `CodeGraph` — JS relative
    /// specs, C quoted includes (includer's dir, then repo root), duplicate specs as weight — and drops what
    /// it drops: external specs, unresolvable ones, self-imports, and importers that are not known files.
    func testImportEdgesMatchTheGraphRoute() {
        let fs = files([("web/app.ts", 10), ("web/util.ts", 10), ("web/index.ts", 10),
                        ("net/socket.cc", 10), ("net/socket.h", 10), ("base/log.h", 10), ("base/log.cc", 10),
                        ("skipped/x.ts", 10)])
        let imports: [String: [ImportSpec]] = [
            "web/app.ts": [.init(module: "./util", isExternal: false), .init(module: "./util", isExternal: false),
                           .init(module: "react", isExternal: true), .init(module: "./missing", isExternal: false)],
            "web/index.ts": [.init(module: "./index", isExternal: false)],                       // self-import
            "net/socket.cc": [.init(module: "socket.h", isExternal: false),                      // includer's dir
                              .init(module: "base/log.h", isExternal: false),                     // repo root
                              .init(module: "vector", isExternal: true)],
            "base/log.cc": [.init(module: "base/log.h", isExternal: false)],
            "skipped/x.ts": [.init(module: "../web/util", isExternal: false)],                   // not a known file
        ]
        let known = Set(fs.map(\.path)).subtracting(["skipped/x.ts"])
        let g = CodeGraph.build(repo: RepoModel(root: "/r", files: fs.filter { known.contains($0.path) }),
                                functionsByFile: [:], importsByFile: imports, callEdges: [], externalRefs: [])
        func norm(_ es: [(from: String, to: String, w: Int)]) -> [String] { es.map { "\($0.from)>\($0.to)×\($0.w)" }.sorted() }
        let direct = BaseClustering.importEdges(imports, knownFiles: known)
        XCTAssertEqual(norm(direct), norm(BaseClustering.fileEdges(g, knownFiles: known).directed))
        XCTAssertEqual(norm(direct), ["base/log.cc>base/log.h×1", "net/socket.cc>base/log.h×1",
                                      "net/socket.cc>net/socket.h×1", "web/app.ts>web/util.ts×2"])
    }

    /// Past `aggregateAboveFiles` the model's islands come from `structural` and its links from the resolved
    /// imports — and they are the same islands a structure-only cluster of those files would draw.
    @MainActor
    func testAFederationUsesTheStructuralPartitionWithImportLinks() {
        let n = AppModel.aggregateAboveFiles + 1
        var entries: [FileEntry] = []
        entries.reserveCapacity(n)
        for i in 0..<n { entries.append(FileEntry(path: "d\(i % 30)/s\(i % 7)/f\(i).cc", loc: 10 + i % 50, bytes: 400)) }
        let m = AppModel(defaults: ephemeralDefaults("federation"))
        m.repo = RepoModel(root: "/r", files: entries)
        m.importsByFile = ["d0/s0/f0.cc": [.init(module: "d1/s1/f1.cc", isExternal: false)],
                           "d2/s2/f2.cc": [.init(module: "d1/s1/f1.cc", isExternal: false),
                                           .init(module: "d0/s0/f0.cc", isExternal: false)]]
        XCTAssertTrue(m.usesStructuralPartition)

        let p = m.basePartition
        let expected = BaseClustering.structural(files: entries.map { (path: $0.path, weight: $0.loc) })
        XCTAssertEqual(p.bases, expected.bases, "islands = the structure-only partition")
        XCTAssertEqual(p.baseByFile, expected.baseByFile)
        let links = Set(p.links.map { "\($0.from)>\($0.to)" })
        XCTAssertEqual(links, ["base:d0>base:d1", "base:d2>base:d1", "base:d2>base:d0"], "imports become island links")

        let small = AppModel(defaults: ephemeralDefaults("federation-small"))
        small.repo = RepoModel(root: "/r", files: Array(entries.prefix(500)))
        XCTAssertFalse(small.usesStructuralPartition, "an ordinary repo keeps coupling-aware clustering")
    }
}

// MARK: the per-importer resolution fast path

extension StructuralPartitionTests {
    /// The original resolver, verbatim in behaviour: split the importer's dir and the spec on "/" (dropping
    /// empty segments), apply `.`/`..`, join. The production path hoists the importer half out of the loop and
    /// short-circuits plain specs — it must give exactly these answers.
    private func referenceResolve(importer: String, spec: String, known: Set<String>) -> String? {
        func joined(_ base: [String], _ spec: String) -> String? {
            var parts = base
            for seg in spec.split(separator: "/") {
                switch seg { case ".": continue; case "..": if !parts.isEmpty { parts.removeLast() }; default: parts.append(String(seg)) }
            }
            let p = parts.joined(separator: "/"); return p.isEmpty ? nil : p
        }
        let dir = importer.split(separator: "/").dropLast().map(String.init)
        let isC = ["c", "h", "cc", "cpp", "hpp", "m", "mm"].contains((importer as NSString).pathExtension.lowercased())
        if isC {
            if let hit = joined(dir, spec), known.contains(hit) { return hit }
            if let hit = joined([], spec), known.contains(hit) { return hit }
            return nil
        }
        guard spec.hasPrefix("."), let base = joined(dir, spec) else { return nil }
        for ext in ["", ".ts", ".tsx", ".js", ".jsx", ".mjs", "/index.ts", "/index.tsx", "/index.js"] where known.contains(base + ext) { return base + ext }
        return nil
    }

    func testResolverFastPathMatchesTheReferenceOnFuzzedSpecs() {
        let known: Set<String> = ["a/b/x.h", "a/x.h", "x.h", "b/y.h", "a/b/c/z.h", "a/b/u.ts", "a/v.ts", "a/w/index.ts"]
        let importers = ["a/b/m.cc", "a/m.cc", "m.cc", "a/b/c/n.h", "a/b/p.ts", "a/q.ts"]
        let segs = ["a", "b", "c", "x.h", "y.h", "z.h", "u", "v", "w", ".", "..", ""]
        var rng = SplitMix(seed: 7)
        var checked = 0
        for _ in 0..<4000 {
            let n = 1 + Int(rng.next() % 4)
            var spec = (0..<n).map { _ in segs[Int(rng.next() % UInt64(segs.count))] }.joined(separator: "/")
            if rng.next() % 9 == 0 { spec = "/" + spec }
            if rng.next() % 9 == 0 { spec += "/" }
            for imp in importers {
                XCTAssertEqual(BaseClustering.resolveInternalImport(importer: imp, spec: spec, known: known),
                               referenceResolve(importer: imp, spec: spec, known: known), "importer \(imp) spec \(spec)")
                checked += 1
            }
        }
        XCTAssertEqual(checked, 24_000)
        XCTAssertTrue(BaseClustering.isPlainRelativePath("base/logging.h"))
        for odd in ["", "/x.h", "x/", "a//b", "./x.h", "a/../b", "."] { XCTAssertFalse(BaseClustering.isPlainRelativePath(odd), odd) }
    }
}

/// Deterministic RNG for the property test (no seeded RNG in the stdlib).
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
