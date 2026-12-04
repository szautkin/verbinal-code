import XCTest
import TestSupport
@testable import VerbinalCode

/// C8: walk-throughs compose from the same parts — lens.changes and step.changes, cumulative from the view's start.
@MainActor
final class CodeFlowChangesTests: XCTestCase {
    private var root: String!
    override func setUp() async throws {
        root = try TempDir.make("verbinal-flowchanges-")
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root!) }
    }
    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("flowchanges"),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: root + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: root, name: "fc")
        m.repo = RepoModel(root: root, files: ["a/A.swift", "b/B.swift", "c/C.swift"].map { FileEntry(path: $0, loc: 40, bytes: 400) })
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        return m
    }
    private let flow: [String: Any] = [
        "title": "Rising tiers",
        "lens": ["slabs": [["name": "A", "under": "a"], ["name": "B", "under": "b"], ["name": "C", "under": "c"]],
                 "changes": [["tool": "set_island", "args": ["match": ["kind": "slab"], "tags": ["tier"]]]]],
        "steps": [
            ["title": "1", "changes": [["tool": "set_island", "args": ["id": "A", "y": 5]]]],
            ["title": "2", "changes": [["tool": "set_island", "args": ["id": "B", "y": 10]]]],
            ["title": "3", "changes": [["tool": "set_island", "args": ["id": "C", "y": 15]]]],
        ],
    ]
    private func lifts(_ m: AppModel) -> [Float] { ["A", "B", "C"].map { n in m.islandLift(m.overlay.slabs.first { $0.name == n }!.id) } }

    func testEachStepBuildsOnTheOnesBeforeAndBackGoesBackExactly() {
        let m = model()
        let a = AppActions(model: m)
        let r = a.presentCodeFlow(flow)
        XCTAssertFalse(r.hasPrefix(ToolOutcome.fail("")), r)
        XCTAssertEqual(lifts(m), [5, 0, 0], "step 1")
        XCTAssertTrue(m.overlay.slabs.allSatisfy { m.islandTags($0.id) == ["tier"] }, "the lens's own changes")
        _ = a.codeFlowStep("next")
        let atTwo = m.overlay
        XCTAssertEqual(lifts(m), [5, 10, 0])
        _ = a.codeFlowStep("next")
        XCTAssertEqual(lifts(m), [5, 10, 15])
        _ = a.codeFlowStep("prev")
        XCTAssertEqual(m.overlay, atTwo, "◀ shows step 2's board byte for byte")
        _ = a.endCodeFlow(keep: false)
        XCTAssertTrue(m.overlay.slabs.isEmpty, "Exit: none of it stays")
    }

    func testAFlowWhoseStepCantApplyIsRefusedWhole() {
        let m = model()
        let before = m.overlay
        var bad = flow
        bad["steps"] = [["title": "1"], ["title": "2", "changes": [["tool": "set_island", "args": ["id": "Nowhere", "y": 1]]]]]
        let r = AppActions(model: m).presentCodeFlow(bad)
        XCTAssertTrue(r.hasPrefix(ToolOutcome.fail("nothing shown — step 2's changes")), r)
        XCTAssertNil(m.lens); XCTAssertNil(m.codeFlow)
        XCTAssertEqual(m.overlay, before)
        var smuggle = flow
        smuggle["steps"] = [["title": "1", "changes": [["tool": "apply_edit", "args": ["path": "x", "content": "y"]]]]]
        XCTAssertTrue(AppActions(model: m).presentCodeFlow(smuggle).contains("can't be in a batch"))
    }

    func testASavedFlowReplaysTheSame() throws {
        let m = model()
        let a = AppActions(model: m)
        _ = a.presentCodeFlow(flow); _ = a.codeFlowStep("next")
        let live = m.overlay.slabs.map { ($0.name, m.islandLift($0.id)) }.sorted { $0.0 < $1.0 }
        let spec = try XCTUnwrap(m.codeFlow?.spec)
        _ = a.endCodeFlow(keep: false)
        try CodeFlowStore.save(spec, slug: "tiers", root: root)
        XCTAssertFalse(a.playCodeFlow("tiers").hasPrefix(ToolOutcome.fail("")))
        _ = a.codeFlowStep("next")
        let replay = m.overlay.slabs.map { ($0.name, m.islandLift($0.id)) }.sorted { $0.0 < $1.0 }
        XCTAssertEqual(live.map(\.0), replay.map(\.0)); XCTAssertEqual(live.map(\.1), replay.map(\.1))
    }

    func testAChangesArgumentsAreItsToolsToCheck() {
        XCTAssertEqual(CodeFlowSpec.problems(in: flow), [], "free-form args are not 'unknown keys'")
        var typo = flow
        typo["steps"] = [["title": "1", "chnages": []]]
        XCTAssertTrue(CodeFlowSpec.problems(in: typo).first!.contains("steps[0].chnages"))
    }
}
