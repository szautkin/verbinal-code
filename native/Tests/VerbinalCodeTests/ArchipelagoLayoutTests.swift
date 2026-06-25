import XCTest
@testable import VerbinalCode

/// Phase C — archipelago layout. With `baseOf` (the clustering's file→base map) + base-keyed offsets,
/// `BoardScene.build` renders ONE octagon island slab per base, spatially separated — even when the whole
/// repo is a single top-level module (`src/`), which the old module-keyed plates would draw as one slab.
/// Device-free: asserts the BuiltBoard, not pixels, so it runs in CI without a GPU.
final class ArchipelagoLayoutTests: XCTestCase {
    private func mkFn(_ file: String) -> FunctionSymbol {
        FunctionSymbol(name: "fn", filePath: file, startLine: 1, endLine: 30, kind: .impure, isAsync: false, isExported: true)
    }

    func testArchipelagoRendersSeparatedOctagonIslandsPerBase() throws {
        // One top-level module `src`, two cohesive-but-mutually-decoupled subtrees → clustering → 2 bases.
        var files: [FileEntry] = []
        for d in ["src/alpha", "src/beta"] { for j in 1...3 { files.append(FileEntry(path: "\(d)/f\(j).ts", loc: 300, bytes: 6000)) } }
        let repo = RepoModel(root: "/r", files: files)
        let byFile = Dictionary(grouping: files.map { mkFn($0.path) }, by: { $0.filePath })
        let id: (String) -> String = { "\($0)#fn#0" }
        let calls = [   // intra-subtree calls (cohesion); NO cross-subtree calls (decoupled).
            CallEdge(fromID: id("src/alpha/f1.ts"), toID: id("src/alpha/f2.ts")),
            CallEdge(fromID: id("src/alpha/f2.ts"), toID: id("src/alpha/f3.ts")),
            CallEdge(fromID: id("src/beta/f1.ts"), toID: id("src/beta/f2.ts")),
            CallEdge(fromID: id("src/beta/f2.ts"), toID: id("src/beta/f3.ts")),
        ]
        let graph = CodeGraph.build(repo: repo, functionsByFile: byFile, importsByFile: [:], callEdges: calls, externalRefs: [])
        let partition = BaseClustering.cluster(graph)
        XCTAssertEqual(partition.bases.count, 2, "src split into alpha + beta islands (deeper than top-level module)")

        let offs = try XCTUnwrap(BoardLayout.baseFileOffsets(repo: repo, baseByFile: partition.baseByFile),
                                 "base offsets separate the islands")
        let board = BoardScene.build(repo: repo, functionsByFile: byFile, importsByFile: [:], callEdges: calls,
                                     externalRefs: [], offsets: offs, platesActive: true,
                                     baseOf: partition.baseByFile, mode: .file)

        // One plate per base, both octagons (the default foundational base) — NOT one shared `src` slab.
        XCTAssertEqual(board.plateBounds.count, 2, "one island plate per base")
        XCTAssertEqual(Set(board.plateBounds.keys), ["base:src/alpha", "base:src/beta"], "plates keyed by base, not module")
        XCTAssertEqual(board.instancesByClass[.octagon]?.count, 2, "two octagon island slabs, by default")

        // The two islands have disjoint footprints (genuinely separated, not stacked over a shared board).
        let a = try XCTUnwrap(board.plateBounds["base:src/alpha"])
        let b = try XCTUnwrap(board.plateBounds["base:src/beta"])
        let disjoint = (a.x + a.w <= b.x) || (b.x + b.w <= a.x) || (a.z + a.d <= b.z) || (b.z + b.d <= a.z)
        XCTAssertTrue(disjoint, "islands do not overlap: \(a) vs \(b)")
    }

    /// Without `baseOf` the same plates build keys by top-level module → ONE `src` slab (the old behavior is
    /// intact; bases mode is purely additive).
    func testNoBaseOfKeepsSingleModulePlate() {
        var files: [FileEntry] = []
        for d in ["src/alpha", "src/beta"] { for j in 1...3 { files.append(FileEntry(path: "\(d)/f\(j).ts", loc: 300, bytes: 6000)) } }
        let repo = RepoModel(root: "/r", files: files)
        let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                     externalRefs: [], platesActive: true, mode: .file)
        XCTAssertEqual(board.plateBounds.count, 1, "no baseOf → one plate for the single top-level module src")
        XCTAssertEqual(Set(board.plateBounds.keys), ["src"])
    }

    /// Phase D: a cross-base dependency renders as a bundled `.base` ribbon between the two islands —
    /// tagged distinctly from the file-level `.calls` arcs (so it can be decluttered independently), and
    /// absent when no baseLinks are supplied.
    func testInterBaseLinksBundleAsBaseSegments() {
        let files = ["mod_a/f1", "mod_a/f2", "mod_b/f1", "mod_b/f2"].map { FileEntry(path: $0 + ".ts", loc: 300, bytes: 6000) }
        let repo = RepoModel(root: "/r", files: files)
        let byFile = Dictionary(grouping: files.map { mkFn($0.path) }, by: { $0.filePath })
        let id: (String) -> String = { "\($0).ts#fn#0" }
        let calls = [
            CallEdge(fromID: id("mod_a/f1"), toID: id("mod_a/f2")),   // intra a
            CallEdge(fromID: id("mod_b/f1"), toID: id("mod_b/f2")),   // intra b
            CallEdge(fromID: id("mod_a/f1"), toID: id("mod_b/f1")),   // cross a → b (one inter-base link)
        ]
        let graph = CodeGraph.build(repo: repo, functionsByFile: byFile, importsByFile: [:], callEdges: calls, externalRefs: [])
        let p = BaseClustering.cluster(graph)
        XCTAssertEqual(p.bases.count, 2)
        XCTAssertEqual(p.links.count, 1, "one cross-base link a → b")
        let offs = BoardLayout.baseFileOffsets(repo: repo, baseByFile: p.baseByFile) ?? [:]
        func build(_ links: [BaseLink]) -> BuiltBoard {
            BoardScene.build(repo: repo, functionsByFile: byFile, importsByFile: [:], callEdges: calls,
                             externalRefs: [], offsets: offs, platesActive: true,
                             baseOf: p.baseByFile, baseLinks: links, mode: .file)
        }
        let withLinks = build(p.links), noLinks = build([])
        XCTAssertGreaterThanOrEqual(withLinks.segmentsByKind[.base]?.count ?? 0, 7, "the link emits a bezier ribbon bundle")
        XCTAssertTrue((noLinks.segmentsByKind[.base] ?? []).isEmpty, "no baseLinks → no base segments")
        // The base bundle did NOT leak into the .calls slice — the file-level arcs are unchanged.
        XCTAssertEqual(withLinks.segmentsByKind[.calls]?.count, noLinks.segmentsByKind[.calls]?.count)
    }

    /// Phase E2 — layering diagnostic: an inner→outer link (the hub depending on a feature) renders RED as a
    /// layering violation, while the healthy feature→hub links render cool.
    func testBaseLinkLayeringColors() {
        let files = ["baseA/f", "baseB/f", "hub/f"].map { FileEntry(path: $0 + ".ts", loc: 100, bytes: 2000) }
        let repo = RepoModel(root: "/r", files: files)
        let baseOf = ["baseA/f.ts": "base:baseA", "baseB/f.ts": "base:baseB", "hub/f.ts": "base:hub"]
        let links = [
            BaseLink(from: "base:baseA", to: "base:hub", weight: 3),   // inward → core (healthy)
            BaseLink(from: "base:baseB", to: "base:hub", weight: 2),   // inward → core (healthy)
            BaseLink(from: "base:hub", to: "base:baseA", weight: 1),   // inner → outer (VIOLATION)
        ]
        let offs = BoardLayout.baseFileOffsets(repo: repo, baseByFile: baseOf) ?? [:]
        let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true,
                                     baseOf: baseOf, baseLinks: links, mode: .file)
        let segs = board.segmentsByKind[.base] ?? []
        XCTAssertFalse(segs.isEmpty)
        let hasRed = segs.contains { $0.color.x > 0.6 && $0.color.y < 0.4 && $0.color.z < 0.4 }
        let hasCool = segs.contains { $0.color.z > $0.color.x }   // teal: blue dominates red
        XCTAssertTrue(hasRed, "the inner→outer hub→baseA link is red (layering violation)")
        XCTAssertTrue(hasCool, "the feature→hub links are cool (inward / healthy)")
    }

    /// Phase E3 — LOD: collapsing a base hides its member file/function glyphs (the geometry win) while its
    /// octagon slab and the other islands stay intact.
    func testCollapsedBaseHidesGlyphsButKeepsSlab() {
        var files: [FileEntry] = []
        for d in ["src/alpha", "src/beta"] { for j in 1...3 { files.append(FileEntry(path: "\(d)/f\(j).ts", loc: 300, bytes: 6000)) } }
        let repo = RepoModel(root: "/r", files: files)
        let byFile = Dictionary(grouping: files.map { mkFn($0.path) }, by: { $0.filePath })
        let id: (String) -> String = { "\($0)#fn#0" }
        let calls = [
            CallEdge(fromID: id("src/alpha/f1.ts"), toID: id("src/alpha/f2.ts")),
            CallEdge(fromID: id("src/beta/f1.ts"), toID: id("src/beta/f2.ts")),
        ]
        let p = BaseClustering.cluster(CodeGraph.build(repo: repo, functionsByFile: byFile, importsByFile: [:], callEdges: calls, externalRefs: []))
        let offs = BoardLayout.baseFileOffsets(repo: repo, baseByFile: p.baseByFile) ?? [:]
        func build(_ collapsed: Set<String>) -> BuiltBoard {
            BoardScene.build(repo: repo, functionsByFile: byFile, importsByFile: [:], callEdges: calls,
                             externalRefs: [], offsets: offs, platesActive: true,
                             baseOf: p.baseByFile, collapsedBases: collapsed, mode: .file)
        }
        func total(_ b: BuiltBoard) -> Int { b.instancesByClass.values.reduce(0) { $0 + $1.count } }
        let expanded = build([])
        let collapsed = build(["base:src/alpha"])
        // Both islands keep their two octagon slabs…
        XCTAssertEqual(expanded.plateBounds.count, 2)
        XCTAssertEqual(collapsed.plateBounds.count, 2)
        XCTAssertEqual(collapsed.instancesByClass[.octagon]?.count, 2, "both island slabs remain")
        // …but collapsing alpha drops its file glyphs → strictly fewer instances + no surface picks for alpha files.
        XCTAssertLessThan(total(collapsed), total(expanded), "collapsed base's member glyphs are hidden")
        let alphaSurface = collapsed.picks.contains {
            if case .file(let path) = $0.target, path.hasPrefix("src/alpha/"), !$0.backdrop { return true }
            return false
        }
        XCTAssertFalse(alphaSurface, "no surface pick for a collapsed base's files")
    }
}
