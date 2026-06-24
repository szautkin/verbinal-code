import XCTest
import Foundation
@testable import VerbinalCode

/// Demonstrates the injectable seam introduced when `AppActions` became `AppActions(model:)` (and
/// `VerbinalTools.all(model:)`): the tool surface acts on the model HANDED to it, not the global
/// `AppModel.shared`. Existing MCP tests only build the seam against `.shared` (which proves it compiles,
/// not that it's injectable). These build it against a FRESH `AppModel` and assert a tool mutates / reads
/// THAT instance while `.shared` is left untouched — the actual point of the seam.
final class AppActionsSeamTests: XCTestCase {

    /// A hermetic, isolated AppModel that is NOT `.shared`: no launch auto-load, no live watcher, a private
    /// UserDefaults suite (so `@Persisted` state doesn't bleed to/from the singleton), and the test-mode
    /// project store (a per-process temp dir — never the real container).
    @MainActor private func makeFreshModel() -> AppModel {
        let suite = "verbinal.seam.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        return AppModel(defaults: defaults, autoLoadOnInit: false, liveWatcher: false)
    }

    /// A mutating tool dispatched through `AppActions(model: fresh)` changes the FRESH model's state, while
    /// `AppModel.shared` is untouched — so the seam really targets the injected instance.
    @MainActor
    func testActionMutatesInjectedModelNotShared() {
        let fresh = makeFreshModel()
        XCTAssertFalse(fresh === AppModel.shared, "the fresh model must not be the singleton")
        fresh.rightTab = .files                       // a known starting point on the injected model
        let sharedBefore = AppModel.shared.rightTab    // snapshot the singleton (don't assume its value)

        let actions = AppActions(model: fresh)
        let reply = actions.setTab("legend")

        XCTAssertEqual(reply, "tab=legend")
        XCTAssertEqual(fresh.rightTab, .legend, "the action mutated the INJECTED model")
        XCTAssertEqual(AppModel.shared.rightTab, sharedBefore, "the singleton was NOT touched by the injected action")
    }

    /// A query tool dispatched through `AppActions(model: fresh)` READS the injected model's state: a repo
    /// seeded ONLY on `fresh` is reflected in `repoSummary()`, proving the read side of the seam too.
    @MainActor
    func testQueryReadsInjectedModelState() throws {
        let fresh = makeFreshModel()
        fresh.repo = RepoModel(root: "/seam", files: [
            FileEntry(path: "a.swift", loc: 10, bytes: 100),
            FileEntry(path: "b.swift", loc: 20, bytes: 200),
            FileEntry(path: "c.swift", loc: 30, bytes: 300),
        ])
        fresh.functionsByFile = ["a.swift": [
            FunctionSymbol(name: "f", filePath: "a.swift", startLine: 1, endLine: 3, kind: .pure, isAsync: false, isExported: true),
        ]]

        let summary = AppActions(model: fresh).repoSummary()
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(summary.utf8)) as? [String: Any])
        XCTAssertEqual(obj["files"] as? Int, 3, "repoSummary read the injected repo's file count")
        XCTAssertEqual(obj["functions"] as? Int, 1, "repoSummary read the injected function count")
    }

    /// The seam threads end-to-end through `VerbinalTools.all(model: fresh)`: invoking a built tool's
    /// closure mutates the FRESH model (the tools capture the same injected `AppActions(model:)`), and
    /// `.shared` is left untouched.
    @MainActor
    func testVerbinalToolsActOnInjectedModel() throws {
        let fresh = makeFreshModel()
        fresh.repo = RepoModel(root: "/seam2", files: [FileEntry(path: "x.swift", loc: 5, bytes: 50)])
        fresh.selectedPath = nil
        let sharedSelectedBefore = AppModel.shared.selectedPath

        let tools = VerbinalTools.all(model: fresh)
        let selectFile = try XCTUnwrap(tools.first { $0.name == "select_file" }, "select_file tool is built")
        let reply = selectFile.invoke(["path": "x.swift"])

        XCTAssertEqual(reply, "selected x.swift")
        XCTAssertEqual(fresh.selectedPath, "x.swift", "the tool closure mutated the INJECTED model")
        XCTAssertEqual(fresh.selection, ["file:x.swift"], "...and updated its selection set")
        XCTAssertEqual(AppModel.shared.selectedPath, sharedSelectedBefore, "the singleton's selection was NOT touched")
    }
}
