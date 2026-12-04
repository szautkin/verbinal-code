import XCTest
import simd
import TestSupport
@testable import VerbinalCode

/// C2 (QA2-07, X-4): islands have a height in island mode, and a placed island stays where it was put.
@MainActor
final class IslandHeightTests: XCTestCase {
    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("height"), autoLoadOnInit: false, liveWatcher: false)
        var files: [FileEntry] = []
        for d in ["core", "ui", "docs"] { for i in 0..<6 { files.append(FileEntry(path: "\(d)/F\(i).swift", loc: 40 + i * 10, bytes: 400)) } }
        m.repo = RepoModel(root: "/r", files: files)
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        return m
    }

    private func build(_ m: AppModel) -> BuiltBoard {
        var r = BoardBuildRequest(repo: m.displayRepo!, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [], mode: .file)
        r.offsets = m.memberFileOffsets(); r.elevations = m.memberFileElevations(); r.platesActive = true
        r.baseOf = m.baseKeyByFile; r.slabZones = m.slabZonesForBuild
        return BoardScene.build(r)
    }

    func testARaisedSlabLiftsItsPlateAndFilesAndOnlyThem() throws {
        let m = model()
        let core = m.createSlab(name: "Core", rule: GroupRule(under: "core"))
        XCTAssertNotNil(m.movePlate(core, dx: 0, dy: 10, dz: 0))
        let elev = m.memberFileElevations()
        XCTAssertEqual(elev["core/F0.swift"], 10, "the slab's files rise")
        XCTAssertNil(elev["ui/F0.swift"], "nothing else does")
        let board = build(m)
        let c = try XCTUnwrap(board.plateCenters[core])
        let other = try XCTUnwrap(board.plateCenters.first { $0.key != core }?.value)
        XCTAssertEqual(c.y - other.y, 10, accuracy: 0.01, "and its plate with them")
    }

    func testAnAutoIslandRisesToo() {
        let m = model()
        let base = m.baseKeyByFile["ui/F0.swift"]!
        XCTAssertNotNil(m.movePlate(base, dx: 0, dy: 6, dz: 0))
        XCTAssertEqual(m.memberFileElevations()["ui/F3.swift"], 6)
    }

    func testAPlacedSlabNeverMovesAndOnlySameHeightCollides() throws {
        let m = model()
        let a = m.createSlab(name: "A", rule: GroupRule(under: "core"))
        let b = m.createSlab(name: "B", rule: GroupRule(under: "ui"))
        m.setSlabCenter(a, x: 0, z: 0)
        m.setSlabCenter(b, x: 0, z: 0)            // right on top of A, both placed
        XCTAssertEqual(m.slabZonesForBuild[a]?.center, SIMD2(0, 0))
        XCTAssertEqual(m.slabZonesForBuild[b]?.center, SIMD2(0, 0), "placed: the layout doesn't move it")
        XCTAssertEqual(m.placedCollisions().count, 1, "a collision between placed islands is allowed — and said")
        m.movePlate(b, dx: 0, dy: 12, dz: 0)
        XCTAssertEqual(m.slabZonesForBuild[b]?.center, SIMD2(0, 0), "still exactly where it was put")
        XCTAssertTrue(m.placedCollisions().isEmpty, "a floor above another is not a collision")
        let r = AppActions(model: m).movePlate(b, 0, 0, -12)
        XCTAssertTrue(r.contains("“A” and “B” overlap on one floor"), "the answer names it: \(r)")
    }

    func testAnUnplacedSlabMakesRoomForAPlacedOneEvenIfItCameFirst() {
        let m = model()
        let first = m.createSlab(name: "First", rule: GroupRule(under: "core"))
        m.overlay.slabs[0].centerX = 0; m.overlay.slabs[0].centerZ = 0   // where it was dropped, not placed
        let second = m.createSlab(name: "Second", rule: GroupRule(under: "ui"))
        m.setSlabCenter(second, x: 0, z: 0)                                 // placed on top of it
        XCTAssertEqual(m.slabZonesForBuild[second]?.center, SIMD2(0, 0), "the placed one stays")
        XCTAssertNotEqual(m.slabZonesForBuild[first]?.center, SIMD2(0, 0), "the unplaced one makes room")
    }

    func testMovePlateNeverReportsAMoveItDidNotMake() {
        let m = model()
        let r = AppActions(model: m).movePlate("slab:nope", 1, 0, 0)
        XCTAssertTrue(r.hasPrefix(ToolOutcome.fail("nothing moved")), r)
        XCTAssertTrue(m.overlay.plateOffsets.isEmpty)
        let id = m.createSlab(name: "S", rule: GroupRule(under: "core"))
        XCTAssertTrue(AppActions(model: m).movePlate(id, 2, 3, 4).contains("y 4.0"))
    }

    func testResetGivesPlacedIslandsBackToTheLayoutAndOldFilesKeepTheirBytes() throws {
        let m = model()
        let id = m.createSlab(name: "S", rule: GroupRule(under: "core"))
        let unplacedBytes = try JSONEncoder().encode(m.overlay.slabs[0])
        XCTAssertFalse(String(decoding: unplacedBytes, as: UTF8.self).contains("placed"), "unplaced: no new key in the file")
        m.movePlate(id, dx: 1, dy: 2, dz: 0)
        XCTAssertTrue(m.overlay.slabs[0].placed)
        m.resetPlateOffsets()
        XCTAssertFalse(m.overlay.slabs[0].placed)
        XCTAssertTrue(m.overlay.plateOffsets.isEmpty)
    }
}
