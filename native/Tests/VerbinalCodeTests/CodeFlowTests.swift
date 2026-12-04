import XCTest
@testable import VerbinalCode
import TestSupport

/// CF-04: one call explains a feature — a temporary view plus steps — and either starts whole or not at all.
@MainActor
final class CodeFlowTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("verbinal-flow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("repo"), withIntermediateDirectories: true)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root!) }
    }

    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("flow"), projectStore: ProjectStore(store: FileMetaRepoStore(root: root.appendingPathComponent("store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        let repo = root.appendingPathComponent("repo").path
        m.projectStore.activate(repoRoot: repo, name: "flow")
        m.repo = RepoModel(root: repo, files: ["parse/Parser.swift", "parse/Lexer.swift", "scene/Board.swift"]
            .map { FileEntry(path: $0, loc: 80, bytes: 900) })
        return m
    }

    private let flow: [String: Any] = [
        "title": "How a file becomes the board",
        "lens": ["viewMode": "file", "links": "flowOnly",
                 "slabs": [["name": "Parsing", "under": "parse", "color": "#F59E0B"]]],
        "steps": [
            ["title": "Parse", "caption": "Lexer, then parser.", "focus": "slab:Parsing",
             "highlight": ["file:parse/Parser.swift", "file:parse/Lexer.swift"]],
            ["title": "Lay out", "focus": "file:scene/Board.swift",
             "flow": [["from": "dir:parse", "to": "file:scene/Board.swift", "label": "SyntaxTree"]]],
        ],
    ]

    func testUnknownIdsChangeNothingAndAreAllNamed() {
        let m = model()
        var bad = flow
        bad["steps"] = [["title": "x", "focus": "file:nope.swift", "highlight": ["fn:ghost#f#0", "file:parse/Parser.swift"]]]
        let r = AppActions(model: m).presentCodeFlow(bad)
        XCTAssertTrue(r.hasPrefix(ToolOutcome.fail("")), r)
        XCTAssertTrue(r.contains("file:nope.swift") && r.contains("fn:ghost#f#0"), "every unknown id in one answer: \(r)")
        XCTAssertFalse(r.contains("file:parse/Parser.swift"))
        XCTAssertNil(m.lens); XCTAssertNil(m.codeFlow); XCTAssertTrue(m.overlay.slabs.isEmpty, "nothing changed")
    }

    func testAFlowShowsInATemporaryViewAndExitPutsTheBoardBack() {
        let m = model()
        let a = AppActions(model: m)
        let linksBefore = m.showLinks
        let r = a.presentCodeFlow(flow)
        XCTAssertFalse(r.hasPrefix(ToolOutcome.fail("")), r)
        XCTAssertNotNil(m.lens, "ephemeral by default")
        XCTAssertEqual(m.codeFlow?.index, 0)
        XCTAssertEqual(m.overlay.slabs.map(\.name), ["Parsing"], "the lens's slab is on the board")
        XCTAssertFalse(m.showLinks, "flowOnly hides the board's own links")
        XCTAssertEqual(m.selection, ["file:parse/Parser.swift", "file:parse/Lexer.swift"], "step 1 highlights its nodes")

        XCTAssertTrue(a.codeFlowStep("next").contains("step 2 of 2"))
        XCTAssertTrue(m.selection.isEmpty, "step 2 lights nothing: step 1's highlight is gone")
        XCTAssertTrue(a.codeFlowStep(3).hasPrefix(ToolOutcome.fail("")), "no step 3")
        XCTAssertTrue(a.codeFlowStep("prev").contains("step 1 of 2"))

        _ = a.endCodeFlow(keep: false)
        XCTAssertNil(m.lens); XCTAssertNil(m.codeFlow)
        XCTAssertTrue(m.overlay.slabs.isEmpty, "the explanation left no slab behind")
        XCTAssertEqual(m.showLinks, linksBefore)
    }

    /// QA2-05a: a step that highlights two files AND opens code keeps both highlighted; the code shows its file.
    func testAStepKeepsEveryHighlightWhenItOpensCode() {
        let m = model()
        var f = flow
        f["steps"] = [["title": "Parse", "highlight": ["file:parse/Parser.swift", "file:parse/Lexer.swift"],
                       "openCode": ["path": "parse/Lexer.swift", "line": 3]]]
        XCTAssertFalse(AppActions(model: m).presentCodeFlow(f).hasPrefix(ToolOutcome.fail("")))
        XCTAssertEqual(m.selection, ["file:parse/Parser.swift", "file:parse/Lexer.swift"], "both stay selected")
        XCTAssertEqual(m.selectedPath, "parse/Lexer.swift", "the opened file is the one in the code tab")
        XCTAssertEqual(m.rightTab, .code)
    }

    /// QA2-02: the walk-through's slabs claim their files even when the person's own slabs claim the same ones — in a
    /// temporary view the person's are set aside; Exit restores them exactly; Keep puts them back BELOW, deleting none.
    func testAFlowsSlabsTakeThePlaceOfTheSavedOnes() {
        for keep in [false, true] {
            let m = model()
            m.setBasesMode(true)
            let mine = m.createSlab(name: "Mine", rule: GroupRule(under: "parse"))
            let other = m.createSlab(name: "Other", rule: GroupRule(under: "scene"))
            let before = m.overlay
            let a = AppActions(model: m)
            XCTAssertFalse(a.presentCodeFlow(flow).hasPrefix(ToolOutcome.fail("")))
            let parsing = m.overlay.slabs.first { $0.name == "Parsing" }!
            XCTAssertEqual(m.slabsOrdered.first?.id, parsing.id, "the flow's slab is on top")
            XCTAssertEqual(m.effectivePartition.slabFileCount[parsing.id], 2, "…and holds its files (it was empty)")
            XCTAssertEqual(Set(m.overlay.slabs.filter { !$0.enabled }.map(\.id)), [mine, other], "the person's are set aside")
            XCTAssertEqual(m.lens?.setAside, [mine, other])

            _ = a.endCodeFlow(keep: keep)
            if keep {
                XCTAssertEqual(m.slabsOrdered.map(\.name), ["Parsing", "Mine", "Other"], "kept above; the person's below, in order")
                XCTAssertTrue(m.overlay.slabs.allSatisfy(\.enabled), "nothing of the person's is off or gone")
            } else {
                XCTAssertEqual(m.overlay, before, "Exit: the person's slabs exactly as they were")
            }
        }
    }

    /// `persist`: the flow's slabs are real and go on top; the person's stay on, under them.
    func testAPersistedFlowsSlabsGoOnTop() {
        let m = model()
        let mine = m.createSlab(name: "Mine", rule: GroupRule(under: "parse"))
        var f = flow; f["mode"] = "persist"; f["why"] = "test"
        XCTAssertFalse(AppActions(model: m).presentCodeFlow(f).hasPrefix(ToolOutcome.fail("")))
        XCTAssertEqual(m.slabsOrdered.map(\.name), ["Parsing", "Mine"])
        XCTAssertTrue(m.overlay.slabs.first { $0.id == mine }!.enabled)
    }

    /// QA2-03: while a walk-through says flowOnly, a selection lights no arcs — only the flow's hops move.
    func testFlowOnlyDrawsTheSelectionWithoutItsArcs() {
        let seg = LineSeg(a: .zero, b: SIMD3<Float>(1, 0, 0), color: SIMD3<Float>(1, 1, 1))
        let links = ["file:parse/Parser.swift": [seg, seg]]
        XCTAssertEqual(BoardViewport.selectionLinks("file:parse/Parser.swift", flowOnly: false, links: links).count, 2)
        XCTAssertTrue(BoardViewport.selectionLinks("file:parse/Parser.swift", flowOnly: true, links: links).isEmpty)
        let m = model()
        XCTAssertFalse(m.flowOnlyLinks)
        _ = AppActions(model: m).presentCodeFlow(flow)   // its lens says flowOnly
        XCTAssertTrue(m.flowOnlyLinks)
        _ = AppActions(model: m).endCodeFlow(keep: false)
        XCTAssertFalse(m.flowOnlyLinks, "the selection's arcs come back with Exit")
    }

    /// GIT-04: a flow can turn the git glow on ("what this branch touches"); Exit gives the person their setting back.
    func testAFlowCanShowTheGitGlowAndExitRestoresIt() {
        let m = model()
        m.gitGlow.enabled = false
        var f = flow
        f["lens"] = ["gitGlow": true, "slabs": [["name": "Parsing", "under": "parse"]]]
        _ = AppActions(model: m).presentCodeFlow(f)
        XCTAssertTrue(m.gitGlow.enabled)
        _ = AppActions(model: m).endCodeFlow(keep: false)
        XCTAssertFalse(m.gitGlow.enabled, "the person's own setting is back")
    }

    func testOnlyPersistAndKeepAreChanges() {
        func cls(_ tool: String, _ args: [String: Any]) -> ToolClass? {
            ToolClass.resolve(tool, args, fileExists: { _ in false }, madeByAssistant: { _ in false })
        }
        XCTAssertEqual(cls("present_code_flow", [:]), .view)
        XCTAssertEqual(cls("present_code_flow", ["mode": "persist"]), .change(.layout))
        XCTAssertEqual(cls("end_code_flow", [:]), .view)
        XCTAssertEqual(cls("end_code_flow", ["keep": true]), .change(.layout))
        XCTAssertEqual(cls("code_flow_step", ["step": "next"]), .view)
    }

    /// CF-05: a walk-through saved in the repository, byte-identical when saved again, replayed without an assistant.
    func testASavedFlowRoundTripsAndReplays() throws {
        let m = model()
        let a = AppActions(model: m)
        XCTAssertTrue(a.saveCodeFlow(slug: nil).hasPrefix(ToolOutcome.fail("")), "nothing showing → nothing to save")
        _ = a.presentCodeFlow(flow)
        let saved = a.saveCodeFlow(slug: nil)
        XCTAssertTrue(saved.contains(".verbinal-code/flows/how-a-file-becomes-the-board.json"), saved)
        let file = URL(fileURLWithPath: m.repo!.root).appendingPathComponent(".verbinal-code/flows/how-a-file-becomes-the-board.json")
        let first = try Data(contentsOf: file)
        XCTAssertTrue(a.saveCodeFlow(slug: nil).hasPrefix(ToolOutcome.fail("")), "a new-file save never replaces one")
        XCTAssertFalse(a.saveCodeFlow(slug: "how-a-file-becomes-the-board").hasPrefix(ToolOutcome.fail("")), "naming it replaces it")
        XCTAssertEqual(try Data(contentsOf: file), first, "the same flow saved again is byte-identical — no diff to commit")
        _ = a.endCodeFlow(keep: false)

        let listed = a.listCodeFlows()
        XCTAssertTrue(listed.contains("\"slug\":\"how-a-file-becomes-the-board\"") || listed.contains("how-a-file-becomes-the-board"), listed)
        XCTAssertFalse(a.playCodeFlow("how-a-file-becomes-the-board").hasPrefix(ToolOutcome.fail("")))
        XCTAssertEqual(m.codeFlow?.spec.title, "How a file becomes the board")
        XCTAssertNotNil(m.lens, "a saved flow plays in a temporary view")
        _ = a.endCodeFlow(keep: false)
    }

    func testSavingAFlowIsANewFileUnlessItReplacesOne() {
        func cls(_ args: [String: Any], exists: Bool) -> ToolClass? {
            ToolClass.resolve("save_code_flow", args, fileExists: { _ in exists }, madeByAssistant: { _ in false })
        }
        XCTAssertEqual(cls([:], exists: false), .change(.newFiles))
        XCTAssertEqual(cls(["slug": "tour"], exists: false), .change(.newFiles))
        XCTAssertEqual(cls(["slug": "tour"], exists: true), .change(.overwriteCode))
        XCTAssertEqual(CodeFlowStore.slug("How a Request Flows — v2!"), "how-a-request-flows-v2")
    }
}
