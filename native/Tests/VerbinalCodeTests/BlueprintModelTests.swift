import XCTest
import TestSupport
@testable import VerbinalCode

/// Blueprint Mode Phase 1: the model, the shape catalog, the store and the linter — headless.
@MainActor
final class BlueprintModelTests: XCTestCase {
    private let catalog = ShapeCatalog.builtInOnly
    private var root: String!
    override func setUp() async throws {
        root = try TempDir.make("verbinal-blueprint-")
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root!) }
    }

    private func node(_ id: String, _ shape: String, intent: String = "does the one thing it is for", _ c: BlueprintContracts = .init()) -> BlueprintNode {
        BlueprintNode(id: id, shapeID: shape, name: id.capitalized, intent: intent, contracts: c)
    }
    private func rules(_ g: BlueprintGraph) -> [String] { BlueprintLinter.lint(g, catalog: catalog).map(\.rule) }

    // MARK: the fixture

    func testTheSignupChainIsCleanAndKeepsEveryKey() throws {
        let g = try BlueprintFixtures.signup()
        XCTAssertEqual(g.nodes.map(\.id), ["entry_signup", "validate_access", "account_store", "route_dashboard"])
        XCTAssertEqual(BlueprintLinter.lint(g, catalog: catalog).map(\.line), [], "the valid chain raises nothing")
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: BlueprintFixtures.signupData()) as? [String: Any])
        XCTAssertEqual(BlueprintGraph.problems(in: raw), [])
        // Decoding then encoding loses nothing: the re-encoded file decodes to the same graph and says the same.
        let again = try JSONDecoder().decode(BlueprintGraph.self, from: BlueprintStore.encode(g))
        XCTAssertEqual(again, g.canonical, "…in the one order the app writes")
    }

    func testOrderKindsFlowsAndRecords() throws {
        let g = try BlueprintFixtures.signup()
        XCTAssertEqual(g.topologicalOrder().order, ["entry_signup", "validate_access", "account_store", "route_dashboard"])
        XCTAssertNil(g.topologicalOrder().cycle)
        XCTAssertEqual(g.edges.map { catalog.kind(of: $0, in: g) }, [.call, .call, .flow], "down or level is a call; up (store → decision) is a flow")
        XCTAssertEqual(g.steps(of: g.flows[0]), g.topologicalOrder().order)
        XCTAssertEqual(g.recordFields(of: g.edges[0]).map(\.name), ["email", "username"], "an entry's one output IS the record: its inputs")
        XCTAssertEqual(g.recordFields(of: g.edges[1]).map(\.name), ["email", "username", "grantedAt"])
    }

    func testTheOrderIsStableAndALoopIsNamed() {
        var g = BlueprintGraph(project: .init(name: "p"), nodes: ["c", "a", "b", "d"].map { node($0, "process") })
        g.edges = [BlueprintEdge(from: "a", to: "c"), BlueprintEdge(from: "b", to: "c")]
        XCTAssertEqual(g.topologicalOrder().order, ["a", "b", "c", "d"], "ties broken by id")
        g.edges += [BlueprintEdge(from: "c", to: "d"), BlueprintEdge(from: "d", to: "b")]
        let loop = g.topologicalOrder().cycle
        XCTAssertEqual(loop.map { Set($0) }, Set(["b", "c", "d"]))
        XCTAssertEqual(loop?.first, loop?.last, "a loop names its first part again at the end")
        g.edges[3].kind = .feedback
        XCTAssertNil(g.topologicalOrder().cycle, "a feedback wire is a meant loop")
        XCTAssertEqual(g.topologicalOrder().order, ["a", "b", "c", "d"])
    }

    // MARK: the linter — each rule, once

    func testErrors() {
        var g = BlueprintGraph(project: .init(name: "p"), nodes: [node("a", "entry"), node("b", "process"), node("Bad Id", "process"), node("c", "nope")])
        g.nodes.append(node("a", "process"))
        g.edges = [BlueprintEdge(id: "e1", from: "a", to: "b", label: "x"), BlueprintEdge(id: "e1", from: "b", to: "zzz", label: "y")]
        let r = rules(g)
        XCTAssertEqual(r.filter { $0 == "BP-E01" }.count, 1, "the unknown shape")
        XCTAssertEqual(r.filter { $0 == "BP-E02" }.count, 1, "the wire to nothing")
        XCTAssertEqual(r.filter { $0 == "BP-E03" }.count, 3, "a bad id, a duplicate part id, a duplicate wire id")
        var loop = BlueprintGraph(project: .init(name: "p"), nodes: [node("a", "process"), node("b", "process")],
                                  edges: [BlueprintEdge(from: "a", to: "b", label: "x"), BlueprintEdge(from: "b", to: "a", label: "y")])
        XCTAssertTrue(rules(loop).contains("BP-E04"))
        loop.edges[1].kind = .feedback
        XCTAssertFalse(rules(loop).contains("BP-E04"))
    }

    func testWarningsEachFireWhereTheyShould() throws {
        let clean = try BlueprintFixtures.signup()
        func with(_ change: (inout BlueprintGraph) -> Void) -> [String] { var g = clean; change(&g); return rules(g) }
        XCTAssertEqual(with { $0.nodes[1].intent = "validate" }, ["BP-W01"])
        XCTAssertEqual(with { $0.nodes[0].shapeID = "view"; $0.nodes[0].contracts = .init() }.filter { $0 == "BP-W02" }, ["BP-W02"])
        XCTAssertEqual(with { $0.nodes[3].contracts.states = ["Only"] }, ["BP-W03"], "one outcome is no decision")
        XCTAssertEqual(with { $0.nodes[3].contracts.states = []
            $0.nodes.append(BlueprintNode(id: "dash", shapeID: "view", name: "Dashboard", intent: "shows the new account's dashboard"))
            $0.nodes.append(BlueprintNode(id: "deny", shapeID: "view", name: "Denied", intent: "says why access was denied"))
            $0.edges += [BlueprintEdge(from: "route_dashboard", to: "dash", fromPort: "granted", label: "Account"),
                         BlueprintEdge(from: "route_dashboard", to: "deny", label: "Reason")]
        }, ["BP-W03"], "an unnamed branch")
        XCTAssertEqual(with { $0.nodes[2].contracts.throwsErrors = []; $0.edges[2].errorPolicy = nil }, ["BP-W04"])
        XCTAssertEqual(with { $0.nodes.append(BlueprintNode(id: "lonely", shapeID: "view", name: "Lonely", intent: "a view no one reaches")) }, ["BP-W05"])
        XCTAssertEqual(with { $0.edges[0].label = "" }, ["BP-W06"])
        XCTAssertEqual(with { $0.nodes[2].contracts.entityFields[0].constraints = [] }, ["BP-W07"])
        XCTAssertEqual(with { $0.nodes[1].contracts.outputs = [] }, ["BP-W08"], "ValidatedIdentity would have no fields")
        XCTAssertEqual(with { $0.edges.append(BlueprintEdge(from: "entry_signup", to: "account_store", label: "Shortcut")) }, ["BP-W09"],
                       "an entry calling a store straight is what its role forbids")
        XCTAssertEqual(with { $0.edges.append(BlueprintEdge(from: "entry_signup", to: "account_store", label: "Shortcut", kind: .flow)) }, [],
                       "handing a result on is not a call")
    }

    func testTheLinterIsFastEnoughForEveryKeystroke() {
        var g = BlueprintGraph(project: .init(name: "p"), nodes: (0..<200).map { node("n\($0)", $0 % 3 == 0 ? "store" : "process") })
        g.edges = (1..<200).map { BlueprintEdge(from: "n\($0 - 1)", to: "n\($0)", label: "x") }
        let t = CFAbsoluteTimeGetCurrent()
        _ = BlueprintLinter.lint(g, catalog: catalog)
        let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
        print("[perf] lint 200 parts: \(String(format: "%.2f", ms)) ms")
        XCTAssertLessThan(ms, 10, "debug build; release is well under 1 ms")
    }

    // MARK: the catalog

    func testTheSixBuiltInRolesRoundTripThroughTheirOwnFormat() throws {
        XCTAssertEqual(ShapeCatalog.builtInOnly.ordered.map(\.id), ["entry", "process", "store", "decision", "view", "external"])
        for a in ShapeCatalog.builtIn {
            XCTAssertEqual(ShapeCatalog.problems(a), [], a.id)
            XCTAssertNotNil(a.shapeClass, "\(a.id) is drawn with a mesh the renderer has")
            XCTAssertEqual(try JSONDecoder().decode(ShapeArchetype.self, from: ShapeCatalog.encode(a)), a, "\(a.id): the JSON format holds a built-in exactly")
        }
        XCTAssertEqual(ShapeCatalog.builtIn.map(\.defaultElevation), [20, 10, 0, 10, 20, 20], "the recipes' tiers (D11)")
    }

    func testProjectShapesOverrideAndABrokenFileStaysListed() throws {
        let project = root + "/" + ShapeCatalog.projectFolder, global = root + "/global"
        for d in [project, global] { try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
        var cache = ShapeCatalog.builtIn[2]; cache.id = "cache"; cache.displayName = "Cache"; cache.geometry = "frustum"
        try ShapeCatalog.encode(cache).write(to: URL(fileURLWithPath: global + "/cache.json"))
        var mine = cache; mine.color = "#14B8A6"
        try ShapeCatalog.encode(mine).write(to: URL(fileURLWithPath: project + "/cache.json"))
        var store = ShapeCatalog.builtIn[2]; store.summary = "our store"
        try ShapeCatalog.encode(store).write(to: URL(fileURLWithPath: project + "/store.json"))
        try Data("{ not json".utf8).write(to: URL(fileURLWithPath: project + "/broken.json"))
        var bad = cache; bad.id = "blob"; bad.geometry = "blob"
        try ShapeCatalog.encode(bad).write(to: URL(fileURLWithPath: project + "/blob.json"))

        let c = ShapeCatalog.load(root: root, globalFolder: URL(fileURLWithPath: global))
        XCTAssertEqual(c["cache"]?.color, "#14B8A6", "the project's beats the person's")
        XCTAssertEqual(c["store"]?.summary, "our store", "a project shape replaces a built-in one")
        XCTAssertEqual(c.ordered.map(\.id), ["entry", "process", "store", "decision", "view", "external", "cache"])
        let broken = c.entries.filter { $0.problem != nil }
        XCTAssertEqual(Set(broken.map(\.id)), ["broken", "blob"], "both listed, neither used")
        XCTAssertTrue(broken.first { $0.id == "blob" }!.problem!.contains("geometry “blob”"))
        XCTAssertNil(c["blob"])
    }

    // MARK: the store

    func testTheStoreIsByteDeterministicAndShowsAProblemRatherThanDroppingTheFile() throws {
        let g = try BlueprintFixtures.signup()
        XCTAssertTrue(try BlueprintStore.save(g, root: root))
        let first = try Data(contentsOf: URL(fileURLWithPath: root + "/" + BlueprintStore.path))
        XCTAssertFalse(try BlueprintStore.save(g, root: root), "the same blueprint twice: no write")
        XCTAssertEqual(BlueprintStore.load(root: root).graph, g.canonical)
        XCTAssertEqual(try BlueprintStore.encode(BlueprintStore.load(root: root).graph!), first)
        XCTAssertEqual(first.last, UInt8(ascii: "\n"))
        let text = String(decoding: first, as: UTF8.self)
        XCTAssertFalse(text.contains("\"building\""), "a key is written only when it says something")
        XCTAssertFalse(text.contains("\\/"), "no escaped slashes")

        XCTAssertFalse(BlueprintStore.load(root: root + "/nowhere").exists)
        try Data("{\"nodes\": [{\"id\": \"a\", \"shapeID\": \"entry\", \"name\": \"A\", \"contract\": {}}]}".utf8)
            .write(to: URL(fileURLWithPath: root + "/" + BlueprintStore.path))
        let typo = BlueprintStore.load(root: root)
        XCTAssertNil(typo.graph)
        XCTAssertTrue(typo.problem?.contains("unknown key `nodes[0].contract`") == true, typo.problem ?? "")
        try Data("{\"nodes\": [{\"id\": \"a\"}]}".utf8).write(to: URL(fileURLWithPath: root + "/" + BlueprintStore.path))
        XCTAssertTrue(BlueprintStore.load(root: root).problem?.contains("missing `nodes[0].shapeID`") == true)
        try Data("{\"edges\": [{\"from\": \"a\", \"to\": \"b\", \"kind\": \"import\"}]}".utf8).write(to: URL(fileURLWithPath: root + "/" + BlueprintStore.path))
        XCTAssertTrue(BlueprintStore.load(root: root).problem?.contains("kind is “import”") == true)
    }

    func testIdsFromNames() {
        XCTAssertEqual(BlueprintGraph.slug("Validate & Grant Access"), "validate_grant_access")
        XCTAssertEqual(BlueprintGraph.slug("2FA Check"), "n_2fa_check")
        XCTAssertTrue(BlueprintGraph.isSlug("account_store")); XCTAssertFalse(BlueprintGraph.isSlug("Account"))
        let g = BlueprintGraph(project: .init(name: "p"), nodes: [node("store", "store"), node("store_2", "store")])
        XCTAssertEqual(g.freeID("store"), "store_3")
    }

    // MARK: undo, provenance

    func testTheBlueprintIsPartOfTheAuthoredWork() throws {
        let m = AppModel(defaults: ephemeralDefaults("blueprint"), autoLoadOnInit: false, liveWatcher: false)
        m.flushHistory()
        let g = try BlueprintFixtures.signup()
        m.blueprint = g
        m.flushHistory()
        XCTAssertEqual(m.boardHistory.undoSteps.last?.title, "Start Blueprint")
        XCTAssertTrue(m.authoredState.entityKeys.contains("bp:account_store"))
        var edited = g; edited.nodes[2].intent = "Create the account."
        m.blueprint = edited
        m.flushHistory()
        XCTAssertEqual(m.boardHistory.undoSteps.last?.title, "Edit “Account Store”")
        m.undoBoard()
        XCTAssertEqual(m.blueprint, g)
        m.undoBoard()
        XCTAssertNil(m.blueprint)
    }
}
