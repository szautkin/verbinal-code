import XCTest
import TestSupport
@testable import VerbinalCode

/// A5: a flow says what it means or is refused whole — unknown keys and bad values are named, nothing changes.
@MainActor
final class CodeFlowSpecCheckTests: XCTestCase {
    private func model(_ root: String) -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("flowcheck"),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: root + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: root, name: "flowcheck")
        m.repo = RepoModel(root: root, files: [FileEntry(path: "a/A.swift", loc: 10, bytes: 100)])
        return m
    }
    private let good: [String: Any] = ["title": "t", "steps": [["title": "one", "focus": "file:a/A.swift"]]]

    /// The sample the valid keys come from has EVERY optional filled — a new field must be added to it.
    func testTheKeySampleIsFull() {
        func nils(_ v: Any, _ path: String) -> [String] {
            let mirror = Mirror(reflecting: v)
            if mirror.displayStyle == .optional { return mirror.children.isEmpty ? [path] : nils(mirror.children.first!.value, path) }
            return mirror.children.flatMap { nils($0.value, path + "." + ($0.label ?? "[]")) }
        }
        XCTAssertEqual(nils(CodeFlowSpec.fullSample, "spec"), [], "every optional in fullSample is set")
    }

    func testAGoodFlowHasNoProblems() {
        XCTAssertEqual(CodeFlowSpec.problems(in: good), [])
        var withNull = good; withNull["lens"] = NSNull()
        XCTAssertEqual(CodeFlowSpec.problems(in: withNull), [], "an explicit null is 'not given'")
    }

    func testUnknownKeysAndBadValuesAreAllNamedAndNothingChanges() throws {
        let root = try TempDir.make("verbinal-flowcheck-")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let m = model(root)
        var bad = good
        bad["lens"] = ["hideUnmatched": true, "links": "flowonly", "slabs": [["name": "S", "shape": "hexagon", "color": "red"]]]
        bad["steps"] = [["title": "one", "highlights": ["file:a/A.swift"], "openCode": ["path": "a/A.swift", "line": 0]]]
        let r = AppActions(model: m).presentCodeFlow(bad)
        XCTAssertTrue(r.hasPrefix(ToolOutcome.fail("nothing changed")), r)
        for needle in ["lens.hideUnmatched", "lens.links is “flowonly”", "shape is “hexagon”", "color is “red”",
                       "steps[0].highlights", "did you mean `highlight`", "openCode.line is 0"] {
            XCTAssertTrue(r.contains(needle), "names \(needle): \(r)")
        }
        XCTAssertNil(m.lens); XCTAssertNil(m.codeFlow); XCTAssertTrue(m.overlay.slabs.isEmpty)
        XCTAssertTrue(AppActions(model: m).presentCodeFlow(good.merging(["mode": "forever"]) { a, _ in a }).contains("mode is “forever”"))
    }

    /// The tester's own MVC walk-through (QA pass 2) is a good flow.
    func testTheTestersFlowIsGood() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("qa_test/fixtures/mvc-architecture-view.json")
        let raw = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any])
        XCTAssertEqual(CodeFlowSpec.problems(in: raw), [])
    }

    /// A broken saved file stays in the list with its problem; playing it says why instead of doing nothing.
    func testABrokenSavedFlowIsListedWithItsProblem() throws {
        let root = try TempDir.make("verbinal-flowcheck-")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let dir = root + "/" + CodeFlowStore.folder
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try #"{"title": "Old", "steps": [{"title": "x"}], "lens": {"links": "sometimes"}}"#.write(toFile: dir + "/old.json", atomically: true, encoding: .utf8)
        try "not json".write(toFile: dir + "/junk.json", atomically: true, encoding: .utf8)
        let list = CodeFlowStore.list(root: root)
        XCTAssertEqual(list.map(\.slug), ["junk", "old"], "both listed")
        XCTAssertTrue(list.allSatisfy { $0.spec == nil && $0.problem != nil })
        let m = model(root)
        let r = AppActions(model: m).playCodeFlow("old")
        XCTAssertTrue(r.contains("lens.links is “sometimes”"), r)
        XCTAssertNil(m.lens)
        XCTAssertTrue(AppActions(model: m).listCodeFlows().contains("problem"))
    }
}
