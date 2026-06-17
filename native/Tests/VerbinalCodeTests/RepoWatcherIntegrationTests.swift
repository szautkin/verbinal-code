import XCTest
@testable import VerbinalCode

/// End-to-end proof for the live watcher's apply path against a REAL temp git repo (so the git-aware
/// `trackedFiles` diff is exercised), driving `applyRepoChanges` directly — the FSEvents stream itself is
/// validated manually. Proves an external edit updates the graph, the selection survives, and a deletion
/// prunes cleanly.
final class RepoWatcherIntegrationTests: XCTestCase {
    @discardableResult
    private func git(_ args: [String], _ dir: String) -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir] + args
        p.standardOutput = Pipe(); p.standardError = Pipe()
        try? p.run(); p.waitUntilExit(); return p.terminationStatus
    }
    private func makeRepo() throws -> String {
        let dir = NSTemporaryDirectory() + "verbinal-watch-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        XCTAssertEqual(git(["init", "-q"], dir), 0, "git must be available")
        return dir   // files left untracked are still listed by `ls-files --others --exclude-standard`
    }
    private func write(_ dir: String, _ rel: String, _ s: String) throws {
        try s.write(toFile: dir + "/" + rel, atomically: true, encoding: .utf8)
    }

    func testTrackedFilesParityWithLoad() throws {
        let dir = try makeRepo(); defer { try? FileManager.default.removeItem(atPath: dir) }
        try write(dir, "a.swift", "func a() {}\n"); try write(dir, "b.swift", "func b() {}\n")
        let tracked = RepoLoader.trackedFiles(root: dir)
        let loaded = RepoLoader.load(root: dir)
        XCTAssertEqual(Set(tracked.map { $0.path }), ["a.swift", "b.swift"])
        XCTAssertEqual(tracked.map { $0.path }, loaded?.files.map { $0.path }, "load is trackedFiles + a wrapper")
    }

    @MainActor
    func testIncrementalEditUpdatesGraphAndKeepsSelection() async throws {
        let dir = try makeRepo(); defer { try? FileManager.default.removeItem(atPath: dir) }
        let aSrc = "func foo() {\n}", bSrc = "func bar() {\n  foo()\n}"
        try write(dir, "a.swift", aSrc + "\n"); try write(dir, "b.swift", bSrc + "\n")

        let m = AppModel.shared
        let saved = save(m); defer { restore(m, saved) }
        seed(m, root: dir, sources: ["a.swift": aSrc, "b.swift": bSrc])
        m.selection = ["file:a.swift"]
        XCTAssertTrue(m.callEdges.contains { $0.fromID.hasPrefix("b.swift#bar") }, "precondition: bar→foo")

        // External change: bar stops calling foo.
        try write(dir, "b.swift", "func bar() {\n}\n")
        m.applyRepoChanges(["b.swift"], structural: false)
        await m.analysisTask?.value

        XCTAssertFalse(m.callEdges.contains { $0.fromID.hasPrefix("b.swift#bar") }, "edge dropped after the edit")
        XCTAssertEqual(m.contentsByFile["b.swift"], ["func bar() {", "}", ""], "cache re-read for the changed file")
        XCTAssertEqual(m.selection, ["file:a.swift"], "selection survives an incremental rebuild")
        XCTAssertEqual(Set(m.repo?.files.map { $0.path } ?? []), ["a.swift", "b.swift"])
    }

    @MainActor
    func testDeletionPrunesSelectionAndMaps() async throws {
        let dir = try makeRepo(); defer { try? FileManager.default.removeItem(atPath: dir) }
        try write(dir, "a.swift", "func foo() {\n}\n"); try write(dir, "gone.swift", "func g() {\n}\n")

        let m = AppModel.shared
        let saved = save(m); defer { restore(m, saved) }
        seed(m, root: dir, sources: ["a.swift": "func foo() {\n}", "gone.swift": "func g() {\n}"])
        m.selection = ["file:a.swift", "file:gone.swift"]

        try FileManager.default.removeItem(atPath: dir + "/gone.swift")   // external deletion
        m.applyRepoChanges(["gone.swift"], structural: false)
        await m.analysisTask?.value

        XCTAssertNil(m.functionsByFile["gone.swift"], "deleted file dropped from the maps")
        XCTAssertEqual(m.selection, ["file:a.swift"], "selection pruned of the deleted file, keeps the rest")
        XCTAssertFalse(m.repo?.files.contains { $0.path == "gone.swift" } ?? true)
    }

    // MARK: shared-singleton save/restore + seeding (real extractors → production-real ids)
    private struct Saved {
        var repo: RepoModel?; var fbf: [String: [FunctionSymbol]]; var ibf: [String: [ImportSpec]]
        var ce: [CallEdge]; var er: [ExternalRef]; var cbf: [String: [String]]
        var sel: Set<String>; var task: Task<Void, Never>?
    }
    @MainActor private func save(_ m: AppModel) -> Saved {
        Saved(repo: m.repo, fbf: m.functionsByFile, ibf: m.importsByFile, ce: m.callEdges,
              er: m.externalRefs, cbf: m.contentsByFile, sel: m.selection, task: m.analysisTask)
    }
    @MainActor private func restore(_ m: AppModel, _ s: Saved) {
        m.repo = s.repo; m.functionsByFile = s.fbf; m.importsByFile = s.ibf; m.callEdges = s.ce
        m.externalRefs = s.er; m.contentsByFile = s.cbf; m.selection = s.sel; m.analysisTask = s.task
    }
    @MainActor private func seed(_ m: AppModel, root: String, sources: [String: String]) {
        m.repo = RepoModel(root: root, files: RepoLoader.trackedFiles(root: root))
        var fbf: [String: [FunctionSymbol]] = [:], cbf: [String: [String]] = [:]
        for (path, src) in sources {
            fbf[path] = FunctionExtractor.extract(path: path, content: src)
            cbf[path] = src.components(separatedBy: "\n")
        }
        m.functionsByFile = fbf; m.importsByFile = [:]; m.contentsByFile = cbf
        m.callEdges = CallGraph.extract(functionsByFile: fbf, contentsByFile: cbf); m.externalRefs = []
    }
}
