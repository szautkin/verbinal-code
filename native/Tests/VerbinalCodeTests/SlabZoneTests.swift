import XCTest
import simd
@testable import VerbinalCode

/// Slabs are free RTS-style ZONES: their footprint is their own `center` + `radius` metadata (not the file
/// bbox), they spawn without overlapping existing islands, and persist that geometry. Exercises the pure
/// placement math, the Codable migration, and `slabZonesForBuild`.
@MainActor
final class SlabZoneTests: XCTestCase {

    // MARK: placement (RTS "can't place here" nudge)

    func testPlacementKeepsClearStart() {
        let c = IslandSeparation.clearCenter(start: SIMD2<Float>(0, 0), radius: 4,
                                             occupied: [.init(center: SIMD2<Float>(40, 40), radius: 5)])
        XCTAssertEqual(c.x, 0, accuracy: 0.001); XCTAssertEqual(c.y, 0, accuracy: 0.001)
    }

    func testPlacementNudgesClearOfEveryFootprint() {
        let occ: [IslandSeparation.Disc] = [.init(center: SIMD2(0, 0), radius: 5), .init(center: SIMD2(9, 0), radius: 5),
                                            .init(center: SIMD2(0, 9), radius: 5)]
        let c = IslandSeparation.clearCenter(start: SIMD2<Float>(0, 0), radius: 4, occupied: occ)
        for o in occ {
            XCTAssertGreaterThanOrEqual(simd_distance(c, o.center), o.radius + 4 + 1.5 - 0.001,
                                        "placed zone clears every island by the full radius + radius(4) + gap(1.5)")
        }
    }

    // MARK: Codable (geometry persists; tolerant migration of pre-geometry slabs)

    func testGeometryCodableRoundTrip() throws {
        let s = Slab(id: "slab:1", name: "Z", centerX: 12, centerZ: -3, radius: 7)
        let back = try JSONDecoder().decode(Slab.self, from: try JSONEncoder().encode(s))
        XCTAssertEqual(back.centerX, 12); XCTAssertEqual(back.centerZ, -3); XCTAssertEqual(back.radius, 7)
    }

    func testTolerantDecodeOfPreGeometrySlab() throws {
        let json = Data(#"{"id":"slab:1","name":"Z"}"#.utf8)
        let s = try JSONDecoder().decode(Slab.self, from: json)
        XCTAssertNil(s.centerX); XCTAssertNil(s.centerZ); XCTAssertNil(s.radius)
        XCTAssertEqual(s.name, "Z")
    }

    // MARK: slabZonesForBuild (explicit geometry wins; empty slab still gets a zone)

    func testZoneUsesExplicitGeometry() {
        let m = AppModel.shared
        let savedRepo = m.repo, savedOverlay = m.overlay, savedBases = m.basesMode
        defer { m.repo = savedRepo; m.overlay = savedOverlay; m.setBasesMode(savedBases); m.sceneVersion += 1 }
        m.overlay = .default
        m.repo = RepoModel(root: "/r", files: [FileEntry(path: "src/a.ts", loc: 10, bytes: 100),
                                               FileEntry(path: "src/b.ts", loc: 10, bytes: 100)])
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true); m.sceneVersion += 1

        let id = m.createSlab(name: "Zone")           // proxy is nil in tests → centre stays unplaced
        m.setSlabCenter(id, x: 15, z: -5); m.setSlabRadius(id, 8)
        let zone = m.slabZonesForBuild[id]
        XCTAssertEqual(zone?.center.x ?? -99, 15, accuracy: 0.01)
        XCTAssertEqual(zone?.center.y ?? -99, -5, accuracy: 0.01)
        XCTAssertEqual(zone?.radius ?? -99, 8, accuracy: 0.01)

        // An empty, unplaced slab still gets a zone (so it's visible) at the default radius.
        let empty = m.createSlab(name: "Empty")
        XCTAssertNotNil(m.slabZonesForBuild[empty], "an empty slab still renders a zone")
        XCTAssertEqual(m.slabZonesForBuild[empty]?.radius ?? -99, AppModel.defaultSlabRadius, accuracy: 0.01)
    }
}
