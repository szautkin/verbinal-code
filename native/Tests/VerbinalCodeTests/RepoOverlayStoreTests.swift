import XCTest
@testable import VerbinalCode

/// The committable in-repo overlay copy (`.verbinal-code/overlay.json`): deterministic bytes, the
/// repo-file-wins load precedence, the FSEvents echo guard, and the on/off lifecycle. All against temp
/// dirs — nothing touches a real repo or the app container.
@MainActor
final class RepoOverlayStoreTests: XCTestCase {
    private var repoRoot: URL!
    private var storeRoot: URL!

    override func setUp() {
        super.setUp()
        repoRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("VerbinalRepoOverlay-\(UUID().uuidString)", isDirectory: true)
        storeRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("VerbinalRepoOverlayStore-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: repoRoot, withIntermediateDirectories: true)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: repoRoot)
        try? FileManager.default.removeItem(at: storeRoot)
        super.tearDown()
    }

    /// A representative overlay exercising every set/dictionary the encoder must order.
    private func sampleOverlay(insertOrder: [String]) -> SceneOverlay {
        var o = SceneOverlay()
        var slab = Slab(id: "slab:s1", name: "Tests", order: 1, centerX: 12, centerZ: -3, radius: 6)
        var group = BoardGroup(id: "group:g1", name: "Core")
        for f in insertOrder {                       // set-insertion order must NOT leak into the bytes
            slab.members.insert("file:" + f)
            slab.excluded.insert("file:x-" + f)
            group.members.insert("file:" + f)
            o.excludedDirs.insert("dir-" + f)
            o.includedDirs.insert("inc-" + f)
            o.basePins[f] = "base:b1"
        }
        o.slabs = [slab]
        o.groups = [group]
        o.plateOffsets["mod"] = SIMD3<Float>(1, 0, 2)
        o.plateShapes["mod"] = .octagon
        return o
    }

    func testEncodeIsByteDeterministicAcrossSetInsertionOrder() throws {
        let a = try XCTUnwrap(RepoOverlayStore.encode(sampleOverlay(insertOrder: ["a.swift", "b.swift", "c.swift"])))
        let b = try XCTUnwrap(RepoOverlayStore.encode(sampleOverlay(insertOrder: ["c.swift", "a.swift", "b.swift"])))
        XCTAssertEqual(a, b, "same overlay → same bytes, whatever order sets were built in (git-diff stability)")
        XCTAssertTrue(String(data: a, encoding: .utf8)!.contains("\n"), "pretty-printed for review in a diff")
    }

    func testSaveLoadRoundTripAndEnabledLifecycle() {
        let store = RepoOverlayStore()
        let root = repoRoot.path
        XCTAssertFalse(store.isEnabled(root: root), "no file yet → repo storage off")

        let o = sampleOverlay(insertOrder: ["m.swift"])
        XCTAssertTrue(store.save(o, root: root))
        XCTAssertTrue(store.isEnabled(root: root), "the file's existence IS the on switch")
        XCTAssertEqual(store.load(root: root), o, "round-trips losslessly")

        store.remove(root: root)
        XCTAssertFalse(store.isEnabled(root: root))
        XCTAssertFalse(FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent(".verbinal-code").path),
                       "an otherwise-empty .verbinal-code folder is cleaned up with the file")
    }

    /// Cross-version data-loss guard: this build must NOT overwrite an on-disk overlay written by a NEWER
    /// schema (it would drop the keys it can't decode, clobbering a teammate's committed fields).
    func testSaveRefusesToClobberANewerSchema() throws {
        let store = RepoOverlayStore()
        let root = repoRoot.path
        // Simulate a teammate's file from a future build: same shape + a version above ours + an unknown key.
        let dir = repoRoot.appendingPathComponent(".verbinal-code")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let future = "{\n  \"version\" : \(SceneOverlay.schemaVersion + 1),\n  \"futureOnlyKey\" : 42,\n  \"groups\" : []\n}"
        let url = dir.appendingPathComponent("overlay.json")
        try future.write(to: url, atomically: true, encoding: .utf8)

        let mine = sampleOverlay(insertOrder: ["m.swift"])
        XCTAssertFalse(store.save(mine, root: root), "save must decline to overwrite a newer-schema file")
        let onDisk = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(onDisk.contains("futureOnlyKey"), "the teammate's newer file is preserved untouched")

        // An EQUAL-or-older on-disk version is fine to overwrite.
        try "{ \"version\" : 1, \"groups\" : [] }".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertTrue(store.save(mine, root: root), "same-or-older schema overwrites normally")
    }

    func testEchoGuardIgnoresOwnWriteButAdoptsExternalOne() throws {
        let store = RepoOverlayStore()
        let root = repoRoot.path
        let mine = sampleOverlay(insertOrder: ["m.swift"])
        store.save(mine, root: root)
        XCTAssertNil(store.loadIfExternallyChanged(root: root),
                     "our own write echoing back through FSEvents is NOT an external change")

        var theirs = mine
        theirs.basePins["new.swift"] = "base:b2"
        try RepoOverlayStore.encode(theirs)!.write(to: RepoOverlayStore.url(root: root))
        XCTAssertEqual(store.loadIfExternallyChanged(root: root), theirs, "a foreign write (git pull) is adopted")
        XCTAssertNil(store.loadIfExternallyChanged(root: root), "…and only once — the adopted bytes become 'seen'")
    }

    func testProjectStorePrefersRepoFileAndDualWrites() {
        let ps = ProjectStore(store: FileMetaRepoStore(root: storeRoot))
        ps.activate(repoRoot: repoRoot.path, name: "t")

        // A shard exists (private state) AND a repo file exists (a teammate's) — the repo file must win.
        var shardOverlay = SceneOverlay(); shardOverlay.basePins["stale.swift"] = "base:old"
        ps.saveOverlay(shardOverlay)
        var repoOverlay = SceneOverlay(); repoOverlay.basePins["fresh.swift"] = "base:new"
        ps.repoStore.save(repoOverlay, root: repoRoot.path)
        XCTAssertEqual(ps.loadOverlay(legacy: UserDefaults(suiteName: "vro-\(UUID().uuidString)")!), repoOverlay,
                       "the committable in-repo copy is the source of truth when present")

        // With repo storage enabled, a save lands in BOTH places.
        var edited = repoOverlay; edited.excludedDirs.insert("docs")
        ps.saveOverlay(edited)
        XCTAssertEqual(ps.repoStore.load(root: repoRoot.path), edited, "saves dual-write the repo file")
    }

    func testAppModelToggleAndExternalChangeAdoption() throws {
        let model = AppModel(defaults: UserDefaults(suiteName: "vro-model-\(UUID().uuidString)")!)
        model.projectStore.activate(repoRoot: repoRoot.path, name: "t")
        model.repo = RepoModel(root: repoRoot.path, files: [FileEntry(path: "a.swift", loc: 10, bytes: 100)])

        XCTAssertFalse(model.repoStorageEnabled)
        model.setRepoStorage(true)
        XCTAssertTrue(model.repoStorageEnabled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: RepoOverlayStore.url(root: repoRoot.path).path))

        // A foreign write + the watcher batch naming the overlay path → the new overlay is adopted live.
        var theirs = model.overlay
        theirs.basePins["a.swift"] = "base:elsewhere"
        try RepoOverlayStore.encode(theirs)!.write(to: RepoOverlayStore.url(root: repoRoot.path))
        model.applyRepoChanges([RepoOverlayStore.relPath], structural: false)
        XCTAssertEqual(model.overlay.basePins["a.swift"], "base:elsewhere", "a pulled layout change applies live")

        model.setRepoStorage(false)
        XCTAssertFalse(model.repoStorageEnabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: RepoOverlayStore.url(root: repoRoot.path).path),
                       "off deletes the repo file (the private shard keeps the layout)")
    }
}
