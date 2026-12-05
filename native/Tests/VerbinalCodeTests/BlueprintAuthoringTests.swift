import XCTest
import TestSupport
@testable import VerbinalCode

/// Blueprint Mode Phase 3 — the whole authoring surface: every field of the blueprint is reachable by a tool, the same
/// blueprint built in any order is the same file (human ↔ AI symmetry, MCP side), and every edit checks first.
@MainActor
final class BlueprintAuthoringTests: XCTestCase {
    private var root: String!
    override func setUp() async throws {
        root = try TempDir.make("verbinal-bpauthor-")
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root!) }
    }
    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("bpauthor"),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: root + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: root, name: "bp")
        m.repo = RepoModel(root: root, files: [])
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        m.workDidChangeByApp()
        return m
    }
    private func tool(_ m: AppModel, _ name: String, _ args: [String: Any] = [:]) -> String {
        VerbinalTools.all(model: m).first { $0.name == name }!.invoke(args)
    }
    private func dict<T: Encodable>(_ v: T) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) as? [String: Any])
    }
    /// A blueprint as the tool calls that build it: the project, each part, each wire, the flows.
    private func steps(for g: BlueprintGraph, reversed: Bool = false) throws -> [[String: Any]] {
        var project = try dict(g.project); project["flows"] = nil
        var out: [[String: Any]] = [["tool": "update_blueprint", "args": project]]
        let nodes = reversed ? g.nodes.reversed() : g.nodes
        out += try nodes.map { ["tool": "add_blueprint_node", "args": try dict($0)] }
        let edges = reversed ? g.edges.reversed() : g.edges
        out += try edges.map { ["tool": "connect_blueprint_nodes", "args": try dict($0)] }
        out.append(["tool": "update_blueprint", "args": ["flows": try g.flows.map { try dict($0) }]])
        return out
    }
    private var file: String { root + "/" + BlueprintStore.path }

    func testTheWholeFixtureIsBuiltByToolsAlone() throws {
        let fixture = try BlueprintFixtures.signup()
        let m = model()
        let r = tool(m, "apply_changes", ["steps": try steps(for: fixture)])
        XCTAssertTrue(r.hasPrefix("applied"), r)
        XCTAssertEqual(m.blueprint, fixture.canonical, "every field of the fixture reached by a tool")
        // …and what the fixture leaves out, by an update.
        _ = tool(m, "update_blueprint", ["targetNotes": "stack-agnostic"])
        _ = tool(m, "update_blueprint_node", ["id": "account_store", "customSystemPrompt": "Use optimistic locking.", "boundPaths": ["store/accounts"], "building": true])
        _ = tool(m, "update_blueprint_edge", ["from": "account_store", "to": "route_dashboard", "cancelPolicy": "Abort and roll back", "kind": "flow"])
        let g = try XCTUnwrap(m.blueprint)
        XCTAssertEqual(g.project.targetNotes, "stack-agnostic")
        XCTAssertEqual(g.node("account_store")?.customSystemPrompt, "Use optimistic locking.")
        XCTAssertEqual(g.node("account_store")?.boundPaths, ["store/accounts"])
        XCTAssertEqual(g.node("account_store")?.building, true)
        XCTAssertEqual(g.edge("e_store_to_decision")?.cancelPolicy, "Abort and roll back")
        XCTAssertEqual(g.edge("e_store_to_decision")?.kind, .flow)
    }

    func testTheSameBlueprintInAnotherOrderIsTheSameFile() throws {
        let fixture = try BlueprintFixtures.signup()
        let a = model()
        _ = tool(a, "apply_changes", ["steps": try steps(for: fixture)])
        let first = try XCTUnwrap(FileManager.default.contents(atPath: file))
        // Another order, one call at a time, with a part first made bare and filled in after.
        try FileManager.default.removeItem(atPath: file)
        let b = model()
        let bare = fixture.nodes[2]
        var built = try steps(for: fixture, reversed: true)
        built = built.map { step in
            guard (step["args"] as? [String: Any])?["id"] as? String == bare.id, step["tool"] as? String == "add_blueprint_node" else { return step }
            return ["tool": "add_blueprint_node", "args": ["id": bare.id, "shapeID": bare.shapeID, "name": "Store"]]
        }
        for s in built { XCTAssertFalse(tool(b, s["tool"] as! String, s["args"] as! [String: Any]).hasPrefix(ToolOutcome.fail("")), "\(s)") }
        var fill = try dict(bare); fill["shapeID"] = nil
        XCTAssertFalse(tool(b, "update_blueprint_node", fill).hasPrefix(ToolOutcome.fail("")))
        XCTAssertEqual(FileManager.default.contents(atPath: file), first, "the same blueprint, byte for byte")
    }

    func testUpdatingAPart() throws {
        let m = model()
        _ = tool(m, "apply_changes", ["steps": try steps(for: BlueprintFixtures.signup())])
        let before = try XCTUnwrap(m.blueprint?.node("validate_access")?.contracts)
        XCTAssertFalse(tool(m, "update_blueprint_node", ["id": "validate_access", "contracts": ["ensures": ["returns a typed outcome"]]]).hasPrefix(ToolOutcome.fail("")))
        let after = try XCTUnwrap(m.blueprint?.node("validate_access")?.contracts)
        XCTAssertEqual(after.ensures, ["returns a typed outcome"])
        XCTAssertEqual(after.requires, before.requires, "a section not given is left as it was")
        XCTAssertEqual(after.throwsErrors, before.throwsErrors)
        XCTAssertTrue(tool(m, "update_blueprint_node", ["id": "validate_access", "status": "verified"]).contains("worked out from the repository"))
        XCTAssertTrue(tool(m, "update_blueprint_node", ["id": "validate_acess", "intent": "x"]).contains("did you mean “validate_access”"))
        XCTAssertTrue(tool(m, "update_blueprint_node", ["id": "validate_access", "contracts": ["ensure": []]]).contains("unknown key `contracts.ensure`"))
        _ = tool(m, "update_blueprint_node", ["id": "validate_access", "status": "building"])
        XCTAssertEqual(m.blueprintShellsForBuild[BlueprintProjection.slabID("validate_access")]?.building, true, "its ghost breathes")
        _ = tool(m, "update_blueprint_node", ["id": "validate_access", "shapeID": "external"])
        XCTAssertEqual(m.overlay.slabs.first { $0.id == BlueprintProjection.slabID("validate_access") }?.colorHex, "#EC4899", "a new role, its colour")
        XCTAssertEqual(m.islandTags(BlueprintProjection.slabID("validate_access")).prefix(2), ["validate_access", "bp-external"])
    }

    func testRemovingAPartTakesItsWiresAndFlowsAndOneUndoBringsThemBack() throws {
        let m = model()
        _ = tool(m, "apply_changes", ["steps": try steps(for: BlueprintFixtures.signup())])
        m.flushHistory()
        let before = try XCTUnwrap(m.blueprint)
        let r = tool(m, "remove_blueprint_node", ["id": "entry_signup"])
        XCTAssertTrue(r.contains("e_signup_to_validate") && r.contains("user_signup"), r)
        XCTAssertNil(m.blueprint?.node("entry_signup"))
        XCTAssertTrue(m.blueprint?.flows.isEmpty == true)
        XCTAssertFalse(m.overlay.slabs.contains { $0.id == BlueprintProjection.slabID("entry_signup") })
        m.flushHistory()
        XCTAssertEqual(m.boardHistory.undoSteps.last?.name, "Delete Part “Sign-Up Entry”")
        m.undoBoard()
        XCTAssertEqual(m.blueprint, before)
        XCTAssertTrue(m.overlay.slabs.contains { $0.id == BlueprintProjection.slabID("entry_signup") })
    }

    func testWires() throws {
        let m = model()
        _ = tool(m, "apply_changes", ["steps": try steps(for: BlueprintFixtures.signup())])
        XCTAssertFalse(tool(m, "update_blueprint_edge", ["from": "entry_signup", "to": "validate_access", "label": "SignupForm"]).hasPrefix(ToolOutcome.fail("")))
        XCTAssertEqual(m.blueprint?.edge("e_signup_to_validate")?.label, "SignupForm")
        XCTAssertFalse(tool(m, "update_blueprint_edge", ["id": "e_signup_to_validate", "errorPolicy": ""]).hasPrefix(ToolOutcome.fail("")))
        XCTAssertNil(m.blueprint?.edge("e_signup_to_validate")?.errorPolicy, "\"\" clears")
        _ = tool(m, "connect_blueprint_nodes", ["from": "route_dashboard", "to": "entry_signup", "label": "Retry", "kind": "feedback"])
        XCTAssertTrue(tool(m, "update_blueprint_edge", ["from": "route_dashboard", "to": "entry_signup", "kind": ""]).contains("would close the loop"),
                      "un-marking a loop's feedback wire is refused")
        _ = tool(m, "connect_blueprint_nodes", ["from": "entry_signup", "to": "validate_access", "fromPort": "retry", "label": "Again"])
        XCTAssertTrue(tool(m, "remove_blueprint_edge", ["from": "entry_signup", "to": "validate_access"]).contains("2 wires"), "ambiguous: name one by id")
        XCTAssertFalse(tool(m, "remove_blueprint_edge", ["id": "e_entry_signup_validate_access_retry"]).hasPrefix(ToolOutcome.fail("")))
        XCTAssertNil(m.blueprint?.edge("e_entry_signup_validate_access_retry"))
    }

    func testTheProjectAndItsFlows() throws {
        let m = model()
        XCTAssertTrue(tool(m, "update_blueprint", ["name": "onboarding", "summary": "Sign-up."]).hasPrefix("updated the blueprint “onboarding”"),
                      "a project starts a blueprint")
        _ = tool(m, "apply_changes", ["steps": Array(try steps(for: BlueprintFixtures.signup()).dropFirst())])
        XCTAssertTrue(tool(m, "update_blueprint", ["flows": [["id": "f", "name": "F", "trigger": "t", "entry": "nowhere"]]]).contains("names no part"))
        XCTAssertTrue(tool(m, "update_blueprint", ["flows": [["id": "Bad", "entry": "entry_signup"]]]).contains("lowercase"))
        let r = tool(m, "update_blueprint", ["flows": [["id": "from_validation", "name": "Re-check", "trigger": "an admin re-checks", "entry": "validate_access"]]])
        XCTAssertTrue(r.contains("from_validation (3 steps)"), r)
        XCTAssertEqual(m.blueprint?.flows.map(\.id), ["from_validation"], "the list replaces")
    }

    func testTheCatalogAndRegisteringARole() throws {
        let m = model()
        let listed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(tool(m, "list_shape_catalog").utf8)) as? [String: Any])
        let roles = try XCTUnwrap(listed["roles"] as? [[String: Any]])
        XCTAssertEqual(roles.map { $0["id"] as? String }, ["entry", "process", "store", "decision", "view", "external"])
        XCTAssertTrue((roles[2]["systemPrompt"] as? String)?.hasPrefix("ROLE: Persistence & Identity Store Node") == true)

        var cache = try dict(ShapeCatalog.builtIn[2]); cache["id"] = "cache"; cache["displayName"] = "Cache"; cache["geometry"] = "frustum"
        XCTAssertTrue(tool(m, "register_shape_type", ["definition": cache.merging(["colour": "#000000"]) { a, _ in a }]).contains("unknown key `colour`"))
        XCTAssertTrue(tool(m, "register_shape_type", ["definition": cache.merging(["geometry": "blob"]) { _, b in b }]).contains("geometry “blob”"))
        XCTAssertEqual(ToolClass.resolve("register_shape_type", ["definition": cache], fileExists: { _ in false }, madeByAssistant: { _ in false }), .change(.newFiles))
        let r = tool(m, "register_shape_type", ["definition": cache])
        XCTAssertTrue(r.contains("registered") && r.contains("commit it"), r)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root + "/.verbinal-code/shapes/cache.json"))
        XCTAssertEqual(ToolClass.resolve("register_shape_type", ["definition": cache], fileExists: { FileManager.default.fileExists(atPath: self.root + "/" + $0) },
                                         madeByAssistant: { _ in false }), .change(.overwriteCode))
        XCTAssertEqual(ToolClass.resolve("register_shape_type", ["definition": cache, "scope": "global"], fileExists: { _ in true }, madeByAssistant: { _ in false }),
                       .change(.settings))
        XCTAssertTrue(tool(m, "add_blueprint_node", ["shapeID": "cache", "name": "Session Cache", "intent": "Keeps sessions for a short while."]).hasPrefix("added part session_cache"))
        XCTAssertEqual(m.blueprintShellsForBuild[BlueprintProjection.slabID("session_cache")]?.shape, .frustum)
        try Data("{ broken".utf8).write(to: URL(fileURLWithPath: root + "/.verbinal-code/shapes/broken.json"))
        m.reloadShapeCatalog()
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(tool(m, "list_shape_catalog").utf8)) as? [String: Any])
        XCTAssertEqual((again["problems"] as? [[String: Any]])?.first?["id"] as? String, "broken")
    }

    func testRemovingAnAssistantsOwnPartIsTakingBackItsOwnWork() {
        XCTAssertEqual(ToolClass.resolve("remove_blueprint_node", ["id": "a"], fileExists: { _ in false }, madeByAssistant: { $0 == "bp:a" }),
                       .change(.removeAssistantMade))
        XCTAssertEqual(ToolClass.resolve("remove_blueprint_node", ["id": "b"], fileExists: { _ in false }, madeByAssistant: { $0 == "bp:a" }),
                       .change(.removeNotesMarks))
    }
}
