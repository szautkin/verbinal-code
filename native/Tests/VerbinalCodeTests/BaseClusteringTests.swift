import XCTest
@testable import VerbinalCode

/// Tier-1 base clustering: a miniature of the glaciarius shape — a tightly cross-referenced `store/` (a
/// God-module hub) plus per-role feature folders that never call each other. The clustering must keep the
/// hub WHOLE (not fragment it into slices/sagas/selectors), split the decoupled roles into separate bases,
/// derive the inter-base links from the call graph, and be deterministic.
final class BaseClusteringTests: XCTestCase {

    private func mkFn(_ file: String, _ name: String) -> FunctionSymbol {
        FunctionSymbol(name: name, filePath: file, startLine: 1, endLine: 30, kind: .impure, isAsync: false, isExported: true)
    }

    /// Build the synthetic graph (files + functions + call edges) shared by the tests.
    private func sampleGraph() -> CodeGraph {
        let files: [FileEntry] = [
            // store/ — one cohesive module: 3 child folders that cross-reference each other heavily.
            FileEntry(path: "src/store/slices/sliceA.ts", loc: 200, bytes: 4000),
            FileEntry(path: "src/store/sagas/sagaB.ts", loc: 200, bytes: 4000),
            FileEntry(path: "src/store/selectors/selC.ts", loc: 200, bytes: 4000),
            // roles/ — 3 decoupled feature folders (no cross-role calls); each only depends on store.
            FileEntry(path: "src/roles/guardian/gHome.ts", loc: 200, bytes: 4000),
            FileEntry(path: "src/roles/guardian/gCard.ts", loc: 200, bytes: 4000),
            FileEntry(path: "src/roles/coach/cHome.ts", loc: 200, bytes: 4000),
            FileEntry(path: "src/roles/skater/sHome.ts", loc: 200, bytes: 4000),
            // a small cross-cutting util.
            FileEntry(path: "src/util/format.ts", loc: 100, bytes: 2000),
        ]
        let fns = [
            mkFn("src/store/slices/sliceA.ts", "reduce"),
            mkFn("src/store/sagas/sagaB.ts", "watch"),
            mkFn("src/store/selectors/selC.ts", "select"),
            mkFn("src/roles/guardian/gHome.ts", "GuardianHome"),
            mkFn("src/roles/guardian/gCard.ts", "GuardianCard"),
            mkFn("src/roles/coach/cHome.ts", "CoachHome"),
            mkFn("src/roles/skater/sHome.ts", "SkaterHome"),
            mkFn("src/util/format.ts", "fmt"),
        ]
        let byFile = Dictionary(grouping: fns, by: { $0.filePath })
        let id: (String, String) -> String = { "\($0)#\($1)#0" }
        let calls: [CallEdge] = [
            // store internal: slices ↔ sagas ↔ selectors (cross-child within store → store stays cohesive).
            CallEdge(fromID: id("src/store/slices/sliceA.ts", "reduce"), toID: id("src/store/sagas/sagaB.ts", "watch")),
            CallEdge(fromID: id("src/store/sagas/sagaB.ts", "watch"), toID: id("src/store/selectors/selC.ts", "select")),
            CallEdge(fromID: id("src/store/selectors/selC.ts", "select"), toID: id("src/store/slices/sliceA.ts", "reduce")),
            // guardian internal cohesion (intra-child evidence so roles registers as splittable, not "empty").
            CallEdge(fromID: id("src/roles/guardian/gHome.ts", "GuardianHome"), toID: id("src/roles/guardian/gCard.ts", "GuardianCard")),
            // every role → store (hub inbound). NO role → role edges.
            CallEdge(fromID: id("src/roles/guardian/gHome.ts", "GuardianHome"), toID: id("src/store/slices/sliceA.ts", "reduce")),
            CallEdge(fromID: id("src/roles/guardian/gCard.ts", "GuardianCard"), toID: id("src/store/sagas/sagaB.ts", "watch")),
            CallEdge(fromID: id("src/roles/coach/cHome.ts", "CoachHome"), toID: id("src/store/selectors/selC.ts", "select")),
            CallEdge(fromID: id("src/roles/skater/sHome.ts", "SkaterHome"), toID: id("src/store/slices/sliceA.ts", "reduce")),
        ]
        return CodeGraph.build(repo: RepoModel(root: "/r", files: files), functionsByFile: byFile,
                               importsByFile: [:], callEdges: calls, externalRefs: [])
    }

    func testHubStaysWholeAndRolesSplit() {
        let p = BaseClustering.cluster(sampleGraph())
        let byPath = Dictionary(uniqueKeysWithValues: p.bases.map { ($0.rootPath ?? "·root", $0) })

        // The store hub is ONE base, kept whole — not fragmented into slices/sagas/selectors.
        let store = byPath["src/store"]
        XCTAssertNotNil(store, "store is a single base")
        XCTAssertTrue(store?.isHub ?? false, "store is detected as the hub (everyone calls it)")
        XCTAssertEqual(store?.files.count, 3, "store keeps all 3 of its files")
        XCTAssertNil(byPath["src/store/slices"], "store is NOT split into its child folders")
        XCTAssertNil(byPath["src/store/sagas"], "store is NOT split into its child folders")

        // The decoupled roles split into separate islands.
        XCTAssertNotNil(byPath["src/roles/guardian"], "guardian is its own base")
        XCTAssertEqual(byPath["src/roles/coach"]?.files, ["src/roles/coach/cHome.ts"], "coach base holds exactly its one file")
        XCTAssertNotNil(byPath["src/roles/skater"], "skater is its own base")
        XCTAssertEqual(byPath["src/roles/guardian"]?.files.count, 2)
        XCTAssertEqual(byPath["src/roles"]?.files.count ?? 0, 0, "no empty roles-remainder base is emitted")

        // Exactly one hub.
        XCTAssertEqual(p.bases.filter { $0.isHub }.count, 1)
    }

    func testInterBaseLinksFromCallGraph() {
        let p = BaseClustering.cluster(sampleGraph())
        func link(_ from: String, _ to: String) -> BaseLink? {
            p.links.first { $0.from == from && $0.to == to }
        }
        // Every role links INTO the store hub…
        XCTAssertEqual(link("base:src/roles/guardian", "base:src/store")?.weight, 2, "both guardian files call the store → bundled weight 2")
        XCTAssertNotNil(link("base:src/roles/coach", "base:src/store"))
        XCTAssertNotNil(link("base:src/roles/skater", "base:src/store"))
        // …and the decoupled roles have NO link between each other.
        XCTAssertNil(link("base:src/roles/guardian", "base:src/roles/coach"))
        XCTAssertNil(link("base:src/roles/coach", "base:src/roles/guardian"))
        // baseByFile is consistent with the partition.
        XCTAssertEqual(p.base(forFile: "src/roles/guardian/gHome.ts"), "base:src/roles/guardian")
        XCTAssertEqual(p.base(forFile: "src/store/sagas/sagaB.ts"), "base:src/store")
    }

    /// The plate-card data: `origin` (why each island exists) + the `links(forBase:)` / `totalLOC` helpers.
    func testBaseOriginAndLinkHelpers() {
        let p = BaseClustering.cluster(sampleGraph())
        let byPath = Dictionary(uniqueKeysWithValues: p.bases.map { ($0.rootPath ?? "·root", $0) })

        // origin: the hub is flagged .hub; a split feature folder reports the parent it broke out of.
        XCTAssertEqual(byPath["src/store"]?.origin, .hub)
        XCTAssertEqual(byPath["src/roles/guardian"]?.origin, .splitFromParent("roles"))

        // links(forBase:): the store hub is a pure SINK — every role depends on it, it depends on none.
        let store = "base:src/store"
        let storeLinks = p.links(forBase: store)
        XCTAssertEqual(storeLinks.outbound.count, 0, "the hub depends on nothing")
        XCTAssertEqual(storeLinks.inbound.count, 3, "exactly the three roles (guardian/coach/skater) depend on the hub — no more, no fewer")
        XCTAssertTrue(storeLinks.inbound.allSatisfy { $0.to == store })

        // guardian: depends on the store, depended on by none.
        let g = p.links(forBase: "base:src/roles/guardian")
        XCTAssertEqual(g.inbound.count, 0)
        XCTAssertTrue(g.outbound.contains { $0.to == store })

        // totalLOC = Σ base loc.
        XCTAssertEqual(p.totalLOC, 1500, "Σ base loc = all 8 files (store 600 + guardian 400 + coach 200 + skater 200 + util 100)")
    }

    func testDeterministic() {
        let a = BaseClustering.cluster(sampleGraph())
        let b = BaseClustering.cluster(sampleGraph())
        XCTAssertEqual(a, b, "same graph in → byte-identical partition out (sorted, no Set-order leak)")
        // bases + links are emitted in sorted order.
        XCTAssertEqual(a.bases.map { $0.id }, a.bases.map { $0.id }.sorted())
        XCTAssertEqual(a.links.map { "\($0.from)|\($0.to)" }, a.links.map { "\($0.from)|\($0.to)" }.sorted())
    }

    func testEmptyRepo() {
        let g = CodeGraph.build(repo: nil, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [])
        XCTAssertEqual(BaseClustering.cluster(g), .empty)
    }

    /// E1 — import enrichment: with NO call edges, clustering still detects the hub and splits the roles
    /// purely from INTERNAL relative imports (resolved file→file). This is the glaciarius reality, where
    /// components depend on the store via imports/selectors rather than direct fn→fn calls.
    func testImportEnrichmentDetectsHubAndSplitsFromImportsAlone() {
        let files = [
            "src/store/a", "src/store/b", "src/store/c",
            "src/roles/guardian/home", "src/roles/guardian/card",
            "src/roles/coach/home", "src/roles/coach/panel",
            "src/shared/ui", "src/shared/form",
        ].map { FileEntry(path: $0 + ".ts", loc: 200, bytes: 4000) }
        let repo = RepoModel(root: "/r", files: files)
        func imp(_ specs: String...) -> [ImportSpec] { specs.map { ImportSpec(module: $0, isExternal: false) } }
        let importsByFile: [String: [ImportSpec]] = [
            "src/store/a.ts": imp("./b"), "src/store/b.ts": imp("./c"),            // store cohesion
            "src/roles/guardian/home.ts": imp("./card", "../../store/a"),          // intra + hub
            "src/roles/coach/home.ts": imp("./panel", "../../store/a"),
            "src/shared/ui.ts": imp("./form", "../store/a"),
        ]
        let p = BaseClustering.cluster(CodeGraph.build(repo: repo, functionsByFile: [:], importsByFile: importsByFile, callEdges: [], externalRefs: []))
        let byPath = Dictionary(uniqueKeysWithValues: p.bases.map { ($0.rootPath ?? "·root", $0) })
        XCTAssertTrue(byPath["src/store"]?.isHub ?? false, "store detected as the hub from IMPORTS alone (no call edges)")
        XCTAssertEqual(byPath["src/store"]?.files.count, 3, "store kept whole")
        XCTAssertNotNil(byPath["src/roles/guardian"], "guardian split out via its import cohesion")
        XCTAssertNotNil(byPath["src/roles/coach"], "coach split out")
        XCTAssertTrue(p.links.contains { $0.from == "base:src/roles/guardian" && $0.to == "base:src/store" },
                      "guardian → store import link")
    }

    /// E1 — the relative-import resolver handles `.`/`..`, extension inference, and index barrels.
    func testResolveRelativeImport() {
        let known: Set<String> = ["src/store/api.ts", "src/store/index.ts", "src/util/x.tsx"]
        XCTAssertEqual(BaseClustering.resolveInternalImport(importer: "src/roles/guardian/home.ts", spec: "../../store/api", known: known), "src/store/api.ts")
        XCTAssertEqual(BaseClustering.resolveInternalImport(importer: "src/a/b/c.ts", spec: "../../util/x", known: known), "src/util/x.tsx")
        XCTAssertEqual(BaseClustering.resolveInternalImport(importer: "src/x/y.ts", spec: "../store", known: known), "src/store/index.ts")  // barrel
        XCTAssertNil(BaseClustering.resolveInternalImport(importer: "src/a.ts", spec: "react", known: known), "non-relative → nil")
        XCTAssertNil(BaseClustering.resolveInternalImport(importer: "src/a.ts", spec: "./missing", known: known))
    }

    /// QA-11: a mixed repository — a vendored C grammar whose quoted #includes resolve (this repository's
    /// tree-sitter parsers), Swift folders that only CALL each other (Swift files never import one another). The
    /// Swift islands' links come from their calls; the C includes no longer silence them. The partition is unchanged.
    func testCallLinksCountForFilesWithoutResolvedImports() {
        var files = ["grammar/parser.c", "grammar/tree_sitter/parser.h"].map { FileEntry(path: $0, loc: 120, bytes: 3000) }
        for d in ["app/Model", "app/View"] { for i in 0..<3 { files.append(FileEntry(path: "\(d)/F\(i).swift", loc: 300, bytes: 9000)) } }
        let repo = RepoModel(root: "/r", files: files)
        let fns = (0..<3).map { mkFn("app/Model/F\($0).swift", "m\($0)") } + (0..<3).map { mkFn("app/View/F\($0).swift", "v\($0)") }
        let calls = (0..<3).map { CallEdge(fromID: "app/View/F\($0).swift#v\($0)#0", toID: "app/Model/F\($0).swift#m\($0)#0") }
            + [CallEdge(fromID: "app/Model/F0.swift#m0#0", toID: "app/Model/F1.swift#m1#0"),
               CallEdge(fromID: "app/View/F0.swift#v0#0", toID: "app/View/F1.swift#v1#0")]
        let imports: [String: [ImportSpec]] = ["grammar/parser.c": [ImportSpec(module: "tree_sitter/parser.h", isExternal: false)]]
        let mixed = BaseClustering.cluster(CodeGraph.build(repo: repo, functionsByFile: Dictionary(grouping: fns, by: \.filePath),
                                                           importsByFile: imports, callEdges: calls, externalRefs: []))
        let viewIsland = mixed.base(forFile: "app/View/F0.swift"), modelIsland = mixed.base(forFile: "app/Model/F0.swift")
        if let v = viewIsland, let m = modelIsland, v != m {
            XCTAssertTrue(mixed.links.contains { $0.from == v && $0.to == m }, "View → Model from its calls: \(mixed.links)")
        } else {
            XCTAssertFalse(mixed.links.isEmpty, "the Swift files' calls cross islands: \(mixed.bases.map(\.id))")
        }
        XCTAssertTrue(BaseClustering.fileEdges(CodeGraph.build(repo: repo, functionsByFile: [:], importsByFile: imports,
                                                               callEdges: [], externalRefs: []),
                                                knownFiles: Set(files.map(\.path))).directed.contains { $0.from == "grammar/parser.c" },
                      "precondition: the C include resolves (that is what silenced the calls)")
        let importsOnly = BaseClustering.cluster(CodeGraph.build(repo: repo, functionsByFile: Dictionary(grouping: fns, by: \.filePath),
                                                                 importsByFile: imports, callEdges: [], externalRefs: []))
        XCTAssertEqual(mixed.bases.map(\.id), importsOnly.bases.map(\.id), "the same islands either way")
    }
}
