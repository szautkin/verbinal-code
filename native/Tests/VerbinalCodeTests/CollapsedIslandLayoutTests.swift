import XCTest
import TestSupport
@testable import VerbinalCode

/// Collapsed islands no longer pay per-file layout on every scene change — without moving anything:
///  • the scene build skips disc-packing a collapsed island's files (only surface emission reads those cells, and
///    it skips exactly those files), and
///  • the model's island / plate / galaxy offsets are memoized on their true inputs instead of `sceneVersion`.
/// Both are optimisations only, so the geometry is pinned: the fingerprints below were recorded from the code
/// BEFORE the change, for islands none / some / all collapsed, on octagon, circle and rect plates.
final class CollapsedIslandLayoutTests: XCTestCase {

    private func repo() -> RepoModel {
        var files: [FileEntry] = []
        for (d, n) in [("app/feature", 7), ("app/core", 5), ("lib/net", 6), ("lib/util", 3), ("docs", 2)] {
            for i in 0..<n { files.append(FileEntry(path: "\(d)/f\(i).ts", loc: 40 + i * 37, bytes: 900)) }
        }
        files.append(FileEntry(path: "README.md", loc: 12, bytes: 300))
        return RepoModel(root: "/r", files: files)
    }

    private func fingerprint(_ b: BuiltBoard) -> Double {
        var fp = 0.0
        for (_, insts) in b.instancesByClass {
            for i in insts { let t = i.model.columns.3; let s = i.model.columns.0; fp += Double(t.x) * 3 + Double(t.y) * 5 + Double(t.z) * 7 + Double(s.x) * 17 }
        }
        for q in b.picks { fp += Double(q.mn.x + q.mn.z) * 11 + Double(q.mx.x + q.mx.z) * 13 }
        for (k, c) in b.plateCenters.sorted(by: { $0.key < $1.key }) { fp += Double(c.x * 19 + c.z * 23) * Double(k.count) }
        return fp
    }

    func testIslandGeometryIsUnchangedWhateverIsCollapsed() {
        let r = repo()
        let p = BaseClustering.structural(files: r.files.map { (path: $0.path, weight: $0.loc) }, options: .init(maxBases: 6))
        let offs = BoardLayout.baseFileOffsets(repo: r, baseByFile: p.baseByFile) ?? [:]
        let ids = p.bases.map(\.id)
        // Recorded from the build before collapsed islands stopped being disc-packed (commit ed2e317).
        let golden: [(String, Set<String>, PlateShape, Double, Int)] = [
            ("none", [], .octagon, 15542.545726, 30), ("none", [], .circle, 15542.545726, 30), ("none", [], .rect, 15657.605492, 30),
            ("two", Set(ids.prefix(2)), .octagon, 22376.465877, 18), ("two", Set(ids.prefix(2)), .circle, 22376.465877, 18),
            ("two", Set(ids.prefix(2)), .rect, 22168.218775, 18),
            ("all", Set(ids), .octagon, 16052.632141, 6), ("all", Set(ids), .circle, 16052.632141, 6), ("all", Set(ids), .rect, 15489.913392, 6),
        ]
        for (label, collapsed, shape, fp, picks) in golden {
            let b = BoardScene.build(BoardBuildRequest(repo: r, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
                                                       offsets: offs, platesActive: true, plateShape: shape, baseOf: p.baseByFile,
                                                       collapsedBases: collapsed, mode: .file))
            XCTAssertEqual(fingerprint(b), fp, accuracy: 1e-3, "\(label) collapsed, \(shape) plates")
            XCTAssertEqual(b.picks.count, picks, "\(label) collapsed, \(shape) plates")
            XCTAssertEqual(Set(b.plateCenters.keys), Set(ids), "every island keeps its slab")
        }
    }

    /// The model's offsets: the memoized mode offsets plus group nudges, exactly as the per-scene computation
    /// produced them — kept across a plain scene bump, and recomputed when an input (a pin) changes.
    @MainActor
    func testTheModelsOffsetsAreMemoizedOnTheirInputs() throws {
        let m = AppModel(defaults: ephemeralDefaults("collapsed-offsets"))
        m.repo = repo()
        XCTAssertTrue(m.basesMode)
        func expected() -> [String: SIMD2<Float>] {
            BoardLayout.baseFileOffsets(repo: m.displayRepo, baseByFile: m.effectivePartition.keyByFile,
                                        slabZones: m.slabZonesForBuild) ?? [:]
        }
        let first = m.memberFileOffsets()
        XCTAssertEqual(first, expected())

        m.sceneVersion += 1                          // a selection / collapse / colour edit
        XCTAssertEqual(m.memberFileOffsets(), first)

        // A group nudge composes on top of the memoized mode offsets: group + mode, as before.
        m.overlay.groups = [BoardGroup(id: "group:g", name: "g", members: ["file:app/core/f0.ts"], dx: 2, dz: -1)]
        m.sceneVersion += 1
        let nudged = m.memberFileOffsets()
        XCTAssertEqual(nudged["app/core/f0.ts"], SIMD2<Float>(2, -1) + (first["app/core/f0.ts"] ?? .zero))
        XCTAssertEqual(nudged.filter { $0.key != "app/core/f0.ts" }, first.filter { $0.key != "app/core/f0.ts" })

        // A pin re-homes a file onto another island → the mode offsets are an input change, recomputed.
        let target = try XCTUnwrap(m.basePartition.bases.first { $0.id != m.basePartition.baseByFile["docs/f0.ts"] }?.id)
        m.overlay.groups = []
        m.overlay.basePins = ["docs/f0.ts": target]
        m.sceneVersion += 1
        let pinned = m.memberFileOffsets()
        XCTAssertEqual(pinned, expected())
        XCTAssertNotEqual(pinned["docs/f0.ts"], first["docs/f0.ts"], "the pinned file moved to its new island")

        // A skip edit changes the file list → recomputed over the new list.
        m.overlay.basePins = [:]
        m.setDirExcluded("docs", true)
        XCTAssertNil(m.memberFileOffsets()["docs/f1.ts"])
        XCTAssertEqual(m.memberFileOffsets(), expected())
    }
}
