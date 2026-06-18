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

    /// Regression guard for the reopen crash: starting a watcher, generating real external events, then
    /// stopping it (which frees the object) must never use-after-free a callback in flight. Repeating it
    /// many times with live touches maximises the chance of catching an in-flight callback at stop().
    func testWatcherStartStopUnderLiveEventsDoesNotCrash() throws {
        let dir = NSTemporaryDirectory() + "verbinal-fsw-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        for i in 0..<15 {
            let w = RepoWatcher()
            XCTAssertTrue(w.start(root: dir, bookmark: nil) { _ in })
            git(["init", "-q"], dir)   // any external process touching the tree generates FS events
            try? "x".write(toFile: dir + "/f\(i).swift", atomically: true, encoding: .utf8)
            w.stop()                   // the drain barrier must make this safe with a callback in flight
        }
    }

    /// The watcher sees a change made by ANOTHER process (the whole point) — a `touch` subprocess, which
    /// `IgnoreSelf` does not drop. Timing-dependent (FSEvents latency), so a generous timeout.
    func testWatcherDetectsExternalChange() throws {
        let dir = NSTemporaryDirectory() + "verbinal-fsw-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let exp = expectation(description: "external change delivered")
        exp.assertForOverFulfill = false
        let w = RepoWatcher()
        XCTAssertTrue(w.start(root: dir, bookmark: nil) { _ in exp.fulfill() })
        defer { w.stop() }

        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/touch")
        p.arguments = [dir + "/external.swift"]; try p.run(); p.waitUntilExit()
        wait(for: [exp], timeout: 8)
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

    /// The structural / >200-file branch (a `git checkout` / `git pull`): a FULL reload re-reads the
    /// on-disk set, prunes selection to survivors, and rebuilds the call graph — the only watcher-apply
    /// branch the other tests don't cover (they all pass structural:false).
    @MainActor
    func testStructuralChangeDoesFullReload() async throws {
        let dir = try makeRepo(); defer { try? FileManager.default.removeItem(atPath: dir) }
        try write(dir, "a.swift", "func foo() {\n}\n")
        try write(dir, "b.swift", "func bar() {\n  foo()\n}\n")

        let m = AppModel.shared
        let saved = save(m); defer { restore(m, saved) }
        seed(m, root: dir, sources: ["a.swift": "func foo() {\n}", "b.swift": "func bar() {\n  foo()\n}"])
        m.selection = ["file:a.swift", "file:gone.swift"]   // gone.swift isn't on disk → must prune
        XCTAssertTrue(m.callEdges.contains { $0.fromID.hasPrefix("b.swift#bar") }, "precondition: bar→foo")

        // Branch-switch-like: a new file appears and another changes; force the structural full-reload path.
        try write(dir, "c.swift", "func baz() {\n}\n")
        try write(dir, "b.swift", "func bar() {\n}\n")
        m.applyRepoChanges(["b.swift", "c.swift"], structural: true)
        await m.analysisTask?.value   // the apply task → triggers a fresh full re-analyze…
        await m.analysisTask?.value   // …which is the new analysisTask; await it too

        XCTAssertEqual(Set(m.repo?.files.map { $0.path } ?? []), ["a.swift", "b.swift", "c.swift"],
                       "full reload picked up the new on-disk file set")
        XCTAssertEqual(m.selection, ["file:a.swift"], "selection pruned to surviving files")
        XCTAssertFalse(m.callEdges.contains { $0.fromID.hasPrefix("b.swift#bar") }, "call graph rebuilt — bar→foo gone")
        XCTAssertNotNil(m.functionsByFile["c.swift"], "the added file was analyzed")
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
