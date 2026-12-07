import XCTest
import TestSupport
@testable import VerbinalCode

/// Blueprint Mode Phase 6 — convergence and verification:
/// - Files written for `entry_signup` and `validate_access` turn those two solid and clear `building`.
/// - Colocated or referencing test files are counted per part.
/// - An illegal call/import from `account_store` to `entry_signup` lights red and `verify_blueprint` names the file pair.
/// - "Play" on a part's card launches the flow that passes through it (or the whole chain when there are no named flows).
@MainActor
final class BlueprintConvergenceTests: XCTestCase {
    private var root: String!

    override func setUp() async throws {
        root = try TempDir.make("verbinal-bpconv-")
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root!) }
    }

    private func model(files: [FileEntry] = []) -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("bpconv"),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: root + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: root, name: "bpconv")
        m.repo = RepoModel(root: root, files: files)
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        m.workDidChangeByApp()
        return m
    }

    private func tool(_ m: AppModel, _ name: String, _ args: [String: Any] = [:]) -> String {
        VerbinalTools.all(model: m).first { $0.name == name }!.invoke(args)
    }

    private func write(_ rel: String, _ body: String) throws {
        let url = URL(fileURLWithPath: root).appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try body.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Re-runs real parsing + call-graph analysis on the current disk files under `root` and commits them to `m`,
    /// mirroring `AppModel.analyze` / `applyRepoChanges`.
    private func analyzeDisk(_ m: AppModel, paths: [String]) async {
        let entries = paths.compactMap { RepoLoader.statFile(root: root, path: $0) }
        let repo = RepoModel(root: root, files: entries)
        m.repo = repo
        let outcome = await Analyzer.run(repo: repo, readRoot: root, live: false, freshOnly: true,
                                         projID: nil, store: m.projectStore.fileStore, maxCallGraphFiles: 60_000,
                                         progress: { _ in }, paintWarm: { _ in })
        if case .full(let res) = outcome {
            m.functionsByFile = res.functionsByFile
            m.importsByFile = res.importsByFile
            m.callEdges = res.callEdges
            m.externalRefs = res.externalRefs
            m.contentsByFile = res.contentsByFile
            m.sceneVersion += 1
            m.clearLandedBlueprintBuilding()
        }
    }

    func testPhase6ConvergenceScenarioInATemporaryRepository() async throws {
        // 1. Load the Sign-Up fixture with bound folders for all four parts, then compile so rules live on the board.
        var g = try BlueprintFixtures.signup()
        let folders = ["entry_signup": "src/entry", "validate_access": "src/validate",
                       "account_store": "src/store", "route_dashboard": "src/router"]
        for i in g.nodes.indices {
            g.nodes[i].boundPaths = [folders[g.nodes[i].id]!]
        }
        let m = model()
        m.applyBlueprint(g)
        let compiled = tool(m, "compile_blueprint")
        XCTAssertFalse(ToolOutcome.isFailure(compiled), compiled)

        // Mark `entry_signup` as actively being built → breathing ghost.
        let mark = tool(m, "update_blueprint_node", ["id": "entry_signup", "status": "building"])
        XCTAssertFalse(ToolOutcome.isFailure(mark), mark)
        XCTAssertEqual(m.blueprintStates["entry_signup"]?.lifecycle, .building)
        XCTAssertEqual(m.blueprintShellsForBuild[BlueprintProjection.slabID("entry_signup")]?.building, true)
        XCTAssertEqual(m.blueprintShellsForBuild.count, 4)

        // 2. Write real code for `entry_signup` and `validate_access` (allowed call: entry -> validate) + a test file.
        try write("src/entry/SignupForm.swift", """
        func submitSignup(email: String, username: String) -> Bool {
            return validateAccess(email: email, username: username)
        }
        """)
        try write("src/validate/AccessValidator.swift", """
        func validateAccess(email: String, username: String) -> Bool {
            return !email.isEmpty && !username.isEmpty
        }
        """)
        try write("Tests/SignupTests.swift", """
        func testSubmitSignup() {
            _ = submitSignup(email: "a@b.com", username: "alice")
        }
        """)
        await analyzeDisk(m, paths: ["src/entry/SignupForm.swift", "src/validate/AccessValidator.swift", "Tests/SignupTests.swift"])

        // In default pure Blueprint mode, implemented parts turn solid (`implemented == true`) while unbuilt parts stay ghosts.
        XCTAssertEqual(m.blueprintShellsForBuild[BlueprintProjection.slabID("entry_signup")]?.implemented, true, "entry_signup turned solid")
        XCTAssertEqual(m.blueprintShellsForBuild[BlueprintProjection.slabID("validate_access")]?.implemented, true, "validate_access turned solid")
        XCTAssertEqual(m.blueprintShellsForBuild[BlueprintProjection.slabID("account_store")]?.implemented, false, "account_store stays a ghost")
        XCTAssertEqual(m.blueprintShellsForBuild[BlueprintProjection.slabID("route_dashboard")]?.implemented, false, "route_dashboard stays a ghost")
        // In Both (convergence) mode, implemented parts yield their slabs to real code buildings (shell == nil).
        m.blueprintLayer = .both
        XCTAssertNil(m.blueprintShellsForBuild[BlueprintProjection.slabID("entry_signup")], "in Both mode, entry_signup yields to code")
        XCTAssertNil(m.blueprintShellsForBuild[BlueprintProjection.slabID("validate_access")], "in Both mode, validate_access yields to code")
        XCTAssertNotNil(m.blueprintShellsForBuild[BlueprintProjection.slabID("account_store")], "account_store stays a ghost")
        XCTAssertNotNil(m.blueprintShellsForBuild[BlueprintProjection.slabID("route_dashboard")], "route_dashboard stays a ghost")
        XCTAssertEqual(m.blueprint?.node("entry_signup")?.building, false, "building cleared when files landed")
        XCTAssertEqual(BlueprintStore.load(root: root).graph?.node("entry_signup")?.building, false, "cleared on disk too")
        XCTAssertEqual(m.blueprintStates["entry_signup"]?.lifecycle, .verified)
        XCTAssertEqual(m.blueprintStates["entry_signup"]?.files, 1)
        XCTAssertEqual(m.blueprintStates["entry_signup"]?.tests, 1, "test file referencing SignupForm counted")
        XCTAssertEqual(m.blueprintStates["validate_access"]?.lifecycle, .verified)
        XCTAssertEqual(m.blueprintStates["account_store"]?.lifecycle, .planned)
        XCTAssertEqual(m.blueprintStates["route_dashboard"]?.lifecycle, .planned)

        // 3. Write an illegal dependency from `account_store` -> `entry_signup` (store must never depend on entry!).
        try write("src/store/AccountRepo.swift", """
        func createAccount(email: String, username: String) -> Bool {
            return submitSignup(email: email, username: username)
        }
        """)
        await analyzeDisk(m, paths: ["src/entry/SignupForm.swift", "src/validate/AccessValidator.swift",
                                     "src/store/AccountRepo.swift", "Tests/SignupTests.swift"])

        // Link lights red (verdict == .breaks), and both involved parts drop from .verified -> .implemented.
        let storeSlab = BlueprintProjection.slabID("account_store")
        let entrySlab = BlueprintProjection.slabID("entry_signup")
        let verdict = m.overlay.dependencyRules.verdict(
            from: (key: storeSlab, name: m.islandDisplayName(storeSlab), tags: m.islandTags(storeSlab)),
            to: (key: entrySlab, name: m.islandDisplayName(entrySlab), tags: m.islandTags(entrySlab))
        ).verdict
        XCTAssertEqual(verdict, .breaks, "store -> entry must light red")
        XCTAssertEqual(m.blueprintStates["account_store"]?.lifecycle, .implemented)
        XCTAssertEqual(m.blueprintStates["entry_signup"]?.lifecycle, .implemented)
        XCTAssertEqual(m.blueprintStates["validate_access"]?.lifecycle, .verified)

        // `verify_blueprint` names the exact offending file pair.
        let raw = tool(m, "verify_blueprint")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        let breaks = try XCTUnwrap(json["breaks"] as? [[String: Any]])
        XCTAssertTrue(breaks.contains { b in
            (b["from"] as? String) == "account_store"
            && (b["to"] as? String) == "entry_signup"
            && ((b["files"] as? [String])?.contains("src/store/AccountRepo.swift → src/entry/SignupForm.swift") == true)
        }, "verify_blueprint must name the illegal file pair; got \(raw)")
        let summary = try XCTUnwrap(json["summary"] as? String)
        XCTAssertTrue(summary.contains("1 verified · 2 implemented · 0 building · 1 planned of 4"), summary)
    }

    func testIsTestFileRecognisesCommonConventions() {
        for p in ["Tests/SignupTests.swift", "tests/test_auth.py", "src/__tests__/form.tsx",
                  "src/auth.test.ts", "src/auth.spec.js", "pkg/auth_test.go", "src/SignupTest.swift"] {
            XCTAssertTrue(BlueprintVerifier.isTestFile(p), "expected test file: \(p)")
        }
        for p in ["src/entry/SignupForm.swift", "spec/modules/account_store.psl", "src/contest.swift", "test.swift"] {
            XCTAssertFalse(BlueprintVerifier.isTestFile(p), "expected non-test file: \(p)")
        }
    }

    func testPlayBlueprintWalkThroughFromAPart() throws {
        // 1. Named flow containing `validate_access`
        let m = model()
        m.applyBlueprint(try BlueprintFixtures.signup())
        let r1 = m.playBlueprintWalkThrough(through: "validate_access")
        XCTAssertFalse(ToolOutcome.isFailure(r1), r1)
        XCTAssertEqual(m.codeFlow?.spec.title, "User Sign-Up & Dashboard Entry")
        XCTAssertEqual(m.codeFlow?.spec.steps.count, 4)
        _ = tool(m, "end_code_flow", ["keep": false])

        // 2. Blueprint with no named flows falls back to wholeChain
        var g = try BlueprintFixtures.signup()
        g.flows = []
        m.applyBlueprint(g)
        let r2 = m.playBlueprintWalkThrough(through: "account_store")
        XCTAssertFalse(ToolOutcome.isFailure(r2), r2)
        XCTAssertEqual(m.codeFlow?.spec.title, "account-onboarding")
        XCTAssertEqual(m.codeFlow?.spec.steps.count, 4)
    }

    func testVerifyBlueprintReportsUnboundAndMissingRules() throws {
        let m = model()
        var g = try BlueprintFixtures.signup()
        g.nodes[0].boundPaths = []
        m.applyBlueprint(g)
        let raw = tool(m, "verify_blueprint")
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        XCTAssertNotNil(json["rules"], "should remind that compile_blueprint installs the rules")
        let parts = try XCTUnwrap(json["parts"] as? [[String: Any]])
        let unbound = parts.first { ($0["id"] as? String) == g.nodes[0].id }
        XCTAssertNotNil(unbound?["unbound"])
    }
}
