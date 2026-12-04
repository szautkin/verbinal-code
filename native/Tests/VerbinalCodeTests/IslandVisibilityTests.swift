import XCTest
import simd
import TestSupport
@testable import VerbinalCode

/// C5: islands can leave the board — one by one or "slabs only" — without moving anything else, and the board says so.
@MainActor
final class IslandVisibilityTests: XCTestCase {
    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("visibility"), autoLoadOnInit: false, liveWatcher: false)
        var files: [FileEntry] = []
        for d in ["core", "ui", "docs", "tests", "tools"] { for i in 0..<5 { files.append(FileEntry(path: "\(d)/F\(i).swift", loc: 40 + i * 9, bytes: 400)) } }
        m.repo = RepoModel(root: "/r", files: files)
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        return m
    }
    private func build(_ m: AppModel) -> BuiltBoard {
        var r = m.geometryBuildRequest()!
        r.hiddenIslands = m.hiddenIslandsForBuild; r.baseLinks = m.baseLinksForBuild
        return BoardScene.build(r)
    }
    private func boardFiles(_ b: BuiltBoard) -> Set<String> {
        Set(b.picks.compactMap { if case .file(let p) = $0.target { return p } else { return nil } })
    }

    func testSlabsOnlyLeavesExactlyTheSlabsAndOffPutsEveryIslandBack() throws {
        let m = model()
        _ = m.createSlab(name: "Core", rule: GroupRule(under: "core"))
        _ = m.createSlab(name: "UI", rule: GroupRule(under: "ui"))
        let before = build(m)
        m.setSlabsOnly(true)
        let only = build(m)
        XCTAssertEqual(boardFiles(only), Set((0..<5).flatMap { ["core/F\($0).swift", "ui/F\($0).swift"] }), "only the slabs' files")
        XCTAssertEqual(Set(only.plateCenters.keys), Set(m.overlay.slabs.map(\.id)), "only the slabs' plates")
        for s in m.overlay.slabs { XCTAssertEqual(only.plateCenters[s.id], before.plateCenters[s.id], "the slabs didn't move") }
        XCTAssertEqual(m.hiddenIslandsForBuild.count, 3); XCTAssertEqual(m.hiddenFileCount, 15)
        m.setSlabsOnly(false)
        XCTAssertEqual(build(m).plateCenters, before.plateCenters, "every island back exactly where it was")
    }

    func testAHiddenIslandLeavesNoPlateNorLinksAndMovesNothing() throws {
        let m = model()
        let docs = try XCTUnwrap(m.baseKeyByFile["docs/F0.swift"])
        let before = build(m)
        XCTAssertFalse(AppActions(model: m).setIsland(["id": docs, "hidden": true]).hasPrefix(ToolOutcome.fail("")))
        let after = build(m)
        XCTAssertNil(after.plateCenters[docs])
        XCTAssertFalse(boardFiles(after).contains("docs/F0.swift"))
        for (k, c) in after.plateCenters { XCTAssertEqual(c, before.plateCenters[k], "\(k) didn't move") }
        let listed = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(AppActions(model: m).listIslands().utf8)) as? [String: Any])
        let row = try XCTUnwrap((listed["islands"] as? [[String: Any]])?.first { $0["id"] as? String == docs })
        XCTAssertEqual(row["shown"] as? String, "hidden", "list_islands still lists it, as hidden")
        m.showAllIslands()
        XCTAssertTrue(m.hiddenIslandsForBuild.isEmpty)
    }

    func testAWalkThroughCanShowSlabsOnlyAndExitPutsThemBack() {
        let m = model()
        let flow: [String: Any] = ["title": "Tour", "lens": ["slabsOnly": true, "slabs": [["name": "Core", "under": "core"]]],
                                   "steps": [["title": "1", "focus": "slab:Core"]]]
        XCTAssertFalse(AppActions(model: m).presentCodeFlow(flow).hasPrefix(ToolOutcome.fail("")))
        XCTAssertTrue(m.overlay.slabsOnly)
        _ = AppActions(model: m).endCodeFlow(keep: false)
        XCTAssertFalse(m.overlay.slabsOnly, "Exit: the person's board again")
        XCTAssertTrue(CodeFlowSpec.problems(in: ["title": "t", "steps": [["title": "s"]], "lens": ["hideUnmatched": true]])
            .first!.contains("did you mean `slabsOnly`"))
    }

    func testThePillSaysWhatIsHidden() {
        XCTAssertEqual(HiddenIslandsPill.text(count: 3, slabsOnly: true, files: 15), "Slabs only · 3 islands hidden (15 files)")
        XCTAssertEqual(HiddenIslandsPill.text(count: 1, slabsOnly: false, files: 1), "1 island hidden (1 file)")
    }

    func testTheLayoutFileOnlyChangesWhenItUsesThem() throws {
        var o = SceneOverlay()
        XCTAssertEqual(o.writtenVersion, 1)
        o.slabsOnly = true
        XCTAssertEqual(o.writtenVersion, 2)
        let back = try JSONDecoder().decode(SceneOverlay.self, from: JSONEncoder().encode(o))
        XCTAssertTrue(back.slabsOnly)
    }
}
