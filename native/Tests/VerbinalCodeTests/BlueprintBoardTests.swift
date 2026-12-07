import XCTest
import Metal
import simd
import TestSupport
@testable import VerbinalCode

/// Blueprint Mode Phase 2 — the tracer bullet: an assistant builds the sign-up chain in ONE batch; each part becomes a
/// slab on its role's tier with its role's ghost standing on it, the wires are there, the file is written, one undo
/// takes it all back; the file loads, is watched, and is never rewritten by a load.
@MainActor
final class BlueprintBoardTests: XCTestCase {
    private var root: String!
    override func setUp() async throws {
        root = try TempDir.make("verbinal-bpboard-")
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root!) }
    }
    private func model(files: [String] = []) -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("bpboard"),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: root + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: root, name: "bp")
        m.repo = RepoModel(root: root, files: files.map { FileEntry(path: $0, loc: 60, bytes: 600) })
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        m.workDidChangeByApp()
        return m
    }
    private func tool(_ m: AppModel, _ name: String, _ args: [String: Any]) -> String {
        VerbinalTools.all(model: m).first { $0.name == name }!.invoke(args)
    }
    /// The sign-up chain as an assistant would send it: four parts and three wires, one call.
    private let chain: [[String: Any]] = [
        ["tool": "add_blueprint_node", "args": ["shapeID": "entry", "name": "Sign-Up Entry", "id": "entry_signup",
                                                "intent": "User enters their email and username to request access.", "boundPaths": ["app/signup"]]],
        ["tool": "add_blueprint_node", "args": ["shapeID": "process", "name": "Validate & Grant Access", "id": "validate_access",
                                                "intent": "Validate the email and username against access policy.",
                                                "contracts": ["throwsErrors": [["name": "AccessDeniedError", "when": "policy denies access"]]]]],
        ["tool": "add_blueprint_node", "args": ["shapeID": "store", "name": "Account Store", "id": "account_store",
                                                "intent": "Create and persist a new account with a unique username.",
                                                "contracts": ["entityFields": [["name": "id", "type": "UUID", "constraints": ["primary_key"]]],
                                                              "throwsErrors": [["name": "DuplicateAccountError", "when": "username taken"]]]]],
        ["tool": "add_blueprint_node", "args": ["shapeID": "decision", "name": "Route Dashboard", "id": "route_dashboard",
                                                "intent": "Route a created account to its dashboard, a denial to its view.",
                                                "contracts": ["states": ["Dashboard", "Denied"]]]],
        ["tool": "connect_blueprint_nodes", "args": ["from": "entry_signup", "to": "validate_access", "label": "SignupRequest"]],
        ["tool": "connect_blueprint_nodes", "args": ["from": "validate_access", "to": "account_store", "label": "ValidatedIdentity"]],
        ["tool": "connect_blueprint_nodes", "args": ["from": "account_store", "to": "route_dashboard", "label": "AccountCreationOutcome"]],
    ]
    private var file: String { root + "/" + BlueprintStore.path }
    private func slab(_ m: AppModel, _ id: String) -> Slab? { m.overlay.slabs.first { $0.id == BlueprintProjection.slabID(id) } }

    func testAChainInOneBatchIsPartsOnTheirTiersAFileAndOneUndo() throws {
        let m = model()
        let r = tool(m, "apply_changes", ["steps": chain])
        XCTAssertTrue(r.hasPrefix("applied 7 steps"), r)
        let g = try XCTUnwrap(m.blueprint)
        XCTAssertEqual(g.topologicalOrder().order, ["entry_signup", "validate_access", "account_store", "route_dashboard"])
        XCTAssertEqual(g.nodes.map(\.id), g.nodes.map(\.id).sorted(), "kept in id order: the file is the same however it was built")
        XCTAssertEqual(g.edges.count, 3)
        // Each part is a slab: named, coloured and tagged by it, standing on its role's tier, left → right in build order.
        let ids = g.topologicalOrder().order
        let geo = m.islandGeometry()
        XCTAssertEqual(ids.map { geo[BlueprintProjection.slabID($0)]?.center.y }, [20, 10, 0, 10])
        let xs = ids.map { geo[BlueprintProjection.slabID($0)]!.center.x }
        XCTAssertEqual(xs, xs.sorted(), "the build order runs left to right")
        XCTAssertEqual(m.islandTags(BlueprintProjection.slabID("account_store")), ["account_store", "bp-store", "blueprint"])
        XCTAssertEqual(slab(m, "account_store")?.colorHex, "#10B981")
        XCTAssertEqual(slab(m, "entry_signup")?.rule?.folders, ["app/signup"])
        XCTAssertTrue(m.placedCollisions().isEmpty)
        // The file is written, canonical.
        XCTAssertEqual(BlueprintStore.load(root: root).graph, g)
        XCTAssertEqual(FileManager.default.contents(atPath: file), try BlueprintStore.encode(g))
        // One undo takes it all back — the parts, their slabs, the file.
        m.flushHistory()
        XCTAssertEqual(m.boardHistory.undoSteps.last?.name, "Start Blueprint")
        m.undoBoard()
        XCTAssertNil(m.blueprint)
        XCTAssertFalse(m.overlay.slabs.contains { $0.blueprintNode != nil })
        XCTAssertFalse(FileManager.default.fileExists(atPath: file), "the file it made goes with it")
        m.redoBoard()
        XCTAssertEqual(m.blueprint, g)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file))
    }

    func testWhereThePersonPutsAPartIsTheirs() throws {
        let m = model()
        _ = tool(m, "apply_changes", ["steps": chain])
        XCTAssertFalse(tool(m, "set_island", ["id": BlueprintProjection.slabID("account_store"), "x": 40, "z": -60]).hasPrefix(ToolOutcome.fail("")))
        _ = tool(m, "add_blueprint_node", ["shapeID": "view", "name": "Dashboard", "intent": "Shows the new account's dashboard."])
        XCTAssertEqual(slab(m, "account_store")?.centerX, 40, "a re-projection never moves a placed part")
        XCTAssertEqual(slab(m, "account_store")?.centerZ, -60)
        XCTAssertEqual(BlueprintProjection.project(m.blueprint, catalog: m.shapeCatalog, onto: m.overlay), m.overlay, "projecting again changes nothing")
        // A part taken out of the graph takes its slab and what the overlay kept for it.
        var g = try XCTUnwrap(m.blueprint)
        g.nodes.removeAll { $0.id == "dashboard" }
        m.applyBlueprint(g)
        XCTAssertNil(slab(m, "dashboard"))
        XCTAssertNil(m.overlay.islandTags[BlueprintProjection.slabID("dashboard")])
    }

    func testAGhostStandsOnlyWhileThePartHasNoCode() throws {
        let m = model()
        _ = tool(m, "apply_changes", ["steps": chain])
        XCTAssertEqual(Set(m.blueprintShellsForBuild.keys), Set(m.blueprint!.nodes.map { BlueprintProjection.slabID($0.id) }))
        XCTAssertEqual(m.blueprintShellsForBuild[BlueprintProjection.slabID("account_store")]?.shape, .cylinder)
        m.repo = RepoModel(root: root, files: [FileEntry(path: "app/signup/SignupForm.swift", loc: 80, bytes: 800)])
        m.requestBoardRebuild()
        // In default pure Blueprint mode, all architecture pieces (built & planned) render with the original shiny holographic wireframe (`ghostBit`).
        XCTAssertEqual(m.blueprintLayer, .blueprint)
        XCTAssertEqual(m.blueprintShellsForBuild[BlueprintProjection.slabID("entry_signup")]?.implemented, true)
        XCTAssertEqual(m.blueprintShellsForBuild[BlueprintProjection.slabID("account_store")]?.implemented, false)
        var bpReq = try XCTUnwrap(m.geometryBuildRequest())
        bpReq.blueprintShells = m.blueprintShellsForBuild
        let bpBoard = BoardScene.build(bpReq)
        XCTAssertTrue(bpBoard.instancesByClass[.cone]?.contains { $0.flags & BoardScene.ghostBit != 0 } == true,
                      "built architecture piece keeps the original shiny holographic wireframe (`ghostBit`) in pure Blueprint mode")
        XCTAssertTrue(bpBoard.instancesByClass[.cylinder]?.contains { $0.flags & BoardScene.ghostBit != 0 } == true,
                      "planned architecture piece keeps the original shiny holographic wireframe (`ghostBit`)")

        // In Both (convergence) mode, real code stands on the slab so the ghost shell disappears.
        m.blueprintLayer = .both
        XCTAssertNil(m.blueprintShellsForBuild[BlueprintProjection.slabID("entry_signup")], "in Both mode, its code stands there now")
        XCTAssertEqual(m.blueprintShellsForBuild.count, 3)

        var request = try XCTUnwrap(m.geometryBuildRequest())
        request.blueprintShells = m.blueprintShellsForBuild
        let board = BoardScene.build(request)
        let key = BlueprintProjection.slabID("account_store")
        let ghost = try XCTUnwrap(board.instancesByClass[.cylinder]?.first { $0.flags & BoardScene.ghostBit != 0 })
        XCTAssertEqual(ghost.model.columns.3.y, 0, accuracy: 0.01, "it stands on its slab, on the ground tier")
        XCTAssertTrue(board.picks.contains { if case .base(key) = $0.target, $0.shape == .cylinder { return true }; return false },
                      "it picks as its island")
    }

    func testAHoveredOrSelectedGhostStaysAGhost() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let m = model()
        _ = tool(m, "apply_changes", ["steps": chain])
        var request = try XCTUnwrap(m.geometryBuildRequest())
        request.blueprintShells = m.blueprintShellsForBuild
        var shells = request.blueprintShells
        shells[BlueprintProjection.slabID("validate_access")]?.building = true
        request.blueprintShells = shells
        let board = BoardScene.build(request)
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let renderer = try Renderer(context: ctx, camera: Camera())
        renderer.setScene(board, animate: false)
        let gi = try XCTUnwrap(board.picks.firstIndex { $0.shape == .prism && { if case .base = $0.target { return true }; return false }($0) && !$0.backdrop })
        guard case .base(let key) = board.picks[gi].target else { return XCTFail() }
        XCTAssertEqual(renderer.flagsForTest(pick: gi), BoardScene.ghostBit | BoardScene.buildingBit)
        renderer.setHover(id: key)
        XCTAssertEqual(renderer.flagsForTest(pick: gi).map { $0 & 0xC00 }, BoardScene.ghostBit | BoardScene.buildingBit, "hovered: still a ghost")
        renderer.setSelection([key])
        XCTAssertEqual(renderer.flagsForTest(pick: gi).map { $0 & 0xC00 }, BoardScene.ghostBit | BoardScene.buildingBit, "selected: still a ghost")
    }

    func testTheFileLoadsIsWatchedAndIsNeverRewrittenByALoad() throws {
        let fixture = try BlueprintFixtures.signupData()   // hand-formatted (not the app's own encoding)
        try FileManager.default.createDirectory(atPath: root + "/.verbinal-code", withIntermediateDirectories: true)
        try fixture.write(to: URL(fileURLWithPath: file))
        let m = model()
        m.loadBlueprintFromRepo()
        XCTAssertEqual(m.blueprint, try BlueprintFixtures.signup().canonical)
        XCTAssertEqual(FileManager.default.contents(atPath: file), fixture, "a load never writes the file back")
        XCTAssertEqual(m.overlay.slabs.filter { $0.blueprintNode != nil }.count, 4, "its parts are on the board")
        // A broken edit on disk: said, and the board keeps the blueprint it had.
        try Data("{ \"nodes\": [ oops".utf8).write(to: URL(fileURLWithPath: file))
        m.applyRepoChanges([BlueprintStore.path], structural: false)
        XCTAssertNotNil(m.blueprintProblem)
        XCTAssertEqual(m.blueprint?.nodes.count, 4)
        // A good edit on disk (a teammate's pull): adopted, and its slabs follow.
        var g = try BlueprintFixtures.signup()
        g.nodes.append(BlueprintNode(id: "dashboard", shapeID: "view", name: "Dashboard", intent: "Shows the new account's dashboard."))
        try BlueprintStore.encode(g).write(to: URL(fileURLWithPath: file))
        m.applyRepoChanges([BlueprintStore.path], structural: false)
        XCTAssertNil(m.blueprintProblem)
        XCTAssertEqual(m.blueprint, g.canonical)
        XCTAssertNotNil(slab(m, "dashboard"))
    }

    func testEveryToolRefusesWhatItCantDoAndSaysWhy() {
        let m = model()
        XCTAssertTrue(tool(m, "connect_blueprint_nodes", ["from": "a", "to": "b"]).contains("there is no blueprint yet"))
        XCTAssertTrue(tool(m, "add_blueprint_node", ["shapeID": "blob", "name": "X"]).contains("no role “blob”"))
        XCTAssertTrue(tool(m, "add_blueprint_node", ["shapeID": "store", "name": "X", "id": "Bad Id"]).contains("lowercase"))
        XCTAssertTrue(tool(m, "add_blueprint_node", ["shapeID": "store", "name": "X", "contracts": ["entity": []]]).contains("unknown key `contracts.entity`"))
        XCTAssertTrue(tool(m, "add_blueprint_node", ["shapeID": "store", "name": "X", "boundPaths": ["../etc"]]).contains("repo-relative"))
        XCTAssertNil(m.blueprint, "nothing was made by any of them")
        _ = tool(m, "apply_changes", ["steps": chain])
        XCTAssertTrue(tool(m, "add_blueprint_node", ["shapeID": "store", "name": "X", "id": "account_store"]).contains("already there"))
        XCTAssertTrue(tool(m, "connect_blueprint_nodes", ["from": "acount_store", "to": "entry_signup"]).contains("did you mean “account_store”"))
        XCTAssertTrue(tool(m, "connect_blueprint_nodes", ["from": "entry_signup", "to": "validate_access"]).contains("already wired"))
        XCTAssertTrue(tool(m, "connect_blueprint_nodes", ["from": "route_dashboard", "to": "entry_signup", "kind": "import"]).contains("kind “import”"))
        let loop = tool(m, "connect_blueprint_nodes", ["from": "route_dashboard", "to": "entry_signup", "label": "Retry"])
        XCTAssertTrue(loop.contains("would close the loop") && loop.contains("kind: feedback"), loop)
        let fb = tool(m, "connect_blueprint_nodes", ["from": "route_dashboard", "to": "entry_signup", "label": "Retry", "kind": "feedback"])
        XCTAssertTrue(fb.hasPrefix("wired"), fb)
        // A batch with one bad step changes nothing.
        let before = m.blueprint
        let r = tool(m, "apply_changes", ["steps": [["tool": "add_blueprint_node", "args": ["shapeID": "view", "name": "V"]],
                                                     ["tool": "connect_blueprint_nodes", "args": ["from": "v", "to": "nowhere"]]]])
        XCTAssertTrue(r.contains("nothing changed"), r)
        XCTAssertEqual(m.blueprint, before)
    }

    func testGetBlueprintSaysWhatThereIs() throws {
        let m = model()
        let empty = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(tool(m, "get_blueprint", [:]).utf8)) as? [String: Any])
        XCTAssertTrue(empty["blueprint"] is NSNull)
        XCTAssertEqual((empty["roles"] as? [[String: Any]])?.count, 6)
        _ = tool(m, "apply_changes", ["steps": chain])
        let out = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(tool(m, "get_blueprint", [:]).utf8)) as? [String: Any])
        XCTAssertEqual(out["order"] as? [String], ["entry_signup", "validate_access", "account_store", "route_dashboard"])
        XCTAssertEqual((out["kinds"] as? [String: String])?["e_account_store_route_dashboard"], "flow")
        XCTAssertEqual((out["slabs"] as? [String: String])?["account_store"], "slab:bp-account_store")
        let lint = try XCTUnwrap(out["lint"] as? [String: Any])
        XCTAssertEqual(lint["summary"] as? String, "lint: clean")
    }
}
