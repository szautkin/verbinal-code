import XCTest
import simd
import TestSupport
@testable import VerbinalCode

/// C3: read and set any island — list_islands / set_island — through the same model functions as everything else.
@MainActor
final class IslandToolsTests: XCTestCase {
    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("islands"), autoLoadOnInit: false, liveWatcher: false)
        var files: [FileEntry] = []
        for d in ["core", "ui", "docs"] { for i in 0..<6 { files.append(FileEntry(path: "\(d)/F\(i).swift", loc: 40 + i * 10, bytes: 400)) } }
        m.repo = RepoModel(root: "/r", files: files)
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        return m
    }
    private func islands(_ m: AppModel) throws -> [[String: Any]] {
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(AppActions(model: m).listIslands().utf8)) as? [String: Any])
        return try XCTUnwrap(obj["islands"] as? [[String: Any]])
    }
    private func island(_ m: AppModel, _ id: String) throws -> [String: Any] { try XCTUnwrap(try islands(m).first { $0["id"] as? String == id }) }

    func testListIslandsNamesEveryIslandWithItsGeometry() throws {
        let m = model()
        let core = m.createSlab(name: "Core", rule: GroupRule(under: "core"))
        let list = try islands(m)
        XCTAssertEqual(list.first?["id"] as? String, core, "slabs first")
        XCTAssertTrue(list.contains { $0["kind"] as? String == "base" }, "and the automatic islands")
        let c = try island(m, core)
        XCTAssertEqual(c["files"] as? Int, 6)
        XCTAssertNotNil(c["bounds"]); XCTAssertNotNil(c["x"])
    }

    func testEveryPropertyRoundTrips() throws {
        let m = model()
        let core = m.createSlab(name: "Core", rule: GroupRule(under: "core"))
        let a = AppActions(model: m)
        let r = a.setIsland(["id": core, "x": 30, "z": -12, "y": 8, "yaw": 30, "pitch": 10, "roll": -5, "size": 9,
                             "shape": "circle", "color": "#10B981", "caption": "domain", "tags": ["Domain", "core", "domain"]])
        XCTAssertFalse(r.hasPrefix(ToolOutcome.fail("")), r)
        let c = try island(m, core)
        XCTAssertEqual(c["x"] as? Double, 30); XCTAssertEqual(c["z"] as? Double, -12); XCTAssertEqual(c["y"] as? Double, 8)
        XCTAssertEqual(c["yaw"] as? Double ?? 0, 30, accuracy: 0.11)
        XCTAssertEqual(c["pitch"] as? Double ?? 0, 10, accuracy: 0.11)
        XCTAssertEqual(c["roll"] as? Double ?? 0, -5, accuracy: 0.11)
        XCTAssertEqual(c["size"] as? Double, 9); XCTAssertEqual(c["shape"] as? String, "circle")
        XCTAssertEqual(c["color"] as? String, "#10B981"); XCTAssertEqual(c["caption"] as? String, "domain")
        XCTAssertEqual(c["tags"] as? [String], ["core", "domain"], "trimmed, lowercased, once each")
        XCTAssertEqual(c["placed"] as? Bool, true)
    }

    func testABaseIsPlacedWhereItIsAsked() throws {
        let m = model()
        let base = try XCTUnwrap(m.baseKeyByFile["ui/F0.swift"])
        XCTAssertFalse(AppActions(model: m).setIsland(["id": base, "x": 50, "z": 40, "y": 3]).hasPrefix(ToolOutcome.fail("")))
        let b = try island(m, base)
        XCTAssertEqual(b["x"] as? Double ?? 0, 50, accuracy: 0.2)
        XCTAssertEqual(b["z"] as? Double ?? 0, 40, accuracy: 0.2)
        XCTAssertEqual(b["y"] as? Double, 3)
    }

    /// The older tools are the same model functions: the same move by either gives the same bytes.
    func testTheOldToolsAndSetIslandAgree() throws {
        let m1 = model(), m2 = model()
        let s1 = m1.createSlab(name: "S", rule: GroupRule(under: "core")), s2 = m2.createSlab(name: "S", rule: GroupRule(under: "core"))
        m2.overlay.slabs[0] = { var x = m1.overlay.slabs[0]; x.id = s2; return x }()
        _ = AppActions(model: m1).movePlate(s1, 4, -2, 6)
        _ = AppActions(model: m2).setIsland(["id": s2, "dx": 4, "dz": -2, "dy": 6])
        XCTAssertEqual(m1.overlay.slabs[0].centerX, m2.overlay.slabs[0].centerX)
        XCTAssertEqual(m1.overlay.slabs[0].centerZ, m2.overlay.slabs[0].centerZ)
        XCTAssertEqual(m1.overlay.plateOffsets[s1], m2.overlay.plateOffsets[s2])
    }

    func testABadValueChangesNothing() throws {
        let m = model()
        let core = m.createSlab(name: "Core", rule: GroupRule(under: "core"))
        _ = m.createSlab(name: "UI", rule: GroupRule(under: "ui"))
        let base = try XCTUnwrap(m.baseKeyByFile["docs/F0.swift"])
        let before = m.overlay
        let a = AppActions(model: m)
        for bad: [String: Any] in [["id": core, "color": "green", "y": 4], ["id": core, "shape": "hexagon"],
                                   ["ids": [core, "UI"], "x": 3], ["id": base, "size": 4], ["id": core, "collapsed": true],
                                   ["id": "slab:nope", "y": 1], ["id": core], ["match": ["kind": "planet"], "y": 1]] {
            let r = a.setIsland(bad)
            XCTAssertTrue(r.hasPrefix(ToolOutcome.fail("")), "\(bad) → \(r)")
            XCTAssertEqual(m.overlay, before, "nothing changed for \(bad)")
        }
    }

    func testIslandsSelectedByTagMoveTogetherAsOneStep() throws {
        let m = model()
        let a = m.createSlab(name: "A", rule: GroupRule(under: "core")), b = m.createSlab(name: "B", rule: GroupRule(under: "ui"))
        m.setIslandTags(a, ["adapter"]); m.setIslandTags(b, ["adapter"])
        m.workDidChangeByApp()
        XCTAssertFalse(AppActions(model: m).setIsland(["match": ["tag": "adapter"], "dy": 5]).hasPrefix(ToolOutcome.fail("")))
        m.flushHistory()
        XCTAssertEqual(m.islandLift(a), 5); XCTAssertEqual(m.islandLift(b), 5)
        XCTAssertEqual(m.boardHistory.undoSteps.count, 1, "one change, one undo step")
    }

    func testCreateAndDeleteSlabSayWhenTheyDidNothing() {
        let m = model()
        let a = AppActions(model: m)
        XCTAssertTrue(a.createSlab("X", nil, nil, ["core"], nil, nil, "hexagon").hasPrefix(ToolOutcome.fail("nothing made")))
        XCTAssertTrue(m.overlay.slabs.isEmpty)
        XCTAssertTrue(a.deleteSlab("slab:nope").hasPrefix(ToolOutcome.fail("nothing deleted")))
        XCTAssertTrue(a.setSlabGeometry("slab:nope", 1, 1, nil).hasPrefix(ToolOutcome.fail("")))
    }

    func testTurnAnglesRoundTrip() {
        for (y, p, r) in [(30, 10, -5), (0, 0, 0), (-120, 40, 15), (90, 0, 0)] as [(Float, Float, Float)] {
            let e = AppModel.eulerDegrees(AppModel.quaternion(yaw: y, pitch: p, roll: r))
            XCTAssertEqual(e.x, y, accuracy: 0.01); XCTAssertEqual(e.y, p, accuracy: 0.01); XCTAssertEqual(e.z, r, accuracy: 0.01)
        }
    }

    /// A layout that uses none of the new keys is written exactly as before (version 1); one that does says 2.
    func testTheLayoutFileVersionFollowsWhatItUses() throws {
        var o = SceneOverlay()
        XCTAssertEqual(o.writtenVersion, 1)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(o), as: UTF8.self).contains("islandTags"))
        o.islandTags["slab:x"] = ["domain"]
        XCTAssertEqual(o.writtenVersion, 2)
        let back = try JSONDecoder().decode(SceneOverlay.self, from: JSONEncoder().encode(o))
        XCTAssertEqual(back.islandTags, ["slab:x": ["domain"]])
    }
}
