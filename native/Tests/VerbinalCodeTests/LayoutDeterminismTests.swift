import XCTest
import simd
@testable import VerbinalCode

/// The load-bearing gate: "the map must not move." A treemap layout must be a
/// pure function of its input set, independent of the order files arrive in.
/// These tests pin that contract so drift across history stays detectable.
final class LayoutDeterminismTests: XCTestCase {

    // MARK: - Fixtures

    /// A fixed set of ~20 files spread across several directories with varied LOC.
    private func fixtureFiles() -> [FileEntry] {
        return [
            FileEntry(path: "src/a.swift", loc: 120, bytes: 3000),
            FileEntry(path: "src/b.swift", loc: 45, bytes: 1100),
            FileEntry(path: "src/c.swift", loc: 220, bytes: 5400),
            FileEntry(path: "src/ui/c.swift", loc: 80, bytes: 2000),
            FileEntry(path: "src/ui/d.swift", loc: 60, bytes: 1500),
            FileEntry(path: "src/ui/widgets/e.swift", loc: 33, bytes: 800),
            FileEntry(path: "src/ui/widgets/f.swift", loc: 200, bytes: 4800),
            FileEntry(path: "src/net/client.swift", loc: 310, bytes: 7600),
            FileEntry(path: "src/net/server.swift", loc: 150, bytes: 3700),
            FileEntry(path: "lib/d.swift", loc: 90, bytes: 2200),
            FileEntry(path: "lib/e.swift", loc: 12, bytes: 300),
            FileEntry(path: "lib/util/strings.swift", loc: 175, bytes: 4200),
            FileEntry(path: "lib/util/math.swift", loc: 64, bytes: 1600),
            FileEntry(path: "lib/util/io.swift", loc: 99, bytes: 2500),
            FileEntry(path: "tests/a_test.swift", loc: 140, bytes: 3400),
            FileEntry(path: "tests/b_test.swift", loc: 70, bytes: 1700),
            FileEntry(path: "docs/guide.md", loc: 250, bytes: 6000),
            FileEntry(path: "docs/api/ref.md", loc: 410, bytes: 9800),
            FileEntry(path: "README.md", loc: 30, bytes: 700),
            FileEntry(path: "Package.swift", loc: 22, bytes: 540),
        ]
    }

    private func fixtureRect() -> Rect {
        Rect(x: -10, z: -10, w: 20, d: 20)
    }

    /// A deterministic reshuffle: reverse the array, then swap two interior
    /// elements. No RNG, so the test is itself reproducible.
    private func shuffled(_ files: [FileEntry]) -> [FileEntry] {
        var out = Array(files.reversed())
        if out.count > 5 {
            out.swapAt(2, 5)
        }
        return out
    }

    // MARK: - Helpers

    /// Accuracy comparison of two footprints on the ground plane.
    private func rectsEqual(_ a: Rect, _ b: Rect, accuracy: Float = 1e-5) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, "x mismatch")
        XCTAssertEqual(a.z, b.z, accuracy: accuracy, "z mismatch")
        XCTAssertEqual(a.w, b.w, accuracy: accuracy, "w mismatch")
        XCTAssertEqual(a.d, b.d, accuracy: accuracy, "d mismatch")
    }

    /// Build a `[path: Rect]` lookup from compute's `cells`.
    private func cellMap(_ cells: [(FileEntry, Rect)]) -> [String: Rect] {
        var map: [String: Rect] = [:]
        for (file, rect) in cells {
            map[file.path] = rect
        }
        return map
    }

    /// Build a `[path: Rect]` lookup from compute's `regions`.
    private func regionMap(_ regions: [(String, Rect, Int)]) -> [String: Rect] {
        var map: [String: Rect] = [:]
        for (path, rect, _) in regions {
            map[path] = rect
        }
        return map
    }

    // MARK: - Tests

    func testDeterministic() {
        let files = fixtureFiles()
        let rect = fixtureRect()

        let first = TreemapLayout.compute(files: files, rect: rect)
        let second = TreemapLayout.compute(files: files, rect: rect)

        // Same number of cells.
        XCTAssertEqual(first.cells.count, second.cells.count)
        XCTAssertEqual(first.cells.count, files.count, "every file should produce one cell")
        // Absolute layout pin: at depth 0 the padding is 0, so the top-level tiles
        // (4 dir regions at depth 1 + the 2 root-level file cells) exactly fill the 20x20 = 400 rect.
        let topCellArea = first.cells.filter { !$0.0.path.contains("/") }.reduce(Float(0)) { $0 + $1.1.w * $1.1.d }
        let topRegionArea = first.regions.filter { $0.2 == 1 }.reduce(Float(0)) { $0 + $1.1.w * $1.1.d }
        XCTAssertEqual(topCellArea + topRegionArea, 400, accuracy: 0.01, "top-level treemap tiles conserve the full ground-plane area")

        let mapA = cellMap(first.cells)
        let mapB = cellMap(second.cells)

        // Same set of paths.
        XCTAssertEqual(Set(mapA.keys), Set(mapB.keys))

        // Each path maps to a byte-identical (to accuracy) rect.
        for (path, rectA) in mapA {
            guard let rectB = mapB[path] else {
                XCTFail("path \(path) missing from second run")
                continue
            }
            rectsEqual(rectA, rectB)
        }
    }

    func testOrderIndependent() {
        let files = fixtureFiles()
        let rect = fixtureRect()

        let ordered = TreemapLayout.compute(files: files, rect: rect)
        let reshuffled = TreemapLayout.compute(files: shuffled(files), rect: rect)

        let mapOrdered = cellMap(ordered.cells)
        let mapShuffled = cellMap(reshuffled.cells)

        XCTAssertEqual(mapOrdered.count, mapShuffled.count)
        XCTAssertEqual(Set(mapOrdered.keys), Set(mapShuffled.keys),
                       "input order must not change the set of placed files")

        for (path, rectOrdered) in mapOrdered {
            guard let rectShuffled = mapShuffled[path] else {
                XCTFail("path \(path) missing under shuffled ordering")
                continue
            }
            rectsEqual(rectOrdered, rectShuffled)
        }
    }

    func testRegionsStable() {
        let files = fixtureFiles()
        let rect = fixtureRect()

        let ordered = TreemapLayout.compute(files: files, rect: rect)
        let reshuffled = TreemapLayout.compute(files: shuffled(files), rect: rect)

        let regionsOrdered = regionMap(ordered.regions)
        let regionsShuffled = regionMap(reshuffled.regions)

        XCTAssertEqual(regionsOrdered.count, regionsShuffled.count)
        XCTAssertEqual(Set(regionsOrdered.keys), ["src", "src/ui", "src/ui/widgets", "src/net", "lib", "lib/util", "tests", "docs", "docs/api"], "the exact set of directory regions the fixture yields")
        XCTAssertEqual(Set(regionsOrdered.keys), Set(regionsShuffled.keys),
                       "region set must be order-independent")

        for (path, rectOrdered) in regionsOrdered {
            guard let rectShuffled = regionsShuffled[path] else {
                XCTFail("region \(path) missing under shuffled ordering")
                continue
            }
            rectsEqual(rectOrdered, rectShuffled)
        }
    }
}
