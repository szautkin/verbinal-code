import XCTest
import simd
@testable import VerbinalCode

/// QA-04: an island's name is never under its own buildings — it is printed on the water in front of the island,
/// like the automatic islands' names, and it belongs to its island (it rides it when the island moves).
final class IslandLabelPlacementTests: XCTestCase {
    private func board(rotations: [String: simd_quatf] = [:]) -> BuiltBoard {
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

    func testANameFollowsItsOwnIslandsTumbleNotANeighbours() throws {
        let tilt = simd_quatf(angle: 0.4, axis: SIMD3<Float>(1, 0, 0))
        let still = try XCTUnwrap(board().packageLabels.first { $0.text == "MCP & Agent" })
        let tumbled = try XCTUnwrap(board(rotations: ["slab:mcp": tilt]).packageLabels.first { $0.text == "MCP & Agent" })
        XCTAssertNotEqual(still.center, tumbled.center, "it rides its island's tumble")
        let core = try XCTUnwrap(board(rotations: ["base:core": tilt]).packageLabels.first { $0.text == "MCP & Agent" })
        XCTAssertEqual(still.center, core.center, "another island's tumble leaves it alone")
    }
}
