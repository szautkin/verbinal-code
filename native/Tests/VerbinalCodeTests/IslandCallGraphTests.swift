import XCTest
import TestSupport
@testable import VerbinalCode

/// Tier 2: past the whole-repo call-graph gate, an island the user ENTERS gets a call graph of its own. These pin
/// the engine (only the island's own calls) and the model's contract: every call-derived answer says where its
/// calls come from — the entered island — or why there are none, and the graphs follow the analysis.
final class IslandCallGraphTests: XCTestCase {

    // Two islands. `a` holds foo → bar; `b` holds baz → foo (a call that LEAVES its island).
    private let sources: [String: String] = [
        "a/x.swift": "func foo() {\n  bar()\n}\n",
        "a/y.swift": "func bar() {\n}\n",
        "b/z.swift": "func baz() {\n  foo()\n}\n",
        "b/w.swift": "func idle() {\n}\n",
    ]
    private func fbf(_ src: [String: String]) -> [String: [FunctionSymbol]] {
        Dictionary(uniqueKeysWithValues: src.map { ($0.key, FunctionExtractor.extract(path: $0.key, content: $0.value)) })
    }

    // MARK: the engine

    func testAnIslandGraphLinksOnlyItsOwnFunctions() {
        let lines = sources.mapValues { $0.components(separatedBy: "\n") }
        let a = IslandCallGraph.build(islandFiles: ["a/x.swift", "a/y.swift"], functionsByFile: fbf(sources),
                                      cachedLines: lines) { _ in nil }
        XCTAssertEqual(a.map { "\($0.fromID)>\($0.toID)" }, ["a/x.swift#foo#0>a/y.swift#bar#0"])
        let b = IslandCallGraph.build(islandFiles: ["b/z.swift", "b/w.swift"], functionsByFile: fbf(sources),
                                      cachedLines: lines) { _ in nil }
        XCTAssertTrue(b.isEmpty, "baz → foo leaves the island: resolved to nothing, not to a function elsewhere")
        // Cache miss → the island's sources are read on demand.
        let fromDisk = IslandCallGraph.build(islandFiles: ["a/x.swift", "a/y.swift"], functionsByFile: fbf(sources),
                                             cachedLines: [:]) { self.sources[$0]?.components(separatedBy: "\n") }
        XCTAssertEqual(fromDisk, a)
    }

    // MARK: the model

    @MainActor
    private func gatedModel() throws -> AppModel {
        let dir = try TempDir.make("verbinal-island-")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        for (p, s) in sources {
            try FileManager.default.createDirectory(atPath: dir + "/" + (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try s.write(toFile: dir + "/" + p, atomically: true, encoding: .utf8)
        }
        let m = AppModel(defaults: ephemeralDefaults("island"))
        m.callGraphFileLimit = 3                       // 4 files → the whole-repo graph is gated off
        m.repo = RepoModel(root: dir, files: sources.keys.sorted().map { FileEntry(path: $0, loc: 3, bytes: 30) })
        m.functionsByFile = fbf(sources)
        XCTAssertTrue(m.callGraphOff)
        XCTAssertEqual(Set(m.basePartition.bases.map(\.id)), ["base:a", "base:b"])
        return m
    }

    @MainActor
    private func waitForGraph(_ m: AppModel, _ id: String) async throws {
        let deadline = Date(timeIntervalSinceNow: 10)
        while m.islandCallEdges[id] == nil, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNotNil(m.islandCallEdges[id], "the island's graph was built")
    }

    @MainActor
    func testEnteringAnIslandGivesItsCallsAndEveryAnswerSaysWhere() async throws {
        let m = try gatedModel()
        XCTAssertEqual(m.callScope(forFile: "a/y.swift"), .notEntered(id: "base:a"))
        m.findCallers(named: "bar", from: "a/y.swift")
        XCTAssertTrue(m.mcpInfo?.contains("open the island “a”") ?? false, m.mcpInfo ?? "no toast")
        XCTAssertNil(m.searchLabel)

        m.enterIsland("base:a")
        try await waitForGraph(m, "base:a")
        XCTAssertEqual(m.callScope(forFile: "a/y.swift"), .island(id: "base:a"))
        XCTAssertEqual(m.effectiveCallEdges.map(\.toID), ["a/y.swift#bar#0"])
        XCTAssertTrue(m.callEdges.isEmpty, "the whole-repo graph stays off — the island's edges live apart from it")

        m.findCallers(named: "bar", from: "a/y.swift")
        XCTAssertEqual(m.searchLabel, "Callers of bar within a (1)")
        let reply = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(AppActions(model: m).findCallersOf("bar", from: "a/y.swift").utf8)) as? [String: Any])
        XCTAssertEqual(reply["scope"] as? String, "a")

        // foo's island is entered, but baz (in b) calls it from OUTSIDE — the answer says "within a", not "nowhere".
        m.findCallers(named: "foo", from: "a/x.swift")
        XCTAssertTrue(m.mcpInfo?.contains("No callers of “foo” within a") ?? false, m.mcpInfo ?? "no toast")
        // b is not entered: its functions still get the "open the island" answer.
        XCTAssertEqual(m.callScope(forFile: "b/z.swift"), .notEntered(id: "base:b"))
        let summary = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(AppActions(model: m).repoSummary().utf8)) as? [String: Any])
        XCTAssertEqual(summary["callGraph"] as? String, "islands")
        XCTAssertEqual(summary["islandsWithCalls"] as? [String], ["base:a"])
    }

    /// The analysis moves on (a save, an analysis landing): the entered islands are rebuilt against it.
    @MainActor
    func testAnEnteredIslandFollowsTheAnalysis() async throws {
        let m = try gatedModel()
        m.enterIsland("base:a")
        try await waitForGraph(m, "base:a")
        XCTAssertEqual(m.islandCallEdges["base:a"]?.count, 1)

        var changed = sources
        changed["a/x.swift"] = "func foo() {\n}\n"                   // foo no longer calls bar
        try changed["a/x.swift"]!.write(toFile: m.repo!.root + "/a/x.swift", atomically: true, encoding: .utf8)
        m.functionsByFile = fbf(changed)
        let deadline = Date(timeIntervalSinceNow: 10)
        while m.islandCallEdges["base:a"]?.isEmpty != true, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(m.islandCallEdges["base:a"], [], "rebuilt against the new analysis")

        m.setRepo(RepoModel(root: m.repo!.root, files: [FileEntry(path: "a/y.swift", loc: 3, bytes: 30)]), watch: false)
        m.analysisTask?.cancel()
        XCTAssertTrue(m.islandCallEdges.isEmpty && m.enteredIslands.isEmpty, "a new repo leaves every island")
    }

    @MainActor
    func testAnIslandPastTheLimitIsRefusedAndSaysSo() throws {
        let m = try gatedModel()
        m.callGraphFileLimit = 1                       // each 2-file island is itself past it
        m.enterIsland("base:a")
        XCTAssertNil(m.islandCallEdges["base:a"])
        XCTAssertTrue(m.islandGraphsBuilding.isEmpty, "nothing is built for it")
        XCTAssertEqual(m.callScope(forFile: "a/y.swift"), .tooLarge(id: "base:a", files: 2))
        XCTAssertTrue(AppActions(model: m).enterIsland("base:a").contains("past the 1-file call-graph limit"))
        XCTAssertTrue(AppActions(model: m).enterIsland("base:nope").hasPrefix(ToolOutcome.fail("no such island")))
    }
}
