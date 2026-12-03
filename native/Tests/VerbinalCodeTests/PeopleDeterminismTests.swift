import XCTest
import Metal
import simd
@testable import VerbinalCode

/// Exercises the injectable-RNG seam on `PeopleSystem(device:ringSize:rng:)`. Walker spawn + roam jitter
/// draw from the injected generator (not the global system RNG), so a SEEDED generator makes the otherwise-
/// random walker behaviour reproducible: same seed → same spawn positions; the live path (default
/// SystemRandomNumberGenerator) stays random. This locks the seam the production code added but nothing
/// tested.
final class PeopleDeterminismTests: XCTestCase {

    /// A tiny deterministic RNG (SplitMix64) so the test controls the exact draw sequence — `Sendable`,
    /// pure, no global state. Seeding it identically reproduces every `Float/Int/Double.random(using:)`.
    private struct SeededRNG: RandomNumberGenerator {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    /// A board with several spread-out file boxes for walkers to start on + roam between.
    private func roamBoard() -> BuiltBoard {
        var picks: [PickEntry] = []
        for i in 0..<8 {
            let x = Float(i) * 3 - 10, z = Float(i % 3) * 3 - 3
            picks.append(PickEntry(shape: .prism, local: i, count: 1,
                                   mn: SIMD3(x - 1, 0, z - 1), mx: SIMD3(x + 1, 1.5, z + 1),
                                   target: .file("m\(i % 2)/f\(i).swift")))
        }
        return BuiltBoard(instancesByClass: [.prism: []], picks: picks, fileRegions: [], dirRegions: [])
    }

    /// Spawn `n` wanderers on `board` with a generator seeded `seed`, tick the simulation, and return each
    /// walker's position — the observable the RNG drives.
    @MainActor
    private func walkerPositions(device: MTLDevice, board: BuiltBoard, seed: UInt64, n: Int = 3) throws -> [SIMD3<Float>] {
        let people = try XCTUnwrap(PeopleSystem(device: device, ringSize: 3, rng: SeededRNG(seed: seed)))
        people.setBoardTargets(board)
        people.setWanderers(n, now: 0)
        for k in 1...12 { people.update(now: Double(k) * 0.1) }   // walk a few steps (RNG also drives roam re-targets)
        return (0..<people.spawnedCount).map { people.spawnedPosition($0) }
    }

    /// Same seed → byte-identical walker spawn + roam (the determinism guarantee the seam exists for).
    @MainActor
    func testSeededWalkerSpawnIsReproducible() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let board = roamBoard()
        let a = try walkerPositions(device: device, board: board, seed: 0xABCD_1234)
        let b = try walkerPositions(device: device, board: board, seed: 0xABCD_1234)

        XCTAssertEqual(a.count, b.count, "same seed → same number of walkers")
        XCTAssertEqual(a.count, 3, "setWanderers(3) on an 8-box board (maxPeople 12) spawns exactly 3 walkers")
        for (i, (pa, pb)) in zip(a, b).enumerated() {
            XCTAssertEqual(pa.x, pb.x, accuracy: 1e-6, "walker \(i) X reproduced under the same seed")
            XCTAssertEqual(pa.y, pb.y, accuracy: 1e-6, "walker \(i) Y reproduced under the same seed")
            XCTAssertEqual(pa.z, pb.z, accuracy: 1e-6, "walker \(i) Z reproduced under the same seed")
        }
    }

    /// A DIFFERENT seed drives a different spawn/roam — proof the injected RNG is actually consumed (not
    /// ignored in favour of a fixed start), so the determinism above is the seam at work, not a constant.
    @MainActor
    func testDifferentSeedChangesWalkerSpawn() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let board = roamBoard()
        let a = try walkerPositions(device: device, board: board, seed: 1)
        let c = try walkerPositions(device: device, board: board, seed: 999_983)
        // Compare the multiset of positions: a different seed picks different start boxes / roam targets, so
        // at least one walker stands somewhere the seed-1 run never placed one.
        func key(_ p: SIMD3<Float>) -> String { String(format: "%.3f,%.3f,%.3f", p.x, p.y, p.z) }
        let setA = Set(a.map(key)), setC = Set(c.map(key))
        XCTAssertNotEqual(setA, setC, "a different seed yields a different walker layout (the RNG is consumed)")
    }

    /// QA-12: devnions stay on land. Two islands with 30 units of water between them, both under ONE top-level
    /// folder (as in the islands layout); ten seconds of roaming plus an assistant "reading" a file on the far
    /// island — no walker is ever over the water.
    @MainActor
    func testWalkersNeverCrossTheWaterBetweenIslands() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        var picks: [PickEntry] = []
        for (island, x0) in [("base:native/A", Float(-30)), ("base:native/B", Float(20))] {
            for i in 0..<6 {
                let x = x0 + Float(i % 3) * 3, z = Float(i / 3) * 3
                picks.append(PickEntry(shape: .prism, local: picks.count, count: 1, mn: SIMD3(x - 0.6, 0.3, z - 0.6),
                                       mx: SIMD3(x + 0.6, 2, z + 0.6), target: .file("native/\(island.suffix(1))/f\(i).swift")))
            }
        }
        var board = BuiltBoard(instancesByClass: [.prism: []], picks: picks, fileRegions: [], dirRegions: [])
        board.plateBounds = ["base:native/A": Rect(x: -32, z: -2, w: 10, d: 7), "base:native/B": Rect(x: 18, z: -2, w: 10, d: 7)]
        let people = try XCTUnwrap(PeopleSystem(device: device, ringSize: 3, rng: SeededRNG(seed: 7)))
        people.setBoardTargets(board)
        people.setWanderers(6, now: 0)
        func onLand(_ p: SIMD3<Float>) -> Bool {   // inside a plate, give or take the stand-off beside a box
            board.plateBounds.values.contains { r in
                p.x >= r.x - 1.5 && p.x <= r.x + r.w + 1.5 && p.z >= r.z - 1.5 && p.z <= r.z + r.d + 1.5
            }
        }
        for k in 1...200 {
            let now = Double(k) * 0.05
            if k == 40 { people.walkerVisit(boxCenter: SIMD2(23, 0), half: 0.6, y: 0.3, module: "native", now: now) }
            people.update(now: now)
            for i in 0..<people.spawnedCount {
                let p = people.spawnedPosition(i)
                XCTAssertTrue(onLand(p), "walker \(i) is over the water at t=\(now): \(p)")
                if !onLand(p) { return }
            }
        }
    }
}
