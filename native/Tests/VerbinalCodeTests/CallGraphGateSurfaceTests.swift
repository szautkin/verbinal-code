import XCTest
import SwiftUI
import TestSupport
@testable import VerbinalCode

/// Past `Analyzer.maxCallGraphFiles` the call graph is not built (`CallGraphScaleGateTests` covers the
/// analyzer side). These pin the rest of the contract: an EMPTY graph must never be presented as a finding.
/// Every call-derived surface states the gate instead, the live watcher never grows a graph the full analysis
/// declined to build, and crossing the gate forces a full reload rather than a partial splice.
///
/// The threshold is lowered per model (`AppModel.callGraphFileLimit`) so all of it runs on a handful of files.
@MainActor
final class CallGraphGateSurfaceTests: XCTestCase {

    // MARK: the predicate

    func testPredicateIsStrictlyGreaterThanTheLimit() {
        XCTAssertFalse(Analyzer.skipsCallGraph(fileCount: 3, limit: 3), "AT the limit the graph is still built")
        XCTAssertTrue(Analyzer.skipsCallGraph(fileCount: 4, limit: 3))
        XCTAssertFalse(Analyzer.skipsCallGraph(fileCount: Analyzer.maxCallGraphFiles))
        XCTAssertTrue(Analyzer.skipsCallGraph(fileCount: Analyzer.maxCallGraphFiles + 1))
    }

    // MARK: the model states it

    private func model(files n: Int, limit: Int) -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("cg-gate"))
        m.callGraphFileLimit = limit
        m.repo = RepoModel(root: "/tmp/verbinal-cg-gate",
                           files: (0..<n).map { FileEntry(path: "f\($0).swift", loc: 3, bytes: 20) })
        return m
    }

    func testCallGraphOffFollowsTheLoadedFileCount() {
        XCTAssertFalse(model(files: 3, limit: 3).callGraphOff)
        let gated = model(files: 4, limit: 3)
        XCTAssertTrue(gated.callGraphOff, "decided from the loaded file count, before any analysis runs")
        XCTAssertTrue(gated.callGraphOffNote.contains("4 files"), gated.callGraphOffNote)
        XCTAssertTrue(gated.callGraphOffNote.contains("3-file limit"), gated.callGraphOffNote)
        XCTAssertFalse(AppModel(defaults: ephemeralDefaults("cg-gate-empty")).callGraphOff, "no repo → no gate")
    }

    /// ⌃⌘K past the gate: the toast states why there are no call links for that function — never "No callers of …",
    /// which would be a claim about a graph that was never built — and the Search tab is left alone. Here every file
    /// sits on one root island that is itself past the (lowered) limit; `IslandCallGraphTests` covers the island
    /// that CAN be entered.
    func testFindCallersStatesTheGateInsteadOfNoCallers() {
        let m = model(files: 4, limit: 3)
        m.functionsByFile = ["f0.swift": FunctionExtractor.extract(path: "f0.swift", content: "func run() {\n}")]
        m.findCallers(named: "run", from: "f0.swift")
        XCTAssertTrue(m.mcpInfo?.contains("call-graph limit") ?? false, m.mcpInfo ?? "no toast")
        XCTAssertFalse(m.mcpInfo?.contains("No callers") ?? true)
        XCTAssertNil(m.searchLabel, "no results list is shown for a graph that does not exist")
    }

    // MARK: the MCP surface states it

    func testMCPCallerAndCycleToolsStateTheGate() throws {
        let m = model(files: 4, limit: 3)
        m.functionsByFile = ["f0.swift": FunctionExtractor.extract(path: "f0.swift", content: "func run() {\n}")]
        let a = AppActions(model: m)
        let callers = a.findCallersOf("run", from: nil)
        XCTAssertTrue(callers.contains("call-graph limit"), callers)
        XCTAssertFalse(callers.contains("no callers"), "never an answer about a graph that was not built")
        let cycles = a.findCycles()
        XCTAssertTrue(cycles.hasPrefix("Call graph is off"), "plain text, not a zero count an agent reads as 'acyclic'")
        XCTAssertNil(try? JSONSerialization.jsonObject(with: Data(cycles.utf8)), "must not parse as an empty result")
        XCTAssertTrue(a.setHighlightCycles(true).contains("Call graph is off"))
        XCTAssertEqual(a.setHighlightCycles(false), "cycle highlight off", "turning it off needs no caveat")
    }

    func testRepoSummaryReportsTheCallGraphState() throws {
        func summary(_ m: AppModel) throws -> [String: Any] {
            try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(AppActions(model: m).repoSummary().utf8)) as? [String: Any])
        }
        let gated = try summary(model(files: 4, limit: 3))
        XCTAssertEqual(gated["callGraph"] as? String, "off")
        XCTAssertTrue((gated["callGraphNote"] as? String)?.hasPrefix("Call graph is off") ?? false)

        let built = try summary(model(files: 3, limit: 3))
        XCTAssertEqual(built["callGraph"] as? String, "built")
        XCTAssertNil(built["callGraphNote"])
        XCTAssertEqual(built["callEdges"] as? Int, 0)
    }

    /// Under the gate nothing changes: the tools answer from the graph as before.
    func testUnderTheGateTheToolsAnswerNormally() throws {
        let m = model(files: 3, limit: 3)
        let a = AppActions(model: m)
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(a.findCycles().utf8)) as? [String: Any])
        XCTAssertEqual(a.findCallersOf("nope", from: nil), ToolOutcome.fail("no definition of nope in the analyzed repo — see find_definitions"))
    }

    // MARK: the watcher respects it

    private let foo = "func foo() {\n}"
    private let bar = "func bar() {\n  foo()\n}"

    private func base(_ sources: [String: String]) -> IncrementalAnalysis.Result {
        var fbf: [String: [FunctionSymbol]] = [:], cbf: [String: [String]] = [:]
        for (p, s) in sources { fbf[p] = FunctionExtractor.extract(path: p, content: s); cbf[p] = s.components(separatedBy: "\n") }
        return .init(functionsByFile: fbf, importsByFile: [:], contentsByFile: cbf, callEdges: [], externalRefs: [])
    }

    /// Both branches of the patch — the body-only splice and the identity-changing rebuild — must leave a
    /// gated repo with NO edges, while everything else (functions, I/O refs) is still patched.
    func testIncrementalApplyBuildsNoGraphWhenGated() {
        let b = base(["a.swift": foo, "b.swift": "func bar() {\n}"])
        let bodyOnly = ["b.swift": bar.components(separatedBy: "\n")]                         // same ids, new call
        let newFunc = ["b.swift": (bar + "\nfunc baz() {\n  print(\"x\")\n}").components(separatedBy: "\n")]   // ids change

        for edit in [bodyOnly, newFunc] {
            let built = IncrementalAnalysis.apply(touched: ["b.swift"], removed: [], base: b) { edit[$0] }
            XCTAssertFalse(built.callEdges.isEmpty, "control: under the gate the patch links bar → foo")

            let gated = IncrementalAnalysis.apply(touched: ["b.swift"], removed: [], base: b,
                                                  buildCallGraph: false) { edit[$0] }
            XCTAssertTrue(gated.callEdges.isEmpty, "gated: no splice, no whole-repo rebuild")
            XCTAssertEqual(gated.functionsByFile["b.swift"]?.count, edit == newFunc ? 2 : 1, "functions still patched")
        }
        let gated = IncrementalAnalysis.apply(touched: ["b.swift"], removed: [], base: b, buildCallGraph: false) { newFunc[$0] }
        XCTAssertTrue(gated.externalRefs.contains { $0.channel == .console }, "I/O classification survives the gate")
    }

    func testWatcherReloadsInFullWhenABatchCrossesTheGate() {
        func reload(_ old: Int, _ new: Int, structural: Bool = false, changed: Int = 1) -> Bool {
            AppModel.watcherNeedsFullReload(structural: structural, changedCount: changed,
                                            oldFileCount: old, newFileCount: new, callGraphLimit: 3)
        }
        XCTAssertFalse(reload(2, 3), "both under the gate → patch")
        XCTAssertFalse(reload(5, 4), "both over the gate → patch (no graph either side)")
        XCTAssertTrue(reload(3, 4), "crossing UP: the kept edges would outlive the gate")
        XCTAssertTrue(reload(4, 3), "crossing DOWN: a splice would leave untouched files edgeless")
        XCTAssertTrue(reload(2, 2, structural: true))
        XCTAssertTrue(reload(2, 2, changed: 201))
    }

    // MARK: end to end through the real watcher path

    private func gitRepo(_ files: [String: String]) throws -> String {
        let dir = try TempDir.make("verbinal-cg-gate-")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        XCTAssertEqual(TestGit.git(["init", "-q"], in: dir), 0, "git must be available")
        for (p, s) in files { try (s + "\n").write(toFile: dir + "/" + p, atomically: true, encoding: .utf8) }
        return dir
    }

    /// A gated repo, a save that ADDS a function (the branch that used to rebuild the whole-repo graph):
    /// the board's graph stays empty and the new function is still picked up.
    func testSaveInAGatedRepoGrowsNoCallGraph() async throws {
        let dir = try gitRepo(["a.swift": foo, "b.swift": "func bar() {\n}", "c.swift": "func c() {\n}", "d.swift": "func d() {\n}"])
        let m = AppModel(defaults: ephemeralDefaults("cg-gate-watch"))
        m.callGraphFileLimit = 3
        m.repo = RepoModel(root: dir, files: RepoLoader.trackedFiles(root: dir))
        let b = base(["a.swift": foo, "b.swift": "func bar() {\n}", "c.swift": "func c() {\n}", "d.swift": "func d() {\n}"])
        m.functionsByFile = b.functionsByFile; m.contentsByFile = b.contentsByFile; m.callEdges = []
        XCTAssertTrue(m.callGraphOff, "precondition: 4 files > 3")

        try (bar + "\nfunc baz() {\n  foo()\n}\n").write(toFile: dir + "/b.swift", atomically: true, encoding: .utf8)
        m.applyRepoChanges(["b.swift"], structural: false)
        await m.analysisTask?.value

        XCTAssertEqual(m.functionsByFile["b.swift"]?.map(\.name), ["bar", "baz"], "the edit itself is applied")
        XCTAssertTrue(m.callEdges.isEmpty, "no graph grows past the gate — not from the edited file, not repo-wide")
    }

    /// The other regression in the same path: the watcher must list the repo with the cap the BOARD was loaded
    /// with. It used `trackedPaths`' 6000 default, so after "Show all" a save shrank the board back to 6000 —
    /// and under a smaller cap, a save grew the board past it. Here: cap 3, five files on disk.
    func testWatcherKeepsTheBoardsFileCap() async throws {
        let dir = try gitRepo(["a.swift": foo, "b.swift": "func bar() {\n}", "c.swift": "func c() {\n}",
                               "d.swift": "func d() {\n}", "e.swift": "func e() {\n}"])
        let defaults = ephemeralDefaults("cg-gate-cap")
        defaults.set(3, forKey: "VerbinalFileLimit")
        let m = AppModel(defaults: defaults)
        XCTAssertEqual(m.effectiveFileLimit, 3)
        m.repo = RepoModel(root: dir, files: RepoLoader.trackedFiles(root: dir, maxFiles: 3))
        let b = base(["a.swift": foo, "b.swift": "func bar() {\n}", "c.swift": "func c() {\n}"])
        m.functionsByFile = b.functionsByFile; m.contentsByFile = b.contentsByFile

        try (bar + "\n").write(toFile: dir + "/b.swift", atomically: true, encoding: .utf8)
        m.applyRepoChanges(["b.swift"], structural: false)
        await m.analysisTask?.value

        XCTAssertEqual(m.repo?.files.map(\.path), ["a.swift", "b.swift", "c.swift"], "a save never changes the cap")
    }

    // MARK: the banner, eyeballable

    func testScaleNoticesRender() throws {
        let m = model(files: 4, limit: 3)
        XCTAssertTrue(RepoScaleNotices.isShowing(m))
        XCTAssertFalse(RepoScaleNotices.isShowing(model(files: 3, limit: 3)), "nothing to say under the gate, untruncated")
        guard SnapshotHost.renderPNG(VStack { RepoScaleNotices(model: m); Spacer() },
                                     size: NSSize(width: 760, height: 160),
                                     to: "/tmp/verbinal-scale-notices.png") != nil
        else { throw XCTSkip("host cannot rasterize a bitmap") }
    }
}
