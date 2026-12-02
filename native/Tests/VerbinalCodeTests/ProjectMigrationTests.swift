import XCTest
import TestSupport
@testable import VerbinalCode

/// `ProjectStore` authored-state persistence + the one-time migration from the pre-project per-repo
/// `UserDefaults` keys. Uses an isolated defaults suite + a temp store dir so nothing touches the real app.
/// (The suite comes from `ephemeralDefaultsSuite` — the old per-test "VerbinalMigTests-<UUID>" suites left
/// their empty plists behind even with removePersistentDomain; 1,058 had piled up in ~/Library/Preferences.)
@MainActor
final class ProjectMigrationTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VerbinalMig-\(UUID().uuidString)", isDirectory: true)
        defaults = ephemeralDefaults("mig")
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func makeStore() -> ProjectStore { ProjectStore(store: FileMetaRepoStore(root: root)) }

    func testOverlayMigratesFromLegacyDefaultsThenProjectOwnsIt() throws {
        var legacy = SceneOverlay(); legacy.groups = [BoardGroup(id: "group:legacy", name: "Imported")]
        defaults.set(try JSONEncoder().encode(legacy), forKey: "VerbinalOverlay:/repo/x")

        let store = makeStore()
        store.activate(repoRoot: "/repo/x", name: "x")
        XCTAssertEqual(store.loadOverlay(legacy: defaults)?.groups.first?.name, "Imported",
                       "the legacy overlay is imported into the project on first load")

        // It was promoted into the project shard, so removing the legacy key changes nothing.
        defaults.removeObject(forKey: "VerbinalOverlay:/repo/x")
        XCTAssertEqual(store.loadOverlay(legacy: defaults)?.groups.first?.name, "Imported",
                       "subsequent loads read the project shard, not the legacy key")
    }

    func testLegendAndSpraysMigrateToo() throws {
        defaults.set(try JSONEncoder().encode(BoardLegend.default), forKey: "VerbinalLegend:/repo/z")
        defaults.set(try JSONEncoder().encode(["a.swift": SprayTag(text: "AB", colorIndex: 2)]),
                     forKey: "VerbinalSprays:/repo/z")
        let store = makeStore()
        store.activate(repoRoot: "/repo/z", name: "z")
        XCTAssertEqual(store.loadLegend(legacy: defaults), BoardLegend.default, "legend migrates verbatim")
        XCTAssertEqual(store.loadSprays(legacy: defaults)?["a.swift"], SprayTag(text: "AB", colorIndex: 2), "the full spray tag migrates")
    }

    func testSaveThenLoadSurvivesAFreshStore() {
        let store = makeStore()
        store.activate(repoRoot: "/repo/y", name: "y")
        var o = SceneOverlay(); o.groups = [BoardGroup(id: "group:1", name: "Saved")]
        store.saveOverlay(o)
        // A new store over the same directory reads it back — persistence is on disk, not in memory.
        let store2 = makeStore()
        store2.activate(repoRoot: "/repo/y", name: "y")
        XCTAssertEqual(store2.loadOverlay(legacy: defaults)?.groups.first?.name, "Saved")
    }

    func testPersistenceNoOpsWithoutCurrentProject() {
        let store = makeStore()   // never activated → `current` is nil
        var o = SceneOverlay(); o.groups = [BoardGroup(id: "g", name: "x")]
        store.saveOverlay(o)
        XCTAssertNil(store.loadOverlay(legacy: defaults), "no current project → nothing persisted or loaded")
        XCTAssertTrue(store.fileStore.listProjects().isEmpty, "...and no project folder was created")
    }

    func testActivateIsPublishedAndCurrent() {
        let store = makeStore()
        XCTAssertNil(store.current)
        let p = store.activate(repoRoot: "/repo/pub", name: "pub")
        XCTAssertEqual(store.current?.id, p.id)
        XCTAssertEqual(store.projects.map(\.id), [p.id], "the published list reflects the new project")
    }

    /// The MCP project surface: list / current report the activated project; open rejects a bad id.
    func testMCPProjectTools() throws {
        let m = AppModel.shared   // its ProjectStore is temp-rooted under tests
        let actions = AppActions(model: m)
        let p = m.projectStore.activate(repoRoot: "/tmp/verbinal-mcp-proj", name: "proj-test")
        let list = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(actions.listProjects().utf8)) as? [[String: Any]])
        XCTAssertTrue(list.contains { ($0["id"] as? String) == p.id && ($0["current"] as? Bool) == true },
                      "the activated project is listed and marked current")
        let cur = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(actions.currentProject().utf8)) as? [String: Any])
        XCTAssertEqual(cur["repoRoot"] as? String, "/tmp/verbinal-mcp-proj")
        XCTAssertEqual(actions.openProject("does-not-exist"), ToolOutcome.fail("no such project: does-not-exist (use list_projects for ids)"))
    }
}
