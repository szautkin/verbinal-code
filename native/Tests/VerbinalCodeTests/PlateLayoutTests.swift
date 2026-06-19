import XCTest
import simd
@testable import VerbinalCode

/// Multiple plates: per-module spatial separation carried by the offsets seam. Deterministic, separates
/// modules into distinct regions, and is a no-op for a single module — all without touching the renderer.
final class PlateLayoutTests: XCTestCase {

    private func repo() -> RepoModel {
        RepoModel(root: "/r", files: [
            FileEntry(path: "alpha/a.swift", loc: 50, bytes: 500),
            FileEntry(path: "alpha/b.swift", loc: 40, bytes: 400),
            FileEntry(path: "beta/c.swift", loc: 60, bytes: 600),
            FileEntry(path: "beta/d.swift", loc: 30, bytes: 300),
        ])
    }

    func testSingleModuleHasNoPlates() {
        let r = RepoModel(root: "/r", files: [FileEntry(path: "only/a.swift", loc: 10, bytes: 100),
                                              FileEntry(path: "only/b.swift", loc: 5, bytes: 50)])
        XCTAssertNil(AppModel.plateFileOffsets(repo: r), "one module → nothing to separate")
        XCTAssertNil(AppModel.plateFileOffsets(repo: RepoModel(root: "/r", files: [])))
    }

    func testEveryFileGetsAnOffsetAndModulesSeparate() {
        let r = repo()
        let offs = try! XCTUnwrap(AppModel.plateFileOffsets(repo: r))
        XCTAssertEqual(Set(offs.keys), Set(r.files.map(\.path)), "every file is placed")
        let global = AppModel.treemapCenters(repo: r)
        func finalPos(_ p: String) -> SIMD2<Float> { (global[p] ?? .zero) + (offs[p] ?? .zero) }
        let alpha = (finalPos("alpha/a.swift") + finalPos("alpha/b.swift")) / 2
        let beta = (finalPos("beta/c.swift") + finalPos("beta/d.swift")) / 2
        XCTAssertGreaterThan(simd_length(alpha - beta), Glossary.boardSize * 0.5,
                             "the two module plates are spatially separated")
    }

    func testDeterministic() {
        let r = repo()
        let a = AppModel.plateFileOffsets(repo: r), b = AppModel.plateFileOffsets(repo: r)
        XCTAssertEqual(a?.keys.sorted(), b?.keys.sorted())
        for k in (a ?? [:]).keys { XCTAssertEqual(a?[k], b?[k], "\(k) places deterministically") }
    }

    @MainActor
    func testToggleDrivesMemberOffsetsAndMCP() {
        let m = AppModel.shared
        let savedRepo = m.repo, savedPlates = m.platesEnabled, savedOverlay = m.overlay
        defer { m.repo = savedRepo; m.setPlatesEnabled(savedPlates); m.overlay = savedOverlay }
        m.overlay = SceneOverlay()
        m.repo = repo()

        m.setPlatesEnabled(false)
        XCTAssertTrue(m.memberFileOffsets().isEmpty, "off → no offsets (single board)")
        XCTAssertTrue(AppActions.setPlates(true).contains("plates on"))
        XCTAssertTrue(m.platesEnabled)
        XCTAssertEqual(m.memberFileOffsets().count, 4, "on → every file relocated into its plate")
        XCTAssertTrue(AppActions.setPlates(false).contains("plates off"))
        XCTAssertTrue(m.memberFileOffsets().isEmpty)
    }
}
