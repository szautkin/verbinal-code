import XCTest
import SwiftUI
import TestSupport
@testable import VerbinalCode

/// Blueprint Mode Phase 5 — a new project, and authoring by hand: GitInit (sandbox-correct, never an invented author),
/// the starter example, the dock / wiring / card paths giving the SAME file as an assistant's tools (spec 01 §3:
/// human ↔ AI symmetry, UI side), the card's text forms, the layer toggle, the key, and the dock as board chrome.
@MainActor
final class BlueprintUITests: XCTestCase {
    private var root: String!
    override func setUp() async throws {
        root = try TempDir.make("verbinal-bpui-")
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root!) }
    }

    // MARK: a new project

    private final class FakeGit: GitRunning, @unchecked Sendable {
        var calls: [[String]] = []
        let commits: Bool
        init(commits: Bool) { self.commits = commits }
        func run(_ args: [String]) -> String? {
            calls.append(args)
            if args.contains("commit") { return commits ? "" : nil }
            return ""
        }
    }

    func testANewProjectHasItsBlueprintItsSpecsAndGitWithoutAnInventedAuthor() throws {
        let dir = root + "/onboarding"
        let git = FakeGit(commits: false)
        let r = try GitInit.createProject(at: dir, name: "onboarding", summary: "Sign-up.", git: git)
        XCTAssertTrue(r.gitInitialized); XCTAssertFalse(r.committed)
        XCTAssertTrue(r.warning?.contains("staged") == true, "no identity: staged, and said")
        XCTAssertEqual(BlueprintStore.load(root: dir).graph?.project.name, "onboarding")
        XCTAssertEqual(BlueprintStore.load(root: dir).graph?.project.summary, "Sign-up.")
        let arch = try String(contentsOfFile: dir + "/spec/ARCHITECTURE.md", encoding: .utf8)
        XCTAssertEqual(SpecFiles.state(of: arch), .ours(edited: false), "the first specs are the compiler's, so a compile may rewrite them")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir + "/.gitignore"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir + "/" + ShapeCatalog.projectFolder + "/.gitkeep"))
        let commit = try XCTUnwrap(git.calls.first { $0.contains("commit") })
        XCTAssertTrue(commit.contains("user.useConfigOnly=true"), "git may never make up who wrote it")
        XCTAssertTrue(try GitInit.createProject(at: root + "/second", name: "s", summary: "", git: FakeGit(commits: true)).committed)
        XCTAssertThrowsError(try GitInit.createProject(at: dir, name: "again", summary: "", git: git), "a folder with files is never a new project")
    }

    func testANewProjectWithRealGit() throws {
        guard SystemGitRunner.isAvailable else { throw XCTSkip("no git") }
        let dir = root + "/real"
        let r = try GitInit.createProject(at: dir, name: "real", summary: "", starter: BlueprintExamples.signup)
        XCTAssertTrue(r.gitInitialized)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir + "/.git"))
        let listed = SystemGitRunner.shared.run(["-C", dir, "ls-files", "--cached"]) ?? ""
        XCTAssertTrue(listed.contains(BlueprintStore.path), "the blueprint is in git (committed or staged): \(listed)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir + "/spec/modules/account_store.psl"), "the example's specs are there from the start")
    }

    func testTheCompiledSpecsAreSkippedFromTheBoardUnlessTheFolderIsThePersons() throws {
        let dir = root + "/skip"
        _ = try GitInit.createProject(at: dir, name: "skip", summary: "", git: FakeGit(commits: true))
        let layout = try String(contentsOfFile: dir + "/" + RepoOverlayStore.relPath, encoding: .utf8)
        XCTAssertTrue(layout.contains("\"spec\""), "a new project's layout file skips spec/: \(layout)")

        let m = model("bpui-skip", at: root + "/existing")
        m.repo = RepoModel(root: root + "/existing", files: [FileEntry(path: "lib/A.swift", loc: 40, bytes: 400)])
        m.applyBlueprint(try BlueprintFixtures.signup())
        XCTAssertTrue(m.overlay.excludedDirs.contains("spec"), "a blueprint started here skips its specs, in the same change")

        let own = root + "/own"
        try FileManager.default.createDirectory(atPath: own + "/spec", withIntermediateDirectories: true)
        try "# my specs\n".write(toFile: own + "/spec/notes.md", atomically: true, encoding: .utf8)
        let o = model("bpui-own", at: own)
        o.repo = RepoModel(root: own, files: [FileEntry(path: "spec/notes.md", loc: 1, bytes: 12)])
        o.applyBlueprint(try BlueprintFixtures.signup())
        XCTAssertFalse(o.overlay.excludedDirs.contains("spec"), "a spec/ folder of the person's own stays on the board")
    }

    func testTheStarterExampleIsTheFixture() throws {
        XCTAssertEqual(BlueprintExamples.signup, try BlueprintFixtures.signup().canonical)
    }

    func testInitArchitectureProjectCreatesAtAPathInTheDevelopmentBuild() throws {
        let m = AppModel(defaults: ephemeralDefaults("bpui-init"), autoLoadOnInit: false, liveWatcher: false)
        let r = VerbinalTools.all(model: m).first { $0.name == "init_architecture_project" }!
            .invoke(["name": "shop", "starter": "signup", "path": root + "/shop"])
        XCTAssertTrue(r.hasPrefix("created \(root!)/shop"), r)
        XCTAssertEqual(BlueprintStore.load(root: root + "/shop").graph?.nodes.count, 4)
        XCTAssertTrue(VerbinalTools.all(model: m).first { $0.name == "init_architecture_project" }!
            .invoke(["name": "shop", "path": root + "/shop"]).contains("already has files"))
        XCTAssertEqual(ToolClass.of("init_architecture_project"), .change(.projects))
    }

    // MARK: by hand = by tool

    private func model(_ label: String, at dir: String) -> AppModel {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let m = AppModel(defaults: ephemeralDefaults(label),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: dir + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: dir, name: label)
        m.repo = RepoModel(root: dir, files: [])
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        m.workDidChangeByApp()
        return m
    }

    func testBuildingByHandIsTheSameFileAsBuildingByTool() throws {
        // By hand: the dock, the card's fields, Connect → and a click, the label prompt.
        let hand = model("bpui-hand", at: root + "/hand/shop")   // the same folder name: the project is named after it
        hand.addBlueprintPart("entry")
        XCTAssertEqual(hand.blueprintPinRequest, BlueprintProjection.slabID("entry"), "the new part's card opens")
        hand.addBlueprintPart("process")
        hand.addBlueprintPart("store")
        _ = hand.blueprintActions.updateBlueprintNode(["id": "entry", "intent": "Takes the sign-up form."])
        _ = hand.blueprintActions.updateBlueprintNode(["id": "store", "contracts": ["entityFields": [["name": "id", "type": "UUID", "constraints": ["primary_key"]]]]])
        hand.startWiring(from: "entry")
        XCTAssertNil(hand.finishWiring(onSlab: "base:somewhere").flatMap { $0 }, "a click on anything but a part stops the wiring")
        XCTAssertNil(hand.blueprintWiringFrom)
        hand.startWiring(from: "entry")
        hand.finishWiring(onSlab: BlueprintProjection.slabID("process"))
        XCTAssertEqual(hand.blueprintLabelPrompt, "e_entry_process", "the wire asks what travels on it")
        _ = hand.blueprintActions.updateBlueprintEdge(["id": "e_entry_process", "label": "SignupForm"])
        hand.startWiring(from: "process")
        hand.finishWiring(onSlab: BlueprintProjection.slabID("store"))

        // By tool, in another order.
        let tool = model("bpui-tool", at: root + "/tool/shop")
        let call = { (name: String, args: [String: Any]) in _ = VerbinalTools.all(model: tool).first { $0.name == name }!.invoke(args) }
        call("add_blueprint_node", ["shapeID": "store", "name": "Store", "contracts": ["entityFields": [["name": "id", "type": "UUID", "constraints": ["primary_key"]]]]])
        call("add_blueprint_node", ["shapeID": "process", "name": "Process"])
        call("add_blueprint_node", ["shapeID": "entry", "name": "Entry", "intent": "Takes the sign-up form."])
        call("connect_blueprint_nodes", ["from": "process", "to": "store"])
        call("connect_blueprint_nodes", ["from": "entry", "to": "process", "label": "SignupForm"])

        XCTAssertEqual(FileManager.default.contents(atPath: root + "/hand/shop/" + BlueprintStore.path),
                       FileManager.default.contents(atPath: root + "/tool/shop/" + BlueprintStore.path), "the same blueprint, byte for byte")
    }

    func testTheCardsTextFormsRoundTrip() {
        let fields = [BlueprintField(name: "id", type: "UUID", constraints: ["primary_key"]), BlueprintField(name: "email", type: "Text")]
        XCTAssertEqual(BlueprintCardText.fields(from: BlueprintCardText.fields(fields)), fields)
        XCTAssertEqual(BlueprintCardText.fields(from: "name\n  age: Number [non_negative, max:150]  \n\n"),
                       [BlueprintField(name: "name", type: "Text"), BlueprintField(name: "age", type: "Number", constraints: ["non_negative", "max:150"])])
        let errors = [BlueprintErrorSpec(name: "Taken", when: "the name is in use", handling: "ask for another"), BlueprintErrorSpec(name: "Down", when: "the store is down", handling: nil)]
        XCTAssertEqual(BlueprintCardText.errors(from: BlueprintCardText.errors(errors)), errors)
        XCTAssertEqual(BlueprintCardText.errors(from: "Late: it times out -> retry once"), [BlueprintErrorSpec(name: "Late", when: "it times out", handling: "retry once")])
    }

    // MARK: the board

    func testTheLayerToggleTheKeyAndTheDockAsChrome() throws {
        let m = model("bpui-board", at: root + "/board")
        m.repo = RepoModel(root: root + "/board", files: [FileEntry(path: "lib/Old.swift", loc: 40, bytes: 400)])
        m.requestBoardRebuild()
        m.applyBlueprint(try BlueprintFixtures.signup())
        XCTAssertTrue(m.boardKeyEntries().contains { $0.id == "blueprint:ghost" })
        XCTAssertTrue(m.boardKeyEntries().contains { $0.id == "blueprint:wire" })
        let codeIslands = Set(m.effectivePartition.keyByFile.values).filter { BlueprintProjection.nodeID(ofSlab: $0) == nil }
        XCTAssertFalse(codeIslands.isEmpty)
        m.blueprintLayer = .blueprint
        XCTAssertTrue(codeIslands.isSubset(of: m.hiddenIslandsForBuild), "the plan alone: the code's islands step aside")
        m.blueprintLayer = .code
        XCTAssertTrue(m.blueprintShellsForBuild.isEmpty && m.blueprintWires.isEmpty, "the code alone: no ghosts, no wires")
        XCTAssertFalse(m.boardKeyEntries().contains { $0.id.hasPrefix("blueprint:") }, "the key says only what is on")
        m.blueprintLayer = .both

        m.boardFrame = CGRect(x: 0, y: 0, width: 1200, height: 800)
        m.blueprintDockFrame = CGRect(x: 300, y: 700, width: 600, height: 60)
        let room = try XCTUnwrap(m.boardRoom())
        XCTAssertTrue(room.chrome.contains { $0.intersects(CGRect(x: 310, y: 710, width: 10, height: 10)) }, "cards keep off the dock; Center & Fit frames above it")
    }

    func testTheDockAndTheCardRender() throws {
        let m = model("bpui-render", at: root + "/render")
        m.applyBlueprint(try BlueprintFixtures.signup())
        let dock = SnapshotHost.render(ShapeDock(model: m), size: NSSize(width: 760, height: 70))
        let card = SnapshotHost.render(BlueprintCard(model: m, nodeID: "account_store", pinned: true), size: NSSize(width: 340, height: 520))
        guard let dock, let card else { throw XCTSkip("no offscreen backing here") }
        XCTAssertGreaterThan(EditorRender.lightPixels(dock), 100, "the dock draws its roles")
        XCTAssertGreaterThan(EditorRender.lightPixels(card), 100, "the card draws its part")
        _ = SnapshotHost.renderPNG(BlueprintCard(model: m, nodeID: "account_store", pinned: true), size: NSSize(width: 340, height: 520),
                                   to: "/tmp/verbinal-blueprint-card.png")
        _ = SnapshotHost.renderPNG(ShapeDock(model: m), size: NSSize(width: 760, height: 70), to: "/tmp/verbinal-blueprint-dock.png")
    }
}
