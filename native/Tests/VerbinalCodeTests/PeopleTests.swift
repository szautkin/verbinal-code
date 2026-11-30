import XCTest
import Metal
import simd
@testable import VerbinalCode

/// The "little developer" minifig mesh + the spawn/placement/cull logic.
final class PeopleTests: XCTestCase {

    // MARK: mesh

    func testPersonMeshIsWellFormed() {
        let (verts, idx) = PersonMesh.make()
        XCTAssertEqual(verts.count, 216, "9 flat-shaded boxes × 6 faces × 4 verts")
        XCTAssertEqual(idx.count, 324, "9 boxes × 6 faces × 6 indices")
        XCTAssertEqual(idx.count % 3, 0, "triangles")
        for i in idx { XCTAssertLessThan(Int(i), verts.count, "index in range") }

        var parts = Set<Int>()
        for v in verts {
            parts.insert(Int(v.part.rounded()))
            XCTAssertEqual(simd_length(v.normal), 1, accuracy: 0.01, "unit normal")
            XCTAssertGreaterThanOrEqual(v.position.y, -0.001, "feet on the ground (y ≥ 0)")
            XCTAssertLessThanOrEqual(v.position.y, PersonMesh.bounds.max.y + 0.001)
            XCTAssertLessThanOrEqual(abs(v.position.x), abs(PersonMesh.bounds.max.x) + 0.001)
        }
        XCTAssertEqual(parts, [0, 1, 2, 3, 4, 5, 6, 7], "every body part is present and tagged")
    }

    // MARK: density (pure)

    func testDensityIsOnePerFiveClamped() {
        XCTAssertEqual(PeopleSystem.count(forChanged: 0), 0)
        XCTAssertEqual(PeopleSystem.count(forChanged: 1), 1)   // a single edit still gets a dev
        XCTAssertEqual(PeopleSystem.count(forChanged: 5), 1)
        XCTAssertEqual(PeopleSystem.count(forChanged: 8), 2)   // round(1.6)
        XCTAssertEqual(PeopleSystem.count(forChanged: 12), 2)  // round(2.4)
        XCTAssertEqual(PeopleSystem.count(forChanged: 13), 3)  // round(2.6)
        XCTAssertEqual(PeopleSystem.count(forChanged: 200), 8) // clamped — a branch switch isn't a mob
    }

    // MARK: spawn / placement / cull

    @MainActor
    func testSpawnPlacesDevelopersFacingTheirFiles() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let people = try XCTUnwrap(PeopleSystem(device: device, ringSize: 3))

        // 10 distinct file boxes spread across the board.
        var picks: [PickEntry] = []
        var files: [String] = []
        var centers: [SIMD2<Float>] = []
        for i in 0..<10 {
            let x = Float(i) * 2.5 - 11, z = Float(i % 4) * 2.5 - 3
            picks.append(PickEntry(shape: .prism, local: i, count: 1,
                                   mn: SIMD3(x - 1, 0, z - 1), mx: SIMD3(x + 1, 1.5, z + 1),
                                   target: .file("f\(i).swift")))
            files.append("f\(i).swift"); centers.append(SIMD2(x, z))
        }
        let board = BuiltBoard(instancesByClass: [.prism: []], picks: picks, fileRegions: [], dirRegions: [])

        people.spawn(forFiles: files, in: board, now: 0)
        XCTAssertEqual(people.spawnedCount, 2, "10 changed files → 2 developers")

        for i in 0..<people.spawnedCount {
            let p = people.spawnedPosition(i)
            XCTAssertEqual(p.y, 0, accuracy: 0.001, "stands on the ground")
            // faces a file box: the figure's forward axis points toward the nearest box centre.
            let here = SIMD2(p.x, p.z)
            let nearest = centers.min { simd_distance($0, here) < simd_distance($1, here) }!
            let toBox = simd_normalize(nearest - here)
            let fwd = people.spawnedFacing(i)
            XCTAssertGreaterThan(simd_dot(SIMD2(fwd.x, fwd.z), toBox), 0.7, "the developer looks at its file")
        }
        // desynced so a crowd isn't robotic
        if people.spawnedCount >= 2 { XCTAssertNotEqual(people.spawnedPhase(0), people.spawnedPhase(1)) }

        people.update(now: 100)   // past lifetime + fade
        XCTAssertEqual(people.spawnedCount, 0, "removed after their linger")
    }

    // Devnions stand ON the plate, not the y=0 void: a box lifted to elevation 5 (its plate floats up
    // there) must place the developer's feet at ~5, not 0 (the bug where they floated under the board).
    @MainActor
    func testDevnionStandsOnElevatedPlate() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let people = try XCTUnwrap(PeopleSystem(device: device, ringSize: 3))
        let picks = [PickEntry(shape: .prism, local: 0, count: 1,
                               mn: SIMD3<Float>(-1, 5, -1), mx: SIMD3<Float>(1, 6.5, 1), target: .file("core/a.swift"))]
        let board = BuiltBoard(instancesByClass: [.prism: []], picks: picks, fileRegions: [], dirRegions: [])
        people.spawn(forFiles: ["core/a.swift"], in: board, now: 0)
        XCTAssertGreaterThanOrEqual(people.spawnedCount, 1, "a developer popped in")
        XCTAssertEqual(people.spawnedPosition(0).y, 5, accuracy: 0.001, "feet on the plate surface (y=5), not the void")
    }

    // MARK: walkers (idle roam + agent pointer)

    @MainActor
    func testWalkersRoamThenWindDown() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let people = try XCTUnwrap(PeopleSystem(device: device, ringSize: 3))
        var picks: [PickEntry] = []
        for i in 0..<4 {
            let x = Float(i) * 4 - 6
            picks.append(PickEntry(shape: .prism, local: i, count: 1,
                                   mn: SIMD3(x - 1, 0, -1), mx: SIMD3(x + 1, 1.5, 1), target: .file("f\(i).swift")))
        }
        people.setBoardTargets(BuiltBoard(instancesByClass: [.prism: []], picks: picks, fileRegions: [], dirRegions: []))

        people.setWanderers(2, now: 0)
        XCTAssertEqual(people.walkerCountForTest, 2, "idle → ambient walkers spawned")

        let start = people.spawnedPosition(0)
        var peakGait: Float = 0
        for k in 1...10 { people.update(now: Double(k) * 0.1); peakGait = max(peakGait, people.walkerGait(0)) }
        let moved = people.spawnedPosition(0)
        XCTAssertNotEqual(SIMD2(start.x, start.z), SIMD2(moved.x, moved.z), "the walker moved toward its target")
        XCTAssertGreaterThan(peakGait, 0.5, "the walk gait blends in while moving")

        people.setWanderers(0, now: 2.0)
        XCTAssertEqual(people.walkerCountForTest, 0, "not idle → wanderers wound down")

        people.setWanderers(20, now: 3.0)
        XCTAssertEqual(people.walkerCountForTest, PeopleSystem.maxWanderers,
                       "idle roam is capped so a request of 20 doesn't flood the board")

        people.setWanderers(0, now: 3.1)
        XCTAssertEqual(people.walkerCountForTest, 0)

        // An agent-read visit with no walkers present spawns one heading to that box.
        people.walkerVisit(boxCenter: SIMD2(6, 0), half: 1, y: 0, module: "·root", now: 3.2)
        XCTAssertEqual(people.walkerCountForTest, 1)
    }

    @MainActor
    func testNoDevelopersWhenNothingChanged() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let people = try XCTUnwrap(PeopleSystem(device: device, ringSize: 3))
        people.spawn(forFiles: [], in: BuiltBoard(instancesByClass: [:], picks: [], fileRegions: [], dirRegions: []),
                     now: 0)
        XCTAssertEqual(people.spawnedCount, 0)
    }
}
