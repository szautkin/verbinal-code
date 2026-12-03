import XCTest
import simd
@testable import VerbinalCode

/// QA-03: islands never overlap — not slabs made in a row that grew with their files, not the automatic islands
/// around them. Pure rules first, then the whole pipeline (settle → layout → build) measured on plates as drawn.
final class IslandSeparationTests: XCTestCase {
    typealias Disc = IslandSeparation.Disc

    private func assertApart(_ discs: [Disc], gap: Float = 0, file: StaticString = #filePath, line: UInt = #line) {
        for i in discs.indices { for j in discs.indices where j > i {
            let d = simd_distance(discs[i].center, discs[j].center)
            XCTAssertGreaterThanOrEqual(d + 1e-3, discs[i].radius + discs[j].radius + gap,
                                        "\(discs[i]) and \(discs[j]) overlap", file: file, line: line)
        } }
    }

    func testSettlingKeepsTheFirstAndMovesOnlyWhatOverlaps() {
        let discs = (0..<7).map { i in Disc(center: SIMD2<Float>(Float(i) * 0.8, 0), radius: 6) }
        let far = Disc(center: SIMD2<Float>(200, 200), radius: 3)
        let centers = IslandSeparation.settle(discs + [far])
        XCTAssertEqual(centers[0], discs[0].center, "the first slab stays where the person put it")
        XCTAssertEqual(centers.last, far.center, "a clear slab never moves")
        assertApart(zip(discs + [far], centers).map { Disc(center: $1, radius: $0.radius) }, gap: IslandSeparation.gap)
    }

    func testAutoIslandsMakeRoomAndOnlyThoseThatMust() {
        let slab = Disc(center: .zero, radius: 8)
        let onIt = Disc(center: SIMD2<Float>(3, 0), radius: 4), clear = Disc(center: SIMD2<Float>(40, 0), radius: 4)
        let out = IslandSeparation.avoid([onIt, clear], fixed: [slab])
        XCTAssertEqual(out[1], clear.center, "an island already clear keeps its place")
        assertApart([slab, Disc(center: out[0], radius: 4), Disc(center: out[1], radius: 4)], gap: IslandSeparation.gap)
    }

    /// The QA scene in miniature: seven rule slabs created one after another near the same spot (each placed at the
    /// empty-slab size, then grown by its files), around automatic islands. Every plate the build draws is clear of
    /// every other.
    @MainActor
    func testSevenSlabsMadeInARowAndTheAutoIslandsNeverOverlap() throws {
        var files: [FileEntry] = []
        var baseOf: [String: String] = [:]
        for s in 0..<7 { for i in 0..<(20 + s * 6) {
            let p = "slab\(s)/f\(i).swift"
            files.append(FileEntry(path: p, loc: 30 + (i * 37) % 400, bytes: 1000)); baseOf[p] = "slab:\(s)"
        } }
        for a in 0..<5 { for i in 0..<15 {
            let p = "auto\(a)/g\(i).swift"
            files.append(FileEntry(path: p, loc: 50 + i * 20, bytes: 1000)); baseOf[p] = "base:auto\(a)"
        } }
        let repo = RepoModel(root: "/tmp/sep", files: files)
        let unit = BoardScene.unitArea(totalLoc: files.reduce(0) { $0 + $1.loc })
        var zones: [String: SlabZone] = [:]
        for s in 0..<7 { zones["slab:\(s)"] = SlabZone(center: SIMD2<Float>(Float(s) * 9, 0), radius: AppModel.defaultSlabRadius) }
        var filesOf: [String: [(path: String, loc: Int)]] = [:]
        for f in files where baseOf[f.path]!.hasPrefix("slab:") { filesOf[baseOf[f.path]!, default: []].append((f.path, f.loc)) }

        // Control: as placed (empty size), the slabs DO overlap once grown — the scenario is the QA one.
        let raw = zones.keys.sorted().map { IslandSeparation.slabDisc(zones[$0]!, files: filesOf[$0] ?? [], unitArea: unit) }
        XCTAssertTrue(raw.indices.contains { i in raw.indices.contains { j in j > i && IslandSeparation.overlaps(raw[i], raw[j], gap: 0) } })

        let settled = IslandSeparation.settleSlabs(zones, order: (0..<7).map { "slab:\($0)" }, filesOf: filesOf, unitArea: unit)
        let offsets = try XCTUnwrap(BoardLayout.baseFileOffsets(repo: repo, baseByFile: baseOf, slabZones: settled))
        var r = BoardBuildRequest(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [], mode: .file)
        r.offsets = offsets; r.platesActive = true; r.baseOf = baseOf; r.slabZones = settled
        let board = BoardScene.build(r)
        let plates = board.plateBounds.keys.sorted().map { key -> Disc in
            let b = board.plateBounds[key]!
            return Disc(center: SIMD2<Float>(b.centerX, b.centerZ), radius: max(b.w, b.d) / 2 + BoardScene.platePad)
        }
        XCTAssertEqual(plates.count, 12, "7 slabs + 5 automatic islands")
        assertApart(plates)
    }
}
