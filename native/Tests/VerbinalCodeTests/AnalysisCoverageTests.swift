import XCTest
@testable import VerbinalCode

/// Coverage-completion tests for the Analysis subsystem — the genuine GAPS left by the existing suites
/// (`BaseClusteringTests`, `CycleDetectionTests`, `ConstructClassifierTests`, `ParadigmClassifierTests`,
/// `IncrementalAnalysisTests`, …). Each test pins a SPECIFIC value/invariant a behaviour-changing edit would
/// move; nothing here re-asserts a path another suite already locks (see the notes on each test).
final class AnalysisCoverageTests: XCTestCase {

    // MARK: - helpers

    private func file(_ path: String, loc: Int = 200) -> FileEntry {
        FileEntry(path: path, loc: loc, bytes: loc * 20)
    }
    /// A call edge between two functions addressed by their stable ids (`path#name#0`).
    private func call(_ fromFile: String, _ fromName: String, _ toFile: String, _ toName: String) -> CallEdge {
        CallEdge(fromID: "\(fromFile)#\(fromName)#0", toID: "\(toFile)#\(toName)#0")
    }
    private func graph(files: [FileEntry], calls: [CallEdge] = []) -> CodeGraph {
        // The clustering reads file→file coupling off the call graph (its `path` lift), so each call's
        // endpoints must exist as function nodes. Synthesize one function per (file,name) the edges mention,
        // and merge with a guaranteed function for every file so isolated files still appear as file nodes.
        var names: [String: Set<String>] = [:]
        for f in files { names[f.path, default: []].insert("fn_" + (f.path as NSString).lastPathComponent) }
        for e in calls {
            if let p = SymbolID.parse(e.fromID) { names[p.file, default: []].insert(p.name) }
            if let p = SymbolID.parse(e.toID)   { names[p.file, default: []].insert(p.name) }
        }
        var byFile: [String: [FunctionSymbol]] = [:]
        for (path, ns) in names {
            byFile[path] = ns.sorted().map {
                FunctionSymbol(name: $0, filePath: path, startLine: 1, endLine: 30,
                               kind: .impure, isAsync: false, isExported: true)
            }
        }
        return CodeGraph.build(repo: RepoModel(root: "/r", files: files), functionsByFile: byFile,
                               importsByFile: [:], callEdges: calls, externalRefs: [])
    }

    // MARK: - BaseClustering: the ·root catch-all (GAP — every existing clustering test nests files under src/)

    /// Repo-root files (no `/` in the path) have no enclosing directory, so they fall to the synthetic
    /// `base:·root` catch-all — name "·root", rootPath nil, origin `.rootCatchAll`. Files under a real
    /// top-level dir are owned by that dir's base, NOT by `·root`. No existing test exercises a root file.
    func testRootFilesFallToRootCatchAll() {
        let p = BaseClustering.cluster(graph(files: [
            file("app.ts"), file("config.ts"),              // repo-root files → ·root
            file("src/a.ts"), file("src/b.ts"),             // under a top-level dir → base:src
        ]))
        let byID = Dictionary(uniqueKeysWithValues: p.bases.map { ($0.id, $0) })

        let root = byID["base:·root"]
        XCTAssertNotNil(root, "loose repo-root files materialize the ·root catch-all base")
        XCTAssertNil(root?.rootPath, "the catch-all covers no directory prefix")
        XCTAssertEqual(root?.name, "·root")
        XCTAssertEqual(root?.origin, .rootCatchAll)
        XCTAssertEqual(root?.files, ["app.ts", "config.ts"], "exactly the root files, sorted")

        XCTAssertEqual(byID["base:src"]?.files, ["src/a.ts", "src/b.ts"], "dir files are NOT swept into ·root")
        XCTAssertEqual(p.base(forFile: "app.ts"), "base:·root")
        XCTAssertEqual(p.base(forFile: "src/a.ts"), "base:src")
        // Every file is assigned to exactly one base; the buckets partition the repo.
        XCTAssertEqual(p.baseByFile.count, 4)
        XCTAssertEqual(p.bases.reduce(0) { $0 + $1.files.count }, 4)
    }

    // MARK: - BaseClustering: two decoupled TOP-LEVEL dirs (GAP — existing tests split sub-dirs under one src/)

    /// Two independent top-level folders that never reference each other become two distinct `topLevel`
    /// bases — no hub, no inter-base link. Existing tests only split CHILD dirs inside a single `src/`; the
    /// top-level seed split with two roots is its own path.
    func testTwoDecoupledTopLevelDirsSplitIntoTwoBases() {
        let p = BaseClustering.cluster(graph(files: [
            file("web/home.ts"), file("web/page.ts"),       // top-level dir "web"
            file("api/users.ts"), file("api/auth.ts"),      // top-level dir "api" — no web↔api edges
        ]))
        let dirs = p.bases.compactMap { $0.rootPath }.sorted()
        XCTAssertEqual(dirs, ["api", "web"], "exactly the two top-level dirs become bases")
        let byID = Dictionary(uniqueKeysWithValues: p.bases.map { ($0.id, $0) })
        XCTAssertEqual(byID["base:api"]?.origin, .topLevel)
        XCTAssertEqual(byID["base:web"]?.origin, .topLevel)
        XCTAssertEqual(byID["base:api"]?.isHub, false)
        XCTAssertEqual(byID["base:web"]?.isHub, false)
        XCTAssertEqual(byID["base:web"]?.files, ["web/home.ts", "web/page.ts"])
        XCTAssertTrue(p.links.isEmpty, "decoupled islands have no bundled dependency link")
        XCTAssertEqual(p.bases.filter { $0.isHub }.count, 0, "no sink ⇒ no hub")
    }

    // MARK: - BaseClustering: a trivial single-file graph (GAP — only the fully-empty graph is tested)

    /// A one-file repo with no directories and no edges must not crash and must yield a single sane base:
    /// the lone file lands in the `·root` catch-all, with no links. (`testEmptyRepo` covers the *empty*
    /// graph → `.empty`; the minimal NON-empty graph is a separate boundary.)
    func testTrivialSingleFileGraphYieldsSingleRootBase() {
        let p = BaseClustering.cluster(graph(files: [file("solo.ts", loc: 42)]))
        XCTAssertEqual(p.bases.count, 1, "one file ⇒ one base")
        let only = p.bases[0]
        XCTAssertEqual(only.id, "base:·root")
        XCTAssertEqual(only.files, ["solo.ts"])
        XCTAssertEqual(only.loc, 42, "base loc = Σ its files' loc")
        XCTAssertFalse(only.isHub)
        XCTAssertTrue(p.links.isEmpty)
        XCTAssertEqual(p.baseByFile, ["solo.ts": "base:·root"])
        XCTAssertEqual(p.totalLOC, 42)
    }

    // MARK: - CycleDetection: two DISJOINT function cycles (GAP — existing tests only ever yield ONE SCC)

    /// Two independent mutual-recursion pairs in different files are TWO separate SCCs, not one merged group.
    /// Names are unique repo-wide so every edge is confident. Existing function-cycle tests assert a single
    /// SCC (2-node, 3-node, or self-loop); the multi-SCC partition is unchecked.
    func testTwoDisjointFunctionCyclesAreSeparateSCCs() {
        let edges = [
            call("p.swift", "alpha", "p.swift", "beta"),  call("p.swift", "beta", "p.swift", "alpha"),   // α⇄β
            call("q.swift", "gamma", "q.swift", "delta"), call("q.swift", "delta", "q.swift", "gamma"),  // γ⇄δ
        ]
        let cycles = CycleDetection.functionCycles(callEdges: edges)
        XCTAssertEqual(cycles.count, 2, "two independent mutual-recursion pairs ⇒ two SCCs")
        let asSets = Set(cycles.map { Set($0) })          // SCC discovery order is not part of the contract
        XCTAssertEqual(asSets, [["p.swift#alpha#0", "p.swift#beta#0"],
                                ["q.swift#gamma#0", "q.swift#delta#0"]])
    }

    // MARK: - CycleDetection: two DISJOINT file cycles (GAP — same, at file granularity)

    /// Two independent cross-file dependency loops lift to TWO file-level SCCs with exactly the expected
    /// memberships. Existing file-cycle tests only ever produce a single group.
    func testTwoDisjointFileCyclesAreSeparateSCCs() {
        let edges = [
            call("a.swift", "f", "b.swift", "g"), call("b.swift", "g", "a.swift", "f"),   // a⇄b
            call("c.swift", "h", "d.swift", "k"), call("d.swift", "k", "c.swift", "h"),   // c⇄d
        ]
        let cycles = CycleDetection.fileCycles(callEdges: edges)
        XCTAssertEqual(cycles.count, 2)
        XCTAssertEqual(Set(cycles.map { Set($0) }), [["a.swift", "b.swift"], ["c.swift", "d.swift"]])
    }

    // MARK: - CycleDetection.confident: a manufactured cross-file cycle is dropped (GAP — never tested here)

    /// `confident(_:)` removes a CROSS-file edge whose target name occurs on call-target nodes in more than
    /// one file (the name-only over-linking). A "cycle" closed solely by such ambiguous links is manufactured
    /// and must NOT surface — while the identical structure with uniquely-named targets is a real cycle that
    /// DOES surface. (ConstructClassifierTests covers the analogous filter on the classifier's fan counting,
    /// but the CycleDetection-local `confident` gate has no direct test.)
    func testAmbiguousCrossFileEdgesDoNotManufactureACycle() {
        // `shared` is a call TARGET in both x.swift and y.swift ⇒ ambiguous; both cross-file edges drop.
        let ambiguous = [call("x.swift", "shared", "y.swift", "shared"),
                         call("y.swift", "shared", "x.swift", "shared")]
        XCTAssertTrue(CycleDetection.confident(ambiguous).isEmpty, "both ambiguous cross-file edges are dropped")
        XCTAssertTrue(CycleDetection.fileCycles(callEdges: ambiguous).isEmpty,
                      "a cycle closed only by ambiguous links is not a real smell")
        XCTAssertTrue(CycleDetection.functionCycles(callEdges: ambiguous).isEmpty)

        // Control: uniquely-named targets ⇒ confident keeps both edges ⇒ the real file cycle surfaces.
        let unique = [call("x.swift", "ping", "y.swift", "pong"),
                      call("y.swift", "pong", "x.swift", "ping")]
        XCTAssertEqual(CycleDetection.confident(unique).count, 2, "uniquely-named cross-file edges are kept")
        XCTAssertEqual(Set(CycleDetection.fileCycles(callEdges: unique).first.map(Set.init) ?? []),
                       ["x.swift", "y.swift"])
    }

    // MARK: - NamingHeuristics.IdentifierText (GAP — this file's predicates have no direct test)

    /// The shared identifier predicates underpinning the extractor + classifier: `$`/`_` count as identifier
    /// characters (JS/TS) while separators do not, and the leading-verb matcher's `requireUppercaseAfter`
    /// distinguishes camelCase `makeThing` (a factory verb) from `maker` (just a word starting with "make").
    /// (`RoleLexicon`'s verb tables are already locked by ConstructClassifierTests; the predicates are not.)
    func testIdentifierTextPredicates() {
        for c in "aZ9_$" { XCTAssertTrue(IdentifierText.isIdentChar(c), "\(c) is an identifier char") }
        for c in "-. (/" { XCTAssertFalse(IdentifierText.isIdentChar(c), "\(c) is not an identifier char") }

        // requireUppercaseAfter: true → only camelCase word-break matches (Swift/JS/TS convention).
        XCTAssertTrue(IdentifierText.matchesPrefix("makeThing", anyOf: ["make"], requireUppercaseAfter: true))
        XCTAssertFalse(IdentifierText.matchesPrefix("maker", anyOf: ["make"], requireUppercaseAfter: true),
                       "lowercase after the verb ⇒ not a leading verb")
        XCTAssertFalse(IdentifierText.matchesPrefix("make", anyOf: ["make"], requireUppercaseAfter: true),
                       "no char after the verb ⇒ not a camelCase word break")
        // requireUppercaseAfter: false → snake_case (`make_user`) and the bare verb both match (Python).
        XCTAssertTrue(IdentifierText.matchesPrefix("make_user", anyOf: ["make"], requireUppercaseAfter: false))
        XCTAssertTrue(IdentifierText.matchesPrefix("maker", anyOf: ["make"], requireUppercaseAfter: false))
        // None of the candidate prefixes lead ⇒ no match, regardless of mode.
        XCTAssertFalse(IdentifierText.matchesPrefix("handleTap", anyOf: ["make", "create"], requireUppercaseAfter: true))
    }
}
