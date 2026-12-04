import XCTest
import simd
@testable import VerbinalCode

/// QA-04: an island's name is never under its own buildings — it is printed on the water in front of the island,
/// like the automatic islands' names, and it belongs to its island (it rides it when the island moves).
final class IslandLabelPlacementTests: XCTestCase {
    private func board(rotations: [String: simd_quatf] = [:], lift: Float = 0, water: Bool = true) -> BuiltBoard {
        var files: [FileEntry] = []
        for i in 0..<24 { files.append(FileEntry(path: "mcp/f\(i).swift", loc: 40 + i * 25, bytes: 1000)) }
        for i in 0..<10 { files.append(FileEntry(path: "core/c\(i).swift", loc: 60, bytes: 1000)) }
        let repo = RepoModel(root: "/tmp/labels", files: files)
        var baseOf: [String: String] = [:]
        for f in files { baseOf[f.path] = f.path.hasPrefix("mcp/") ? "slab:mcp" : "base:core" }
        let zones = ["slab:mcp": SlabZone(center: SIMD2<Float>(30, 0), radius: 6)]
        let offsets = BoardLayout.baseFileOffsets(repo: repo, baseByFile: baseOf, slabZones: zones) ?? [:]
        var r = BoardBuildRequest(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [], mode: .file)
        r.offsets = offsets; r.platesActive = true; r.baseOf = baseOf; r.slabZones = zones
        r.plateCaptions = ["slab:mcp": "MCP & Agent"]; r.plateAutoCaptions = ["base:core": "core"]
        r.plateSubcaptions = ["slab:mcp": "agents"]; r.rotations = rotations
        if lift != 0 { r.elevations = Dictionary(uniqueKeysWithValues: files.filter { $0.path.hasPrefix("mcp/") }.map { ($0.path, lift) }) }
        r.waterNames = water
        return BoardScene.build(r)
    }

    func testASlabsNameLiesInFrontOfItsIslandNotUnderItsBuildings() throws {
        let b = board()
        let name = try XCTUnwrap(b.packageLabels.first { $0.text == "MCP & Agent" })
        XCTAssertEqual(name.owner, "slab:mcp")
        XCTAssertTrue(name.atlas && name.faceUp && !name.muted, "printed on the water, bright: a name the person gave")
        let glyphs = b.picks.filter { if case .file = $0.target { return true }; return false }
        XCTAssertFalse(glyphs.isEmpty)
        for g in glyphs {   // the label's whole quad, not just its centre, is clear of every building
            let overlapsX = name.center.x + name.half > g.mn.x && name.center.x - name.half < g.mx.x
            let overlapsZ = name.center.z + name.half * 0.5 > g.mn.z && name.center.z - name.half * 0.5 < g.mx.z
            XCTAssertFalse(overlapsX && overlapsZ, "the name covers or sits under \(g.target)")
        }
        let plate = try XCTUnwrap(b.picks.first { if case .base("slab:mcp") = $0.target { return true }; return false })
        XCTAssertGreaterThan(name.center.z, plate.mx.z, "in front of the plate's edge")
        let sub = try XCTUnwrap(b.packageLabels.first { $0.text == "agents" })
        XCTAssertGreaterThan(sub.center.z, name.center.z, "the caption sits under the name")
        XCTAssertEqual(b.packageLabels.first { $0.text == "core" }?.muted, true, "an automatic name stays muted")
    }

    func testANameFollowsItsOwnIslandsTurnNotANeighbours() throws {
        let tilt = simd_quatf(angle: 0.4, axis: SIMD3<Float>(1, 0, 0))
        let spin = simd_quatf(angle: 0.6, axis: SIMD3<Float>(0, 1, 0))
        let still = try XCTUnwrap(board().packageLabels.first { $0.text == "MCP & Agent" })
        let turned = try XCTUnwrap(board(rotations: ["slab:mcp": spin]).packageLabels.first { $0.text == "MCP & Agent" })
        XCTAssertNotEqual(still.center, turned.center, "it rides its island's turn")
        XCTAssertEqual(turned.center.y, still.center.y, accuracy: 1e-4, "a turn keeps it on the water")
        let core = try XCTUnwrap(board(rotations: ["base:core": tilt]).packageLabels.first { $0.text == "MCP & Agent" })
        XCTAssertEqual(still.center, core.center, "another island's tumble leaves it alone")
    }

    // B2, QA3-02: a name is lettered on the water only where there IS water under it. A raised island's name hung in
    // the air in front of it, and from above lay over whatever island was lower ("HUMAN UI SHELL" on App Orchestrator).
    func testARaisedIslandsNameIsNeverPrintedInTheAir() {
        let raised = board(lift: 16)
        XCTAssertNil(raised.packageLabels.first { $0.text == "MCP & Agent" }, "no name in the air: the island's pill names it")
        XCTAssertNil(raised.packageLabels.first { $0.text == "agents" }, "nor its caption")
        XCTAssertNotNil(raised.packageLabels.first { $0.text == "core" }, "an island on the water keeps its lettering")
        let tipped = board(rotations: ["slab:mcp": simd_quatf(angle: 0.4, axis: SIMD3<Float>(1, 0, 0))])
        XCTAssertNil(tipped.packageLabels.first { $0.text == "MCP & Agent" }, "a tipped island's name would lean into the air too")
        XCTAssertTrue(raised.packageLabels.filter(\.atlas).allSatisfy { abs($0.center.y - 0.04) < 1e-3 },
                      "every name left is on the water")
    }

    func testWaterLetteringIsTheSettingsToGive() {
        XCTAssertTrue(board(water: false).packageLabels.filter(\.atlas).isEmpty, "off: the pills alone name the islands")
    }
}
