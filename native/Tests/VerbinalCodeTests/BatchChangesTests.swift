import XCTest
import TestSupport
@testable import VerbinalCode

/// C4: apply_changes — many tools, one change: all or nothing, one undo step, never past another permission.
@MainActor
final class BatchChangesTests: XCTestCase {
    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("batch"), autoLoadOnInit: false, liveWatcher: false)
        var files: [FileEntry] = []
        for d in ["domain", "app", "ui", "adapters"] { for i in 0..<4 { files.append(FileEntry(path: "\(d)/F\(i).swift", loc: 50, bytes: 500)) } }
        m.repo = RepoModel(root: "/r", files: files)
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        m.workDidChangeByApp()
        return m
    }
    private func batch(_ m: AppModel, _ steps: [[String: Any]]) -> String {
        VerbinalTools.all(model: m).first { $0.name == "apply_changes" }!.invoke(["steps": steps])
    }
    /// A layered architecture, in one call: four slabs, tiers by height, tags.
    private let layered: [[String: Any]] = [
        ["tool": "create_slab", "args": ["name": "Domain", "under": "domain", "color": "#10B981"]],
        ["tool": "create_slab", "args": ["name": "Application", "under": "app", "color": "#F59E0B"]],
        ["tool": "create_slab", "args": ["name": "UI", "under": "ui", "color": "#8B5CF6"]],
        ["tool": "create_slab", "args": ["name": "Adapters", "under": "adapters", "color": "#EC4899"]],
        ["tool": "set_island", "args": ["id": "Domain", "x": 0, "z": 0, "y": 0, "tags": ["domain"]]],
        ["tool": "set_island", "args": ["id": "Application", "x": 0, "z": 30, "y": 10, "tags": ["application"]]],
        ["tool": "set_island", "args": ["id": "UI", "x": -20, "z": 60, "y": 20, "tags": ["ui"]]],
        ["tool": "set_island", "args": ["id": "Adapters", "x": 20, "z": 60, "y": 20, "tags": ["adapter"]]],
        ["tool": "set_island", "args": ["match": ["tag": "ui"], "shape": "rect"]],
        ["tool": "set_island", "args": ["match": ["tag": "adapter"], "shape": "circle"]],
        ["tool": "set_island", "args": ["id": "Domain", "caption": "the core"]],
        ["tool": "set_island", "args": ["id": "UI", "dyaw": 15]],
    ]

    func testTwelveStepsAreOneChangeAndOneUndo() {
        let m = model()
        let before = m.overlay
        let r = batch(m, layered)
        XCTAssertTrue(r.hasPrefix("applied 12 steps as one change"), r)
        m.flushHistory()
        XCTAssertEqual(m.boardHistory.undoSteps.count, 1, "one undo step")
        XCTAssertEqual(m.overlay.slabs.count, 4)
        XCTAssertEqual(m.islandLift(m.overlay.slabs.first { $0.name == "UI" }!.id), 20)
        m.undoBoard()
        XCTAssertEqual(m.overlay, before, "one ⌘Z takes the whole architecture back")
    }

    func testAFailingStepPutsEverythingBackAndIsNamed() {
        let m = model()
        let before = m.overlay
        var steps = Array(layered.prefix(6))
        steps.append(["tool": "set_island", "args": ["id": "Nowhere", "y": 3]])   // step 7
        steps += layered.suffix(2)
        let r = batch(m, steps)
        XCTAssertTrue(r.hasPrefix(ToolOutcome.fail("nothing changed — step 7 (set_island) failed")), r)
        XCTAssertEqual(m.overlay, before, "byte-identical: steps 1–6 were taken back")
    }

    func testOtherPermissionsCantBeSmuggledInAndEveryStepIsCheckedFirst() {
        let m = model()
        let before = m.overlay
        for (steps, needle): ([[String: Any]], String) in [
            ([layered[0], ["tool": "apply_edit", "args": ["path": "x.swift", "content": "x"]]], "apply_edit can't be in a batch"),
            ([["tool": "apply_changes", "args": ["steps": []]]], "can't hold a batch"),
            ([["tool": "set_watch", "args": ["on": false]]], "set_watch can't be in a batch"),
            ([["tool": "make_coffee"]], "no tool “make_coffee”"),
            ([layered[0], ["tool": "set_island", "args": ["id": "Domain", "heigth": 3]]], "step 2 (set_island): unknown argument `heigth`"),
            ([["tool": "create_slab", "args": [:]]], "missing required"),
        ] {
            let r = batch(m, steps)
            XCTAssertTrue(r.hasPrefix(ToolOutcome.fail("nothing changed")) && r.contains(needle), "\(needle): \(r)")
            XCTAssertEqual(m.overlay, before, "nothing ran: \(needle)")
        }
    }

    /// The server holds a batch for the person unless they allow EVERY kind of change in it.
    func testABatchWaitsUnlessEveryKindInItIsAllowed() {
        let perms = ChangePermissions(defaults: EphemeralDefaults.make("batch-perms"))
        let server = MCPServer(tools: VerbinalTools.all(model: model()), permissions: perms)
        let layoutOnly: [String: Any] = ["steps": [["tool": "create_slab", "args": ["name": "A"]]]]
        XCTAssertEqual(server.resolvedClass("apply_changes", layoutOnly), .change(.layout))
        let withRemoval: [String: Any] = ["steps": [["tool": "create_slab", "args": ["name": "A"]],
                                                    ["tool": "reset_plates", "args": [:]]]]
        XCTAssertEqual(server.resolvedClass("apply_changes", withRemoval), .change(.everythingAtOnce), "the kind that waits gates the batch")
        XCTAssertFalse(perms.allows(.everythingAtOnce))
    }
}
