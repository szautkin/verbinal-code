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
}
