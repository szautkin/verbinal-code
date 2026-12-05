import XCTest
@testable import VerbinalCode
import TestSupport

/// CF-01: a temporary view. Inside it everything works as usual, nothing is written to disk, and Exit puts back
/// exactly what was there — Keep saves what the person sees. (QA, Part 3: explaining a feature rebuilt the
/// person's saved layout for good.)
@MainActor
final class ViewLensTests: XCTestCase {
    private var storeRoot: URL!, repoRoot: URL!

    override func setUp() async throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("verbinal-lens-\(UUID().uuidString)")
        storeRoot = base.appendingPathComponent("store"); repoRoot = base.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repoRoot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
    }

    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("lens"), projectStore: ProjectStore(store: FileMetaRepoStore(root: storeRoot)),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: repoRoot.path, name: "lens")
        m.repo = RepoModel(root: repoRoot.path, files: [FileEntry(path: "a/x.swift", loc: 40, bytes: 400),
                                                        FileEntry(path: "b/y.swift", loc: 40, bytes: 400)])
        return m
    }

    func testExitPutsEverythingBackAndNothingWasWritten() {
        let m = model()
        var mine = BoardLegend.default; mine.functionKindStyles[.pure] = PrimitiveStyle(color: SIMD3(0.1, 0.2, 0.3))
        m.legend = mine; m.projectStore.saveLegend(mine)
        let before = (m.overlay, m.legend, m.showLinks)
        XCTAssertTrue(m.beginLens(title: "How rendering works"))
        XCTAssertFalse(m.beginLens(title: "again"), "a lens never nests")

        _ = m.createSlab(name: "Render", rule: GroupRule(kind: nil, query: nil, under: "a", importsModule: nil), colorHex: "#3B82F6")
        m.setFunctionKindStyle(.pure, PrimitiveStyle(color: SIMD3(1, 0, 0)))
        m.showLinks = false
        XCTAssertEqual(m.overlay.slabs.count, 1, "inside the lens the change is real")
        XCTAssertEqual(m.projectStore.loadLegend(legacy: ephemeralDefaults("lens-l")), mine, "…but nothing reached the disk")

        XCTAssertTrue(m.endLens(keep: false))
        XCTAssertEqual(m.overlay, before.0); XCTAssertEqual(m.legend, before.1); XCTAssertEqual(m.showLinks, before.2)
        XCTAssertNil(m.lens)
        XCTAssertFalse(m.projectStore.holdingWrites, "saving resumes")
        XCTAssertTrue(m.projectStore.loadOverlay(legacy: ephemeralDefaults("lens-o"))?.slabs.isEmpty ?? true)
    }

    // X-2: a walk-through may hide a tier with set_tier_visibility in lens.changes; Exit gives it back.
    func testExitPutsTheTiersBack() {
        let m = model()
        XCTAssertEqual(m.visibleTiers, Set(Tier.allCases))
        m.beginLens(title: "Without the underground")
        XCTAssertFalse(ToolOutcome.isFailure(AppActions(model: m).setTierVisibility("underground", false)))
        XCTAssertFalse(m.visibleTiers.contains(.underground))
        m.endLens(keep: false)
        XCTAssertEqual(m.visibleTiers, Set(Tier.allCases), "Exit: all three tiers again")
        m.setTierVisible(.sky, false)
        m.beginLens(title: "Keeps what was off")
        m.setTierVisible(.sky, true)
        m.endLens(keep: false)
        XCTAssertFalse(m.visibleTiers.contains(.sky), "Exit restores the person's own choice, not 'everything on'")
    }

    // QA4-01: Exit left a step's two highlights selected — and its island in focus, the others dimmed.
    func testExitPutsBackWhatWasSelectedAndInFocus() {
        let m = model()
        m.setBasesMode(true)
        let island = m.islandKeys.first!
        m.selection = []; m.activePlateModule = nil
        m.beginLens(title: "A walk-through")
        m.selection = ["file:a/x.swift", "file:b/y.swift"]
        m.activePlateModule = island
        m.endLens(keep: false)
        XCTAssertTrue(m.selection.isEmpty, "nothing selected, as before")
        XCTAssertNil(m.activePlateModule, "no island in focus, nothing dimmed")
        // …and what the person had selected before is theirs again.
        m.selection = ["file:a/x.swift"]
        m.beginLens(title: "Another")
        m.selection = ["file:b/y.swift"]
        m.endLens(keep: false)
        XCTAssertEqual(m.selection, ["file:a/x.swift"])
        // Keep keeps what is on the board.
        m.beginLens(title: "Kept")
        m.selection = ["file:b/y.swift"]
        m.endLens(keep: true)
        XCTAssertEqual(m.selection, ["file:b/y.swift"])
    }

    func testKeepSavesWhatThePersonSees() {
        let m = model()
        m.beginLens(title: "Keep me")
        let id = m.createSlab(name: "Parsers", colorHex: "#F59E0B")
        XCTAssertTrue(m.endLens(keep: true))
        XCTAssertTrue(m.overlay.slabs.contains { $0.id == id })
        XCTAssertTrue(m.projectStore.loadOverlay(legacy: ephemeralDefaults("lens-k"))?.slabs.contains { $0.id == id } ?? false,
                      "Keep writes it as the person's own")
    }
}
