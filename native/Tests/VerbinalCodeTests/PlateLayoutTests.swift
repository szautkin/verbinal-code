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
        let actions = AppActions(model: m)
        let savedRepo = m.repo, savedPlates = m.platesEnabled, savedOverlay = m.overlay, savedBases = m.basesMode
        defer { m.repo = savedRepo; m.setPlatesEnabled(savedPlates); m.overlay = savedOverlay; m.setBasesMode(savedBases) }
        m.overlay = SceneOverlay()
        m.repo = repo()
        m.setBasesMode(false)   // this exercises the single-board ↔ plates toggle; bases (now the singleton DEFAULT) would otherwise keep offsets on

        m.setPlatesEnabled(false)
        XCTAssertTrue(m.memberFileOffsets().isEmpty, "off → no offsets (single board)")
        XCTAssertTrue(actions.setPlates(true).contains("plates on"))
        XCTAssertTrue(m.platesEnabled)
        XCTAssertEqual(m.memberFileOffsets().count, 4, "on → every file relocated into its plate")
        XCTAssertTrue(actions.setPlates(false).contains("plates off"))
        XCTAssertTrue(m.memberFileOffsets().isEmpty)
    }

    // MARK: Volatility Galaxy

    func testGalaxyPlacesCoreInnerAndEdgeOuter() throws {
        let r = RepoModel(root: "/r", files: [FileEntry(path: "core/Pure.swift", loc: 30, bytes: 300),
                                              FileEntry(path: "io/Net.swift", loc: 30, bytes: 300)])
        let fns: [String: [FunctionSymbol]] = [
            "core/Pure.swift": [FunctionSymbol(name: "calc", filePath: "core/Pure.swift", startLine: 1, endLine: 10,
                                               kind: .pure, isAsync: false, isExported: false)],
            "io/Net.swift": [FunctionSymbol(name: "fetch", filePath: "io/Net.swift", startLine: 1, endLine: 10,
                                            kind: .impure, isAsync: false, isExported: false)]]
        let refs = [ExternalRef(functionID: "io/Net.swift#fetch#0", channel: .network, outbound: true)]
        let offs = try XCTUnwrap(AppModel.galaxyFileOffsets(repo: r, functionsByFile: fns, externalRefs: refs))
        XCTAssertEqual(Set(offs.keys), Set(r.files.map(\.path)))
        let global = AppModel.treemapCenters(repo: r)
        func radius(_ p: String) -> Float { simd_length((global[p] ?? .zero) + (offs[p] ?? .zero)) }
        XCTAssertLessThan(radius("core/Pure.swift"), radius("io/Net.swift"),
                          "the pure core module sits inner; the I/O module on an outer ring")
    }

    @MainActor
    func testMCPGalaxyToggleWinsOverPlates() throws {
        let m = AppModel.shared
        let actions = AppActions(model: m)
        let saved = (m.repo, m.galaxyMode, m.platesEnabled, m.functionsByFile, m.externalRefs, m.overlay)
        defer { m.repo = saved.0; m.setGalaxyMode(saved.1); m.setPlatesEnabled(saved.2)
                m.functionsByFile = saved.3; m.externalRefs = saved.4; m.overlay = saved.5 }
        m.overlay = SceneOverlay(); m.functionsByFile = [:]; m.externalRefs = []
        m.repo = RepoModel(root: "/r", files: [FileEntry(path: "a/x.swift", loc: 10, bytes: 100),
                                               FileEntry(path: "b/y.swift", loc: 10, bytes: 100)])
        m.setPlatesEnabled(true)   // both modes on → galaxy must WIN
        let gal = try XCTUnwrap(AppModel.galaxyFileOffsets(repo: m.repo, functionsByFile: [:], externalRefs: []))
        XCTAssertTrue(actions.setGalaxy(true).contains("galaxy on"))
        XCTAssertTrue(m.galaxyMode)
        XCTAssertEqual(m.memberFileOffsets(), gal, "galaxy layout wins over plates when both are on")
        XCTAssertTrue(actions.setGalaxy(false).contains("off"))
    }
}
