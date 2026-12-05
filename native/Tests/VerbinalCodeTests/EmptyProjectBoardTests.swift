import XCTest
import simd
import TestSupport
@testable import VerbinalCode

/// Blueprint Mode Phase 0 (spikes 0.2 and 0.4): a new architecture project has NO source files, only empty slabs —
/// one per planned part. The board must still lay them out, frame them and walk through them; and when code arrives
/// under a slab's folder, it lands on that slab. (A node is a slab: dev_info/architecture-builder-dev-plan.md, R2.)
@MainActor
final class EmptyProjectBoardTests: XCTestCase {
    private func model(files: [String] = []) -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("emptyproject"), autoLoadOnInit: false, liveWatcher: false)
        m.repo = RepoModel(root: "/r", files: files.map { FileEntry(path: $0, loc: 60, bytes: 600) })
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        m.workDidChangeByApp()
        return m
    }
    /// The sign-up chain of the spec's sketch, as four slabs on three tiers.
    private let chain: [[String: Any]] = [
        ["tool": "create_slab", "args": ["name": "Sign-Up Entry", "under": "app/signup", "color": "#F59E0B"]],
        ["tool": "create_slab", "args": ["name": "Validate Access", "under": "core/access", "color": "#3B82F6"]],
        ["tool": "create_slab", "args": ["name": "Account Store", "under": "store/accounts", "color": "#10B981"]],
        ["tool": "create_slab", "args": ["name": "Route Dashboard", "under": "core/routing", "color": "#06B6D4"]],
        ["tool": "set_island", "args": ["id": "Sign-Up Entry", "x": -45, "z": 0, "y": 20, "tags": ["entry"]]],
        ["tool": "set_island", "args": ["id": "Validate Access", "x": -15, "z": 0, "y": 10, "tags": ["process"]]],
        ["tool": "set_island", "args": ["id": "Account Store", "x": 15, "z": 0, "y": 0, "tags": ["store"]]],
        ["tool": "set_island", "args": ["id": "Route Dashboard", "x": 45, "z": 0, "y": 10, "tags": ["decision"]]],
    ]
    private func build(_ m: AppModel) -> String {
        VerbinalTools.all(model: m).first { $0.name == "apply_changes" }!.invoke(["steps": chain])
    }
    private func id(_ m: AppModel, _ name: String) -> String { m.overlay.slabs.first { $0.name == name }!.id }

    func testAnEmptyRepositoryLaysOutItsSlabsOnTheirTiers() throws {
        let m = model()
        let r = build(m)
        XCTAssertTrue(r.hasPrefix("applied"), r)
        XCTAssertEqual(Set(m.islandKeys), Set(m.overlay.slabs.map(\.id)), "four islands and nothing else")
        let geo = m.islandGeometry()
        XCTAssertEqual(["Sign-Up Entry", "Validate Access", "Account Store", "Route Dashboard"].map { geo[id(m, $0)]?.center.y },
                       [20, 10, 0, 10])
        XCTAssertEqual(geo[id(m, "Account Store")]?.center.x, 15)
        XCTAssertTrue(m.placedCollisions().isEmpty)

        let board = BoardScene.build(try XCTUnwrap(m.geometryBuildRequest()))
        XCTAssertEqual(Set(board.plateBounds.keys), Set(m.overlay.slabs.map(\.id)), "every empty slab has a footprint")
        XCTAssertFalse(board.instancesByClass.values.allSatisfy(\.isEmpty), "and draws something: its plate")
    }

    func testFilesUnderASlabsFolderLandOnItWhenTheyAppear() {
        let m = model()
        _ = build(m)
        let entry = id(m, "Sign-Up Entry"), store = id(m, "Account Store")
        m.repo = RepoModel(root: "/r", files: ["app/signup/SignupForm.swift", "store/accounts/AccountStore.swift", "README.md"]
            .map { FileEntry(path: $0, loc: 60, bytes: 600) })
        m.requestBoardRebuild()   // what a finished analysis does
        let keys = m.effectivePartition.keyByFile
        XCTAssertEqual(keys["app/signup/SignupForm.swift"], entry)
        XCTAssertEqual(keys["store/accounts/AccountStore.swift"], store)
        XCTAssertNotEqual(keys["README.md"], entry, "a file outside every part is not claimed")
    }

    func testAWalkThroughFocusesAnEmptySlabByName() {
        let m = model()
        _ = build(m)
        let flow: [String: Any] = ["title": "Sign-up", "steps": [
            ["title": "Entry", "focus": "slab:Sign-Up Entry"],
            ["title": "Store", "focus": "slab:Account Store",
             "flow": [["from": "slab:Validate Access", "to": "slab:Account Store", "label": "ValidatedIdentity"]]],
        ]]
        let a = AppActions(model: m)
        let r = a.presentCodeFlow(flow)
        XCTAssertFalse(r.hasPrefix(ToolOutcome.fail("")), r)
        XCTAssertFalse(a.codeFlowStep("next").hasPrefix(ToolOutcome.fail("")))
        _ = a.endCodeFlow(keep: false)
    }
}
