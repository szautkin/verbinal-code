import XCTest
@testable import VerbinalCode

/// The file-backed MetaRepo store: project lifecycle (find-or-create per repo root), shard round-trip with
/// gzip framing for the derived snapshot, and the precious-shard safety net (`.bak` + recover-on-corrupt).
final class MetaRepoStoreTests: XCTestCase {
    private var root: URL!
    private var store: FileMetaRepoStore!
    private let now = Date(timeIntervalSince1970: 1_000_000)

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VerbinalMetaTests-\(UUID().uuidString)", isDirectory: true)
        store = FileMetaRepoStore(root: root)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func projectFile(_ id: String, _ name: String) -> URL {
        root.appendingPathComponent(id).appendingPathComponent(name)
    }

    func testEmptyStoreListsNothing() {
        XCTAssertTrue(store.listProjects().isEmpty)
        XCTAssertNil(store.project(forRepoRoot: "/nope"))
    }

    func testCreateIsIdempotentPerRepoRoot() {
        let a = store.createOrActivate(repoRoot: "/r/one", name: "one", now: now)
        let b = store.createOrActivate(repoRoot: "/r/one", name: "one", now: now.addingTimeInterval(60))
        XCTAssertEqual(a.id, b.id, "same repo root → same project (re-activated, not duplicated)")
        XCTAssertEqual(store.listProjects().count, 1)
        XCTAssertEqual(store.project(forRepoRoot: "/r/one")?.id, a.id)
        XCTAssertEqual(a.lastOpenedAt, now)
        XCTAssertEqual(b.lastOpenedAt, now.addingTimeInterval(60), "re-activation sets lastOpenedAt to the new now")
        XCTAssertEqual(b.createdAt, a.createdAt, "re-activation does NOT bump createdAt")

        let c = store.createOrActivate(repoRoot: "/r/two", name: "two", now: now)
        XCTAssertNotEqual(c.id, a.id, "a different repo root → a different project")
        XCTAssertEqual(Set(store.listProjects().map(\.id)), [a.id, c.id])
    }

    /// A derived, compressed shard's payload (the shard machinery — the analysis itself now lives in `AnalysisStore`).
    private struct Derived: Codable, Equatable {
        var files: [FileEntry]
        var functionsByFile: [String: [FunctionSymbol]]
        var callEdges: [CallEdge]
    }

    func testSnapshotRoundTripsAndIsCompressedOnDisk() throws {
        let p = store.createOrActivate(repoRoot: "/r/snap", name: "snap", now: now)
        let snap = Derived(
            files: [FileEntry(path: "a.swift", loc: 10, bytes: 100)],
            functionsByFile: ["a.swift": [FunctionSymbol(name: "f", filePath: "a.swift", startLine: 1, endLine: 5,
                                                         kind: .pure, isAsync: false, isExported: true)]],
            callEdges: [CallEdge(fromID: "a.swift#f#0", toID: "a.swift#g#0")])
        store.save(snap, .snapshot, project: p.id)
        XCTAssertEqual(store.load(Derived.self, .snapshot, project: p.id), snap)

        let raw = try Data(contentsOf: projectFile(p.id, "analysis.json.gz"))
        XCTAssertEqual(raw.first, 0x01, "the derived snapshot is persisted with the framed-zlib marker")
    }

    func testMissingShardReturnsNil() {
        let p = store.createOrActivate(repoRoot: "/r/empty", name: "e", now: now)
        XCTAssertNil(store.load(SceneOverlay.self, .overlay, project: p.id))
        XCTAssertNil(store.load(Derived.self, .snapshot, project: p.id))
    }

    func testPreciousShardKeepsBackupAndRecoversFromCorruption() throws {
        let p = store.createOrActivate(repoRoot: "/r/bak", name: "b", now: now)
        var v1 = SceneOverlay(); v1.groups = [BoardGroup(id: "group:1", name: "v1")]
        store.save(v1, .overlay, project: p.id)                       // first write — no .bak yet
        XCTAssertFalse(FileManager.default.fileExists(atPath: projectFile(p.id, "overlay.json.bak").path))

        var v2 = v1; v2.groups = [BoardGroup(id: "group:2", name: "v2")]
        store.save(v2, .overlay, project: p.id)                       // second write — .bak now holds v1
        XCTAssertTrue(FileManager.default.fileExists(atPath: projectFile(p.id, "overlay.json.bak").path))
        XCTAssertEqual(store.load(SceneOverlay.self, .overlay, project: p.id)?.groups.first?.name, "v2")

        try Data("{ not valid json".utf8).write(to: projectFile(p.id, "overlay.json"))   // corrupt the primary
        XCTAssertEqual(store.load(SceneOverlay.self, .overlay, project: p.id)?.groups.first?.name, "v1",
                       "a corrupt authored shard recovers from its .bak (the last good write)")
    }

    func testSnapshotIsNotBackedUp() {
        let p = store.createOrActivate(repoRoot: "/r/nobak", name: "n", now: now)
        let snap = Derived(files: [], functionsByFile: [:], callEdges: [])
        store.save(snap, .snapshot, project: p.id)
        store.save(snap, .snapshot, project: p.id)   // overwrite — a derived shard keeps NO .bak (it's a cache)
        XCTAssertFalse(FileManager.default.fileExists(atPath: projectFile(p.id, "analysis.json.gz.bak").path))
    }

    func testDeleteProjectRemovesFolderAndIndexEntry() {
        let p = store.createOrActivate(repoRoot: "/r/del", name: "d", now: now)
        store.save(SceneOverlay(), .overlay, project: p.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(p.id).path))
        store.deleteProject(id: p.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(p.id).path))
        XCTAssertTrue(store.listProjects().isEmpty)
    }

    func testCompressionFramingRoundTrips() {
        let payload = Data("the quick brown fox jumps — \(String(repeating: "x", count: 500))".utf8)
        let framed = MetaCompression.compress(payload)
        XCTAssertEqual(framed.first, 0x01, "non-trivial payload compresses (zlib frame)")
        XCTAssertLessThan(framed.count, payload.count, "and is actually smaller")
        XCTAssertEqual(MetaCompression.decompress(framed), payload)
        XCTAssertNil(MetaCompression.decompress(Data()), "empty input → nil, not a crash")
        XCTAssertNil(MetaCompression.decompress(Data([0x09, 0x01, 0x02])), "unknown marker → nil")
    }
}
