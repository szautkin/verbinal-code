import XCTest
import simd
@testable import VerbinalCode

/// Coverage for AppModel behaviours not pinned elsewhere: the analysis-vs-overlay MEMO-INVALIDATION
/// contract (the per-edit-stall fix), the `slabZonesForBuild` placement/radius precedence, the exact
/// `autoFitRadius` formula, the `basesMode` gating of every `*ForBuild` surface, `plateCaptionsForBuild`'s
/// enabled-only rule, and the `collapsedBases` LOD wiring. Construction uses an isolated UserDefaults suite
/// (per ExcludeDirsTests) so each test is fully independent of the shared singleton / persisted prefs.
@MainActor
final class AppModelCoverageTests: XCTestCase {

    /// A fresh, isolated model seeded with a small multi-dir repo (so the clustering yields >1 base) and an
    /// empty overlay. `basesMode` defaults ON (the archipelago is the headline view). No async analysis runs
    /// (autoLoadOnInit defaults off under tests), so the seeded `functionsByFile`/`callEdges` are authoritative.
    private func makeModel(suite: String = "appmodel-cov") -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults(suite))
        m.repo = RepoModel(root: "/r", files: [
            FileEntry(path: "src/a.ts", loc: 100, bytes: 1000),
            FileEntry(path: "src/b.test.ts", loc: 40, bytes: 400),
            FileEntry(path: "src/c.test.ts", loc: 30, bytes: 300),
            FileEntry(path: "lib/x.ts", loc: 80, bytes: 800),
            FileEntry(path: "lib/y.ts", loc: 70, bytes: 700),
            FileEntry(path: "lib/util.ts", loc: 50, bytes: 500),
        ])
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        return m
    }

    // MARK: 1. memo-invalidation invariants (the per-edit-stall fix)

    /// An OVERLAY-only edit (createSlab) bumps `sceneVersion` and changes `effectivePartition`, but leaves
    /// `analysisVersion` and the whole `basePartition` (bases + baseByFile) IDENTICAL — i.e. the expensive
    /// analysis/clustering is NOT re-run. This is the contract behind the "graph re-analysed on every edit"
    /// stall fix; nothing else asserts the analysis stays put across an overlay edit.
    func testOverlayEditBumpsSceneVersionButNotAnalysis() {
        let m = makeModel()
        let baseBefore = m.basePartition                 // memoized on analysisVersion
        let basesBefore = baseBefore.bases
        let byFileBefore = baseBefore.baseByFile
        let effBefore = m.effectivePartition.keyByFile
        let av0 = m.analysisVersion, sv0 = m.sceneVersion

        let slab = m.createSlab(name: "Tests", rule: GroupRule(query: ".test."))   // overlay-only edit

        XCTAssertEqual(m.analysisVersion, av0, "createSlab must NOT bump analysisVersion")
        XCTAssertGreaterThan(m.sceneVersion, sv0, "createSlab bumps sceneVersion (the board rebuilds)")
        // The analysis memo is byte-identical: same bases, same file→base map.
        XCTAssertEqual(m.basePartition.bases, basesBefore, "bases unchanged by an overlay edit")
        XCTAssertEqual(m.basePartition.baseByFile, byFileBefore, "baseByFile unchanged by an overlay edit")
        // …yet the EFFECTIVE partition (memoized on sceneVersion) DID change: the slab now claims the tests.
        let effAfter = m.effectivePartition.keyByFile
        XCTAssertNotEqual(effAfter, effBefore, "effectivePartition reflects the new slab")
        XCTAssertEqual(effAfter["src/b.test.ts"], slab)
        XCTAssertEqual(effAfter["src/c.test.ts"], slab)
        // The unclaimed files keep EXACTLY their auto-base (hybrid leftover).
        XCTAssertEqual(effAfter["src/a.ts"], byFileBefore["src/a.ts"])
        XCTAssertEqual(effAfter["lib/util.ts"], byFileBefore["lib/util.ts"])
    }

    /// More overlay-only edits (setSlabColor / setSlabRadius / moveFilesToIsland) each bump sceneVersion and
    /// leave analysisVersion + basePartition.bases untouched. Locks that the *family* of overlay verbs is
    /// analysis-inert, not just createSlab.
    func testFurtherOverlayEditsLeaveAnalysisUntouched() {
        let m = makeModel()
        let slab = m.createSlab(name: "Tests", rule: GroupRule(query: ".test."))
        let basesAnchor = m.basePartition.bases
        let av = m.analysisVersion

        var sv = m.sceneVersion
        m.setSlabColor(slab, "#3366cc")           // proxy nil in tests → falls through to a sceneVersion bump
        XCTAssertGreaterThan(m.sceneVersion, sv); XCTAssertEqual(m.analysisVersion, av)
        sv = m.sceneVersion

        m.setSlabRadius(slab, 9)                   // mutateSlab → overlayChanged → sceneVersion
        XCTAssertGreaterThan(m.sceneVersion, sv); XCTAssertEqual(m.analysisVersion, av)
        sv = m.sceneVersion

        m.moveFilesToIsland(slab, ["file:lib/util.ts"])   // assignToSlab (manual member) → overlay edit
        XCTAssertGreaterThan(m.sceneVersion, sv); XCTAssertEqual(m.analysisVersion, av)
        XCTAssertEqual(m.effectivePartition.keyByFile["lib/util.ts"], slab, "the moved file lands on the slab")

        XCTAssertEqual(m.basePartition.bases, basesAnchor, "no overlay edit re-ran the clustering")
    }

    /// Conversely, an ANALYSIS change DOES bump `analysisVersion` and re-run the memos: reassigning `repo`
    /// changes the `codeGraph` node set + `basePartition`; `setDirExcluded` (which feeds `analysisRepo`) does
    /// too. Demonstrates the OTHER side of the keying so the invariant test above isn't vacuous.
    func testAnalysisChangeBumpsAnalysisVersionAndRebuildsGraph() {
        let m = makeModel()
        let av0 = m.analysisVersion
        let nodesBefore = Set(m.codeGraph.nodes.keys)
        XCTAssertTrue(nodesBefore.contains("file:lib/util.ts"))
        XCTAssertEqual(m.basePartition.baseByFile.count, 6, "all six seeded files are clustered")

        // (a) Reassign the repo (drop lib/util.ts) → analysisVersion bumps, the node set shrinks.
        m.repo = RepoModel(root: "/r", files: [
            FileEntry(path: "src/a.ts", loc: 100, bytes: 1000),
            FileEntry(path: "src/b.test.ts", loc: 40, bytes: 400),
        ])
        XCTAssertGreaterThan(m.analysisVersion, av0, "reassigning repo bumps analysisVersion")
        let nodesAfter = Set(m.codeGraph.nodes.keys)
        XCTAssertNotEqual(nodesAfter, nodesBefore, "the codeGraph node set changes when repo changes")
        XCTAssertFalse(nodesAfter.contains("file:lib/util.ts"), "dropped file is gone from the graph")
        XCTAssertTrue(nodesAfter.contains("file:src/a.ts"))
        XCTAssertEqual(m.basePartition.baseByFile.count, 2, "basePartition re-clusters to the 2 remaining files")

        // (b) setDirExcluded feeds analysisRepo → another analysisVersion bump + a smaller graph.
        let av1 = m.analysisVersion
        m.setDirExcluded("src", true)
        XCTAssertGreaterThan(m.analysisVersion, av1, "setDirExcluded bumps analysisVersion")
        XCTAssertNil(m.codeGraph.node("file:src/a.ts"), "an excluded dir's files leave the graph")
        XCTAssertTrue(m.basePartition.baseByFile.isEmpty, "no files left to cluster")
    }

    // MARK: 2. slabZonesForBuild — placement + radius precedence

    /// An UNPLACED slab (no centerX/centerZ — the case when no render proxy seeds a centre) falls on a
    /// DETERMINISTIC golden-angle ring at radius `boardSize * 0.85`, by its order index. Same across calls,
    /// and two distinct unplaced slabs do NOT coincide. SlabZoneTests covers the explicit-centre + default-
    /// radius cases but not the unplaced ring placement.
    func testUnplacedSlabFallsOnDeterministicGoldenRing() {
        let m = makeModel()
        let s0 = m.createSlab(name: "Z0")    // order 0
        let s1 = m.createSlab(name: "Z1")    // order 1
        XCTAssertNil(m.overlay.slabs.first { $0.id == s0 }?.centerX, "no proxy in tests → unplaced")

        let ring = Glossary.boardSize * 0.85
        let golden: Float = 2.399963267
        let z0 = m.slabZonesForBuild[s0]
        let z1 = m.slabZonesForBuild[s1]
        // index 0 → angle 0 → (cos0, sin0) * ring = (ring, 0)
        XCTAssertEqual(z0?.center.x ?? -999, cos(0 * golden) * ring, accuracy: 0.001)
        XCTAssertEqual(z0?.center.y ?? -999, sin(0 * golden) * ring, accuracy: 0.001)
        // index 1 → angle = golden
        XCTAssertEqual(z1?.center.x ?? -999, cos(1 * golden) * ring, accuracy: 0.001)
        XCTAssertEqual(z1?.center.y ?? -999, sin(1 * golden) * ring, accuracy: 0.001)
        XCTAssertNotEqual(z0?.center, z1?.center, "distinct unplaced slabs don't stack on the same spot")

        // Deterministic across calls (the zone is a pure function of order + the unchanged overlay).
        XCTAssertEqual(m.slabZonesForBuild[s0]?.center, z0?.center)
        XCTAssertEqual(m.slabZonesForBuild[s1]?.center, z1?.center)
    }

    /// Radius precedence in `slabZonesForBuild`: liveSlabRadius (edge-drag) > explicit `radius` (user resized)
    /// > autoFit-to-file-count. Verified by layering each higher-priority source on and watching the chosen
    /// radius switch. Not covered elsewhere (SlabZoneTests checks only explicit + empty-default).
    func testSlabZoneRadiusPrecedence() {
        let m = makeModel()
        // A rule slab that claims the two .test files → autoFit for n=2.
        let s = m.createSlab(name: "Tests", rule: GroupRule(query: ".test."))
        XCTAssertEqual(m.effectivePartition.slabFileCount[s], 2, "claims both test files")
        let autoFit = AppModel.autoFitRadius(forFileCount: 2)
        XCTAssertEqual(m.slabZonesForBuild[s]?.radius ?? -999, autoFit, accuracy: 0.001,
                       "no explicit/live radius → auto-fit to the file count")

        // Explicit radius wins over auto-fit.
        m.setSlabRadius(s, 13)
        XCTAssertEqual(m.slabZonesForBuild[s]?.radius ?? -999, 13, accuracy: 0.001,
                       "explicit radius overrides auto-fit")

        // Live edge-drag radius wins over the explicit radius (note setLiveSlabRadius clamps to >= 1).
        m.setLiveSlabRadius(s, 21)
        XCTAssertEqual(m.slabZonesForBuild[s]?.radius ?? -999, 21, accuracy: 0.001,
                       "live edge-drag radius overrides the explicit radius")
    }

    // MARK: 3. autoFitRadius — exact formula

    /// `autoFitRadius(forFileCount:)` exact numbers: n=0 → defaultSlabRadius (4.0); the floor holds for small
    /// n; a large n → sqrt(n)*1.2. One source for this formula; nothing else asserts it.
    func testAutoFitRadiusFormula() {
        XCTAssertEqual(AppModel.defaultSlabRadius, 4.0, accuracy: 0.0001)
        XCTAssertEqual(AppModel.autoFitRadius(forFileCount: 0), 4.0, accuracy: 0.0001, "empty → default")
        // sqrt(4)*1.2 = 2.4 < 4 → clamped UP to the default floor.
        XCTAssertEqual(AppModel.autoFitRadius(forFileCount: 4), 4.0, accuracy: 0.0001, "floored at the default")
        // sqrt(100)*1.2 = 12.0 > 4 → the formula wins.
        XCTAssertEqual(AppModel.autoFitRadius(forFileCount: 100), 12.0, accuracy: 0.0001)
        // sqrt(400)*1.2 = 24.0
        XCTAssertEqual(AppModel.autoFitRadius(forFileCount: 400), 24.0, accuracy: 0.0001)
        // Negative is clamped to 0 inside sqrt → default.
        XCTAssertEqual(AppModel.autoFitRadius(forFileCount: -5), 4.0, accuracy: 0.0001)
    }

    // MARK: 4. basesMode gating — every *ForBuild surface

    /// Every bases-build surface (`baseKeyByFile`, `baseLinksForBuild`, `slabColorsForBuild`,
    /// `collapsedBasesForBuild`, `slabZonesForBuild`, `plateCaptionsForBuild`) is EMPTY when `!basesMode`
    /// and POPULATED when `basesMode`. Asserts BOTH states off the same seeded model. No existing test
    /// pins the off-state gate.
    func testBasesModeGatesAllBuildSurfaces() {
        let m = makeModel()
        // Arrange content that would populate every surface IF bases mode were on.
        let slab = m.createSlab(name: "Tests", rule: GroupRule(query: ".test."), colorHex: "#aabbcc")
        // A collapsed base (pick any real base id) so collapsedBasesForBuild has something to gate.
        let someBase = m.basePartition.bases.first!.id
        m.setBaseCollapsed(someBase, true)

        // ON (default): every surface is populated.
        XCTAssertTrue(m.basesMode)
        XCTAssertFalse(m.baseKeyByFile.isEmpty, "file→key populated in bases mode")
        XCTAssertEqual(m.baseKeyByFile["src/b.test.ts"], slab)
        XCTAssertEqual(m.baseLinksForBuild.count, m.effectivePartition.links.count)
        XCTAssertFalse(m.slabColorsForBuild.isEmpty, "slab tints present in bases mode")
        XCTAssertEqual(m.collapsedBasesForBuild, [someBase])
        XCTAssertNotNil(m.slabZonesForBuild[slab], "the slab renders a zone")
        XCTAssertEqual(m.plateCaptionsForBuild[slab], "Tests")

        // OFF: every surface collapses to empty (these layouts are inert outside bases mode).
        m.setBasesMode(false)
        XCTAssertTrue(m.baseKeyByFile.isEmpty, "file→key empty when bases mode is off")
        XCTAssertTrue(m.baseLinksForBuild.isEmpty)
        XCTAssertTrue(m.slabColorsForBuild.isEmpty)
        XCTAssertTrue(m.collapsedBasesForBuild.isEmpty)
        XCTAssertTrue(m.slabZonesForBuild.isEmpty)
        XCTAssertTrue(m.plateCaptionsForBuild.isEmpty)

        // …and turning it back on restores them (the underlying state was retained, only gated).
        m.setBasesMode(true)
        XCTAssertEqual(m.baseKeyByFile["src/b.test.ts"], slab)
        XCTAssertEqual(m.collapsedBasesForBuild, [someBase])
        XCTAssertEqual(m.plateCaptionsForBuild[slab], "Tests")
    }

    // MARK: 5. plateCaptionsForBuild — enabled slabs only

    /// `plateCaptionsForBuild` maps ONLY enabled user-slabs to their `name`; a disabled slab drops out, and
    /// auto-bases never get a caption (so a captioned island reads as "one of mine"). Distinct from the gating
    /// test: this isolates the enabled-only + auto-base-absent rule.
    func testPlateCaptionsOnlyEnabledSlabs() {
        let m = makeModel()
        let alpha = m.createSlab(name: "Alpha", rule: GroupRule(query: ".test."))
        let beta = m.createSlab(name: "Beta", members: ["file:lib/util.ts"])

        var caps = m.plateCaptionsForBuild
        XCTAssertEqual(caps[alpha], "Alpha")
        XCTAssertEqual(caps[beta], "Beta")
        XCTAssertEqual(caps.count, 2, "exactly the two user slabs — no auto-base captions")
        // No auto-base id appears as a caption key.
        for b in m.basePartition.bases { XCTAssertNil(caps[b.id], "auto-base \(b.id) stays uncaptioned") }

        // Disabling a slab removes its caption; the enabled one stays.
        m.setSlabEnabled(beta, false)
        caps = m.plateCaptionsForBuild
        XCTAssertEqual(caps[alpha], "Alpha")
        XCTAssertNil(caps[beta], "a disabled slab is not captioned")
        XCTAssertEqual(caps.count, 1)
    }

    // MARK: 6. setBaseCollapsed / collapseAllBases — membership + sceneVersion

    /// `setBaseCollapsed` toggles a single base's membership in `collapsedBases` and bumps sceneVersion each
    /// time; `collapseAllBases(true)` collapses EXACTLY the current base id set, and `(false)` clears it.
    /// Grabbing a plate for a drag-move must NOT bump sceneVersion — a rebuild mid-drag replaces the geometry
    /// the live preview is transforming and the slab "snaps back" (the reported bug). A NORMAL activePlateModule
    /// change still rebuilds (the focus visual). Locks the snap-back fix.
    func testGrabForMoveDoesNotRebuildButNormalSetDoes() {
        let m = makeModel()
        let slab = m.createSlab(name: "S")
        m.activePlateModule = nil
        let sv = m.sceneVersion
        m.grabActivePlateForMove(slab)
        XCTAssertEqual(m.activePlateModule, slab, "the slab becomes the active plate")
        XCTAssertEqual(m.sceneVersion, sv, "grab-for-move must NOT bump sceneVersion (no mid-drag rebuild → no snap-back)")
        m.activePlateModule = nil                       // a normal change DOES rebuild the focus visual
        XCTAssertEqual(m.sceneVersion, sv + 1, "a normal activePlateModule change bumps sceneVersion by exactly one")
    }

    /// Escape's `clearAllInteraction` resets selection + the active plate + every tool mode in one shot.
    func testClearAllInteractionResetsEverything() {
        let m = makeModel()
        let slab = m.createSlab(name: "S")
        m.selection = [NodeID.of(.file("src/a.ts"))]; m.activePlateModule = slab
        m.moveMode = true; m.rotateMode = true; m.resizeMode = true
        m.clearAllInteraction()
        XCTAssertTrue(m.selection.isEmpty); XCTAssertNil(m.activePlateModule)
        XCTAssertNil(m.selectedFunction); XCTAssertNil(m.selectedPath); XCTAssertNil(m.selectedFocusID)
        XCTAssertFalse(m.moveMode); XCTAssertFalse(m.rotateMode); XCTAssertFalse(m.resizeMode)
    }

    func testCollapsedBasesMembershipAndSceneBump() {
        let m = makeModel()
        let ids = m.basePartition.bases.map { $0.id }
        XCTAssertGreaterThan(ids.count, 1, "seed yields more than one base so 'all' is meaningful")
        let first = ids[0]

        XCTAssertTrue(m.collapsedBases.isEmpty, "nothing collapsed initially")
        var sv = m.sceneVersion
        m.setBaseCollapsed(first, true)
        XCTAssertEqual(m.collapsedBases, [first], "exactly the one base is collapsed")
        XCTAssertEqual(m.sceneVersion, sv + 1, "collapsing bumps sceneVersion by exactly one")

        sv = m.sceneVersion
        m.setBaseCollapsed(first, false)
        XCTAssertTrue(m.collapsedBases.isEmpty, "un-collapsing removes it")
        XCTAssertEqual(m.sceneVersion, sv + 1, "un-collapsing bumps sceneVersion by exactly one")

        sv = m.sceneVersion
        m.collapseAllBases(true)
        XCTAssertEqual(m.collapsedBases, Set(ids), "collapse-all = every current base id")
        XCTAssertEqual(m.sceneVersion, sv + 1, "collapse-all bumps sceneVersion by exactly one")

        sv = m.sceneVersion
        m.collapseAllBases(false)
        XCTAssertTrue(m.collapsedBases.isEmpty, "collapse-all(false) clears the set")
        XCTAssertEqual(m.sceneVersion, sv + 1, "collapse-all(false) bumps sceneVersion by exactly one")
    }

    // MARK: 8. dropped-folder open (the Finder-drag path)

    /// NEW walk-mode contract: dropping an EMPTY folder explains itself (headless-safe info flash,
    /// never a modal) and leaves the open repo untouched — it must never tear down the session.
    /// (A folder WITH readable code now opens in walk mode — GitlessModeTests pins that side.)
    func testOpenDroppedFolderExplainsEmptyFolder() throws {
        let m = makeModel()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("not-a-repo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        m.openDroppedFolder(tmp)
        let deadline = Date().addingTimeInterval(5)   // async load → main-actor finish
        while m.mcpInfo == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(m.mcpInfo?.contains("Couldn’t open that folder") ?? false,
                      "the drop explains why nothing opened (got: \(m.mcpInfo ?? "nil"))")
        XCTAssertEqual(m.repo?.root, "/r", "the open repo is untouched")
    }
}
