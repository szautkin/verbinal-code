import XCTest
import simd
@testable import VerbinalCode

/// The legend-editor domain logic that used to live inside LegendPanel / ShapeEditPopover @ViewBuilder
/// closures — now on AppModel / BoardLegend so it's testable. The resolver-precedence behaviour stays
/// covered by BoardLegendTests; this pins the seed constants + the lifted helpers.
final class LegendLogicTests: XCTestCase {

    @MainActor
    func testTopDirsSortedUniqueAndEmptyWhenNoRepo() {
        let m = AppModel.shared
        let saved = m.repo
        defer { m.repo = saved }

        m.repo = nil
        XCTAssertEqual(m.topDirs, [], "no repo → no module-promotable dirs")

        m.repo = RepoModel(root: "/tmp/x", files: [
            FileEntry(path: "src/b.swift", loc: 1, bytes: 1),
            FileEntry(path: "src/a.swift", loc: 1, bytes: 1),   // same top dir → deduped
            FileEntry(path: "app/main.swift", loc: 1, bytes: 1),
            FileEntry(path: "README.md", loc: 1, bytes: 1),     // no "/" → not a top dir
        ])
        XCTAssertEqual(m.topDirs, ["app", "src"], "sorted, unique, first path component only; root-level files excluded")
    }

    func testEnabledCategoryStyleCarriesBuiltinMaterialAndNeutralHeight() {
        for c in PrimitiveCategory.allCases {
            let s = BoardLegend.enabledCategoryStyle(c)
            let mat: (roughness: Float, metalness: Float)
            switch c {
            case .function: mat = (0.38, 0.0)
            case .file:     mat = (0.45, 0.0)
            case .module:   mat = (0.60, 0.0)
            case .package:  mat = (0.5, 0.28)
            }
            XCTAssertEqual(s.roughness, mat.roughness, "\(c) roughness = built-in")
            XCTAssertEqual(s.metalness, mat.metalness, "\(c) metalness = built-in")
            XCTAssertEqual(s.heightScale, 1, "\(c) starts at neutral height")
            XCTAssertNil(s.shape, "\(c) shape still inherits")
            XCTAssertNil(s.color, "\(c) colour still inherits")
        }
    }

    func testAssignableRolesAreEveryConstructButPlain() {
        XCTAssertFalse(Construct.assignableRoles.contains(.plain), "plain is the unclassified default box, not a stylable role")
        XCTAssertEqual(Construct.assignableRoles, Construct.allCases.filter { $0 != .plain },
                       "assignableRoles = every case except plain, in allCases order")
        XCTAssertEqual(Construct.assignableRoles.count, Construct.allCases.count - 1)
    }

    func testSeedColorConstants() {
        XCTAssertEqual(BoardLegend.categorySeedColor,    SIMD3<Float>(0.55, 0.6, 0.7))
        XCTAssertEqual(BoardLegend.instanceSeedColor,    SIMD3<Float>(0.6, 0.6, 0.72))
        XCTAssertEqual(BoardLegend.subRowSeedColor,      SIMD3<Float>(0.6, 0.62, 0.7))
        XCTAssertEqual(BoardLegend.subRowSwatchFallback, SIMD3<Float>(0.5, 0.5, 0.55))
    }

    @MainActor
    func testSetCategoryColorEnabledTogglesColorPreservingOtherFields() {
        let m = AppModel.shared
        let saved = m.legend
        defer { m.legend = saved }

        m.legend = .default
        m.setCategoryStyle(.file, PrimitiveStyle(roughness: 0.3, metalness: 0.1, heightScale: 1.5))
        m.setCategoryColorEnabled(.file, true)
        XCTAssertEqual(m.legend.categories[.file]?.color, BoardLegend.categorySeedColor)
        XCTAssertEqual(m.legend.categories[.file]?.roughness, 0.3, "other fields preserved when colour toggles on")
        XCTAssertEqual(m.legend.categories[.file]?.heightScale, 1.5)

        m.setCategoryColorEnabled(.file, false)
        XCTAssertNil(m.legend.categories[.file]?.color, "colour cleared back to inherit")
        XCTAssertEqual(m.legend.categories[.file]?.roughness, 0.3, "other fields still preserved when colour toggles off")
    }
}
