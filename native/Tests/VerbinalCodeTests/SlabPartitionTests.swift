import XCTest
@testable import VerbinalCode

/// User slabs override the auto-base placement for the files they claim (by rule or by hand), with manual
/// assignment winning over rules, first-enabled-slab-by-order winning ties, and everything unmatched keeping
/// its auto-base (the HYBRID leftover). Exercises `AppModel.effectivePartition`.
@MainActor
final class SlabPartitionTests: XCTestCase {
    private func withModel(_ body: (AppModel) -> Void) {
        let m = AppModel.shared
        let savedRepo = m.repo, savedOverlay = m.overlay, savedBases = m.basesMode
        defer { m.repo = savedRepo; m.overlay = savedOverlay; m.setBasesMode(savedBases); m.sceneVersion += 1 }
        m.overlay = .default
        m.repo = RepoModel(root: "/r", files: [
            FileEntry(path: "src/a.ts", loc: 100, bytes: 1000),
            FileEntry(path: "src/b.test.ts", loc: 40, bytes: 400),
            FileEntry(path: "src/c.test.ts", loc: 30, bytes: 300),
            FileEntry(path: "src/hooks/useX.ts", loc: 80, bytes: 800),
            FileEntry(path: "src/hooks/useY.ts", loc: 70, bytes: 700),
            FileEntry(path: "src/util.ts", loc: 50, bytes: 500),
        ])
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.sceneVersion += 1
        body(m)
    }

    func testRuleClaimsAndHybridLeftover() { withModel { m in
        let tests = m.createSlab(name: "Tests", rule: GroupRule(query: ".test."), colorHex: "#e8c34a")
        let eff = m.effectivePartition
        XCTAssertEqual(eff.keyByFile["src/b.test.ts"], tests)
        XCTAssertEqual(eff.keyByFile["src/c.test.ts"], tests)
        XCTAssertEqual(eff.slabFileCount[tests], 2)
        XCTAssertEqual(eff.slabColors[tests]?.x ?? -1, Float(0xe8) / 255, accuracy: 0.02, "honors the #RRGGBB tint")
        // unmatched files keep their auto-base — HYBRID, not pulled onto the slab
        XCTAssertEqual(eff.keyByFile["src/util.ts"], m.basePartition.baseByFile["src/util.ts"])
        XCTAssertTrue(m.basesMode, "creating a slab turns the archipelago layout on")
    } }

    func testManualWinsThenDeleteReturns() { withModel { m in
        let hooks = m.createSlab(name: "Hooks", rule: GroupRule(under: "src/hooks"))
        let tests = m.createSlab(name: "Tests", rule: GroupRule(query: ".test."))
        m.assignToSlab(tests, ["file:src/hooks/useX.ts"])      // hand-place a hooks file onto Tests
        var eff = m.effectivePartition
        XCTAssertEqual(eff.keyByFile["src/hooks/useX.ts"], tests, "manual placement wins over the Hooks rule")
        XCTAssertEqual(eff.keyByFile["src/hooks/useY.ts"], hooks, "the other hook stays on Hooks by rule")
        m.deleteSlab(tests)                                    // its files return to the next claim / auto-base
        eff = m.effectivePartition
        XCTAssertEqual(eff.keyByFile["src/hooks/useX.ts"], hooks, "useX returns to the Hooks rule once Tests is gone")
        XCTAssertEqual(eff.keyByFile["src/b.test.ts"], m.basePartition.baseByFile["src/b.test.ts"], "test files return to auto-base")
    } }

    func testMoveSelectionBetweenSlabs() { withModel { m in
        let tests = m.createSlab(name: "Tests", rule: GroupRule(query: ".test."))
        let custom = m.createSlab(name: "Custom")
        // Select a rule-claimed file + a loose file, then move BOTH onto the custom slab.
        m.selection = ["file:src/b.test.ts", "file:src/util.ts"]
        XCTAssertEqual(m.selectionFileIDs(), ["file:src/b.test.ts", "file:src/util.ts"])
        XCTAssertEqual(m.assignSelectionToSlab(custom), 2)
        let eff = m.effectivePartition
        XCTAssertEqual(eff.keyByFile["src/b.test.ts"], custom, "manual move wins over the Tests rule (moved between slabs)")
        XCTAssertEqual(eff.keyByFile["src/util.ts"], custom)
        XCTAssertNotEqual(eff.keyByFile["src/c.test.ts"], custom, "an UNselected test file stays on Tests")
        XCTAssertEqual(eff.keyByFile["src/c.test.ts"], tests)
    } }

    func testDeterministic() { withModel { m in
        _ = m.createSlab(name: "Tests", rule: GroupRule(query: ".test."))
        let a = m.effectivePartition
        m.sceneVersion += 1
        XCTAssertEqual(a, m.effectivePartition)
    } }

    /// Any island can be styled — a DEFAULT base takes a colour, a rename (its display NAME, sprayed big
    /// on the floor), and a CAPTION (the smaller line UNDER the name); a slab routes name/colour to its own
    /// fields but takes the same caption. All feed the build; empty clears back to automatic.
    func testIslandStyleForDefaultBasesAndSlabs() { withModel { m in
        m.setBasesMode(true)
        let base = m.basePartition.bases[0].id
        m.setIslandColor(base, "#FF0000")
        m.setIslandName(base, "CORE")
        m.setIslandCaption(base, "the beating heart")
        XCTAssertEqual(m.slabColorsForBuild[base]?.x ?? 0, 1.0, accuracy: 0.02, "the base tint override feeds the build")
        XCTAssertEqual(m.plateCaptionsForBuild[base], "CORE", "the RENAME is the big floor spray")
        XCTAssertEqual(m.plateSubcaptionsForBuild[base], "the beating heart", "the caption is the line under it")
        XCTAssertEqual(m.islandDisplayName(base), "CORE", "…and the display name everywhere")

        let slab = m.createSlab(name: "Mine")
        m.setIslandColor(slab, "#00FF00")           // slab key routes to the slab's own colour
        m.setIslandName(slab, "Renamed")            // …and name = its own name field
        m.setIslandCaption(slab, "hand-picked")     // caption works for slabs too
        XCTAssertEqual(m.overlay.slabs.first { $0.id == slab }?.colorHex, "#00FF00")
        XCTAssertEqual(m.overlay.slabs.first { $0.id == slab }?.name, "Renamed")
        XCTAssertEqual(m.plateCaptionsForBuild[slab], "Renamed")
        XCTAssertEqual(m.plateSubcaptionsForBuild[slab], "hand-picked")

        m.setIslandColor(base, nil)                 // clear → back to the hashed district colour
        m.setIslandName(base, "")
        m.setIslandCaption(base, "")
        XCTAssertNil(m.overlay.baseColors[base])
        XCTAssertNil(m.plateCaptionsForBuild[base], "cleared rename leaves the island anonymous again")
        XCTAssertNil(m.plateSubcaptionsForBuild[base])
        XCTAssertEqual(m.islandDisplayName(base), m.basePartition.bases[0].name, "display name falls back to the directory")
    } }

    /// The Selection rows' "island · pin" badge: `fileIsland` names the island a file lives on and flags
    /// a user OVERRIDE (slab claim or base pin) vs its auto-cluster placement.
    func testFileIslandNameAndOverrideFlag() { withModel { m in
        m.setBasesMode(true)
        let auto = m.fileIsland("src/util.ts")
        XCTAssertEqual(auto?.key, m.basePartition.baseByFile["src/util.ts"])
        XCTAssertEqual(auto?.overridden, false, "auto-cluster placement is not an override")

        let tests = m.createSlab(name: "Tests", rule: GroupRule(query: ".test."))
        let onSlab = m.fileIsland("src/b.test.ts")
        XCTAssertEqual(onSlab?.key, tests)
        XCTAssertEqual(onSlab?.name, "Tests", "a slab key resolves to the slab's name")
        XCTAssertEqual(onSlab?.overridden, true, "a slab claim IS an override")

        // Pin a file onto another base by hand → named after that base, flagged overridden.
        if let other = m.basePartition.bases.first(where: { $0.id != m.basePartition.baseByFile["src/util.ts"] }) {
            m.pinFilesToBase(other.id, ["file:src/util.ts"])
            let pinned = m.fileIsland("src/util.ts")
            XCTAssertEqual(pinned?.key, other.id)
            XCTAssertEqual(pinned?.name, other.name, "a base key resolves to the base's name")
            XCTAssertEqual(pinned?.overridden, true, "a base pin IS an override")
        }
    } }
}
