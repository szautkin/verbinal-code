import XCTest
@testable import VerbinalCode

/// RTS "move files to island": dropping a selection onto a plate re-homes those files — onto a custom SLAB
/// (manual member) or a default BASE (a per-file pin in `overlay.basePins`). A file lands on exactly ONE
/// island; moving clears the other override. Exercises moveFilesToIsland / pinFilesToBase / effectivePartition.
@MainActor
final class MoveFilesTests: XCTestCase {
    /// Two decoupled top-level dirs → two distinct bases, so we can move a file from one to the other.
    private func withTwoBases(_ body: (AppModel, _ aBase: String, _ bBase: String) -> Void) {
        let m = AppModel.shared
        let savedRepo = m.repo, savedOverlay = m.overlay, savedBases = m.basesMode
        defer { m.repo = savedRepo; m.overlay = savedOverlay; m.setBasesMode(savedBases); m.sceneVersion += 1 }
        m.overlay = .default
        m.repo = RepoModel(root: "/r", files: (1...4).flatMap { i in
            [FileEntry(path: "alpha/a\(i).ts", loc: 100, bytes: 1000),
             FileEntry(path: "beta/b\(i).ts", loc: 100, bytes: 1000)]
        })
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.sceneVersion += 1
        let bases = m.basePartition.baseByFile
        guard let aBase = bases["alpha/a1.ts"], let bBase = bases["beta/b1.ts"], aBase != bBase else {
            XCTFail("precondition: alpha & beta should cluster into two distinct bases — got \(bases)"); return
        }
        body(m, aBase, bBase)
    }

    func testDragFileToAnotherBasePins() { withTwoBases { m, aBase, bBase in
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], aBase, "starts on its auto-base")
        m.moveFilesToIsland(bBase, ["file:alpha/a1.ts"])              // drop onto beta's island
        XCTAssertEqual(m.overlay.basePins["alpha/a1.ts"], bBase)
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], bBase, "now lives on beta")
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a2.ts"], aBase, "siblings unaffected")
        XCTAssertTrue(m.basesMode, "a move turns the archipelago layout on")
    } }

    func testSlabAndBaseTargetsAreMutuallyExclusive() { withTwoBases { m, _, bBase in
        let slab = m.createSlab(name: "Z")
        let f = "file:alpha/a1.ts"

        m.moveFilesToIsland(slab, [f])                              // onto a slab
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], slab)
        XCTAssertNil(m.overlay.basePins["alpha/a1.ts"], "a slab move leaves no base pin")
        XCTAssertTrue(m.overlay.slabs.first(where: { $0.id == slab })!.members.contains(f))

        m.moveFilesToIsland(bBase, [f])                            // then onto a base
        XCTAssertEqual(m.overlay.basePins["alpha/a1.ts"], bBase)
        XCTAssertFalse(m.overlay.slabs.first(where: { $0.id == slab })!.members.contains(f), "a base move drops it off the slab")
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], bBase)

        m.moveFilesToIsland(slab, [f])                            // back onto the slab
        XCTAssertNil(m.overlay.basePins["alpha/a1.ts"], "a slab move clears the base pin")
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], slab)
    } }

    func testSlabManualMemberWinsOverBasePin() { withTwoBases { m, _, bBase in
        // Normally mutually exclusive via the move ops; this asserts the effectivePartition precedence directly:
        // pass 1 (slab manual members) runs before pass 1.5 (base pins).
        let slab = m.createSlab(name: "Z")
        m.overlay.basePins["alpha/a1.ts"] = bBase
        m.overlay.slabs[m.overlay.slabs.firstIndex(where: { $0.id == slab })!].members.insert("file:alpha/a1.ts")
        m.sceneVersion += 1
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], slab, "manual slab member wins over a base pin")
    } }

    func testPinToDeadBaseIsInert() { withTwoBases { m, aBase, _ in
        m.overlay.basePins["alpha/a1.ts"] = "base:does-not-exist"
        m.sceneVersion += 1
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], aBase, "a pin to a non-clustered base is ignored")
    } }

    func testMoveSelectionToIsland() { withTwoBases { m, aBase, bBase in
        m.selection = ["file:alpha/a1.ts", "file:alpha/a2.ts"]
        XCTAssertEqual(m.moveSelectionToIsland(bBase), 2)
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], bBase)
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a2.ts"], bBase)
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a3.ts"], aBase, "an unselected sibling stays put")
    } }

    func testSendToAutoBaseRevertsSlabMember() { withTwoBases { m, aBase, _ in
        let savedSel = m.selection; defer { m.selection = savedSel }
        let s = m.createSlab(name: "S")
        m.moveFilesToIsland(s, ["file:alpha/a1.ts"])
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], s, "on the slab")
        m.selection = ["file:alpha/a1.ts"]
        XCTAssertEqual(m.sendSelectionToAutoBase(), 1)
        XCTAssertFalse(m.overlay.slabs.first(where: { $0.id == s })!.members.contains("file:alpha/a1.ts"), "off the slab's members")
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], aBase, "back on its auto-base")
    } }

    func testSendToAutoBaseRevertsBasePin() { withTwoBases { m, aBase, bBase in
        let savedSel = m.selection; defer { m.selection = savedSel }
        m.moveFilesToIsland(bBase, ["file:alpha/a1.ts"])               // pin to beta
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], bBase, "pinned to beta")
        m.selection = ["file:alpha/a1.ts"]
        XCTAssertEqual(m.sendSelectionToAutoBase(), 1)
        XCTAssertNil(m.overlay.basePins["alpha/a1.ts"], "pin cleared")
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], aBase, "back on its auto-base")
    } }

    func testSendToAutoBaseRevertsRuleMatchAndExcludesIt() { withTwoBases { m, aBase, _ in
        let savedSel = m.selection; defer { m.selection = savedSel }
        let s = m.createSlab(name: "Rule", rule: GroupRule(under: "alpha"))
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], s, "rule claims it")
        m.selection = ["file:alpha/a1.ts"]
        XCTAssertEqual(m.sendSelectionToAutoBase(), 1)
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], aBase, "back on its auto-base")
        XCTAssertTrue(m.overlay.slabs.first(where: { $0.id == s })!.excluded.contains("file:alpha/a1.ts"), "excluded so the rule can't re-claim it")
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a2.ts"], s, "a sibling still matched by the rule stays on the slab")
    } }

    func testMoveFileSlabToSlabClearsSource() { withTwoBases { m, _, _ in
        let a = m.createSlab(name: "A"), b = m.createSlab(name: "B")
        let f = "file:alpha/a1.ts"
        m.moveFilesToIsland(a, [f])
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], a, "on slab A")
        m.moveFilesToIsland(b, [f])                                          // A → B
        XCTAssertFalse(m.overlay.slabs.first(where: { $0.id == a })!.members.contains(f), "removed from A's members")
        XCTAssertTrue(m.overlay.slabs.first(where: { $0.id == b })!.members.contains(f), "added to B's members")
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], b, "now on slab B — one island per file")
    } }

    func testManualMemberAndBasePinBothBeatSlabRule() { withTwoBases { m, _, bBase in
        let ruleSlab = m.createSlab(name: "Rule", rule: GroupRule(under: "alpha"))   // claims alpha/* by RULE (pass 2)
        let handSlab = m.createSlab(name: "Hand")
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], ruleSlab, "the rule claims a1")
        m.moveFilesToIsland(handSlab, ["file:alpha/a1.ts"])                  // hand-assign a1 → MANUAL member (pass 1)
        m.moveFilesToIsland(bBase, ["file:alpha/a2.ts"])                     // pin a2 to a base (pass 1.5)
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], handSlab, "a manual member wins over the rule")
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a2.ts"], bBase, "a base pin wins over the rule")
    } }

    func testAssignToSlabReincludesAnExcludedFile() { withTwoBases { m, aBase, _ in
        let s = m.createSlab(name: "S", rule: GroupRule(under: "alpha"))
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], s, "the rule claims it")
        m.unassignFromSlab(s, ["file:alpha/a1.ts"])                          // kick it off → `excluded`
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], aBase, "excluded → falls back to its auto-base")
        m.moveFilesToIsland(s, ["file:alpha/a1.ts"])                         // assign it back by hand
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], s, "a hand-assign clears `excluded` → back on the slab")
    } }

    func testIslandKeyForPickResolvesTheDropTarget() { withTwoBases { m, aBase, _ in
        m.setBasesMode(true)
        let slab = m.createSlab(name: "Z")
        XCTAssertEqual(m.islandKey(forPick: .base(slab)), slab, "a slab plate → that slab")
        XCTAssertEqual(m.islandKey(forPick: .base(aBase)), aBase, "a base plate → that base")
        XCTAssertEqual(m.islandKey(forPick: .file("alpha/a1.ts")), aBase, "a file glyph → the island it sits on")
        let fn = FunctionSymbol(name: "f", filePath: "alpha/a1.ts", startLine: 1, endLine: 9, kind: .impure, isAsync: false, isExported: true)
        XCTAssertEqual(m.islandKey(forPick: .function(fn)), aBase, "a function glyph → its file's island")
        XCTAssertNil(m.islandKey(forPick: nil), "a release over open water (no pick) → nil → the drop is cancelled")
    } }

    func testDragArmUsesCanonicalIDNotHoverID() {
        // The drag-arm asks "is the pressed glyph selected?" — it must use the SAME id the selection stores
        // (NodeID.of), not HoverTarget.hoverID, which drops the `fn:` prefix and silently broke FUNCTION drags.
        let fn = FunctionSymbol(name: "f", filePath: "a.ts", startLine: 1, endLine: 9, kind: .impure, isAsync: false, isExported: true)
        let m = AppModel.shared
        let saved = m.selection; defer { m.selection = saved }
        m.selection = [NodeID.of(.function(fn)), NodeID.of(.file("a.ts"))]   // what the marquee / setSelection store
        XCTAssertTrue(m.isSelectedTarget(.function(fn)), "a selected FUNCTION glyph must arm the drag")
        XCTAssertTrue(m.isSelectedTarget(.file("a.ts")), "a selected FILE glyph too")
        XCTAssertFalse(m.isSelectedTarget(.file("other.ts")), "an unselected glyph must NOT arm")
        XCTAssertNotEqual(HoverTarget.function(fn).hoverID, NodeID.of(.function(fn)),
                          "the trap: hoverID != canonical id for functions — never use hoverID for selection identity")
    }

    func testRealPickSelectionIdentityAndNoFunctionDrag() {
        // The pick→identity path the VIEW uses: ScenePicker.pick(ray) → canonical NodeID. A function glyph sits
        // ABOVE its file box; a straight-down ray resolves to the FUNCTION. A function is SELECTABLE (the hoverID
        // regression guard) but never DRAGGABLE — only files move (no function moves yet). Drive a REAL pick so a
        // pick→id drift can't hide.
        let fn = FunctionSymbol(name: "handler", filePath: "a.ts", startLine: 1, endLine: 9, kind: .impure, isAsync: false, isExported: true)
        let fileBox = PickEntry(shape: .prism, local: 0, count: 1, mn: SIMD3<Float>(-3, 0, -3), mx: SIMD3<Float>(3, 1, 3), target: .file("a.ts"))
        let fnGlyph = PickEntry(shape: .prism, local: 1, count: 1, mn: SIMD3<Float>(-1, 1, -1), mx: SIMD3<Float>(1, 3, 1), target: .function(fn))
        let picker = ScenePicker(picks: [fileBox, fnGlyph])
        guard let picked = picker.pick(origin: SIMD3<Float>(0, 100, 0), dir: SIMD3<Float>(0, -1, 0)),
              case .function = picked else { return XCTFail("ray should resolve to the function glyph") }

        let m = AppModel.shared
        let saved = m.selection, savedBases = m.basesMode    // restore BOTH — this test isn't withTwoBases, and a
        defer { m.selection = saved; m.setBasesMode(savedBases) }   // leaked basesMode breaks the single-board PlateControl/PlateLayout tests
        m.selection = []
        XCTAssertFalse(m.isSelectedTarget(picked), "unselected pick → drag must NOT arm")
        m.selection = [NodeID.of(picked)]                                   // select via the canonical id, as the UI does
        XCTAssertTrue(m.isSelectedTarget(picked), "a SELECTED function pick IS in the selection — the hoverID regression guard")
        m.setBasesMode(true)
        XCTAssertFalse(m.pickArmsFileDrag(picked), "…but a selected FUNCTION still does NOT arm a file-drag — files only")
    }

    func testCaptureZoneOverlapRule() {
        let a = (key: "base:A", center: SIMD2<Float>(0, 0), radius: Float(5))
        let b = (key: "base:B", center: SIMD2<Float>(20, 0), radius: Float(5))
        // 4 of 5 glyphs sit over B (one left behind on A) → 80% → B captures at the 0.8 threshold.
        let mostlyB: [SIMD2<Float>] = [[20, 0], [21, 1], [19, -1], [20, 2], [0, 0]]
        XCTAssertEqual(Renderer.captureZone(points: mostlyB, zones: [a, b], threshold: 0.8), "base:B")
        // Straddling 60/40 → neither reaches 0.8 (you keep dragging); a looser 0.6 would capture B.
        let straddle: [SIMD2<Float>] = [[20, 0], [21, 0], [19, 0], [0, 0], [1, 0]]
        XCTAssertNil(Renderer.captureZone(points: straddle, zones: [a, b], threshold: 0.8))
        XCTAssertEqual(Renderer.captureZone(points: straddle, zones: [a, b], threshold: 0.6), "base:B")
        XCTAssertNil(Renderer.captureZone(points: [], zones: [a, b], threshold: 0.8), "no glyphs → no capture")
    }

    func testCaptureZoneExcludesSourceIsland() {
        // The slab→slab snap-back bug: the SOURCE slab's zone is large, so after a short drag ≥80% of the
        // glyphs are STILL inside it → it captures → the drop resolves to home → nothing moves. Excluding the
        // source fixes it: the source is skipped, so capture targets only a DESTINATION.
        let src = (key: "slab:A", center: SIMD2<Float>(0, 0), radius: Float(10))   // large source zone
        let dst = (key: "slab:B", center: SIMD2<Float>(15, 0), radius: Float(5))
        let creeping: [SIMD2<Float>] = [[2, 0], [3, 0], [4, 0], [5, 0], [14, 0]]   // 4/5 still in A, 1/5 in B
        XCTAssertEqual(Renderer.captureZone(points: creeping, zones: [src, dst], threshold: 0.8), "slab:A",
                       "without exclusion the large source slab wrongly captures (the bug)")
        XCTAssertNil(Renderer.captureZone(points: creeping, zones: [src, dst], threshold: 0.8, excluding: ["slab:A"]),
                     "excluding the source: B isn't 80% yet → nil (keep dragging / fall back to the cursor)")
        let overDst: [SIMD2<Float>] = [[15, 0], [16, 0], [14, 0], [15, 1], [2, 0]]  // 4/5 in B now
        XCTAssertEqual(Renderer.captureZone(points: overDst, zones: [src, dst], threshold: 0.8, excluding: ["slab:A"]),
                       "slab:B", "once mostly over the destination, it captures")
    }

    func testPickArmsFileDragOnlyFromSelectedGlyph() { withTwoBases { m, aBase, bBase in
        m.setBasesMode(true)
        m.selection = [NodeID.of(.file("alpha/a1.ts"))]            // a file on island A is selected
        XCTAssertTrue(m.pickArmsFileDrag(.file("alpha/a1.ts")), "pressing the selected glyph arms a direct file-drag")
        // Intent-based split (the fix for "can't move a file slab→slab"): pressing the bare island PLATE does NOT
        // arm a file-drag — it relocates the island (.moveSlab). Moving files between islands is the RIGHT-CLICK
        // move-command, which needs no precision. So the plate press and the file-drag never collide on one pixel.
        XCTAssertFalse(m.pickArmsFileDrag(.base(aBase)), "the bare plate of the holding island does NOT arm a file-drag — it relocates the island")
        XCTAssertFalse(m.pickArmsFileDrag(.base(bBase)), "another island's plate does not arm")
        XCTAssertFalse(m.pickArmsFileDrag(.file("alpha/a2.ts")), "an unselected glyph does not arm")
        m.selection = []
        XCTAssertFalse(m.pickArmsFileDrag(.file("alpha/a1.ts")), "no selection → never arms")
    } }

    func testRightClickMoveCommandMovesSelectionToDifferentIsland() { withTwoBases { m, aBase, bBase in
        m.setBasesMode(true)
        m.selection = [NodeID.of(.file("alpha/a1.ts"))]                       // a file on island A is selected
        // Right-clicking island A (its own island) moves nothing → menu would open (move-command returns 0).
        XCTAssertEqual(m.moveSelectionToIsland(aBase), 0, "right-click the island the selection is already on → no move (menu opens)")
        // Right-clicking island B re-homes the file there → consumed.
        XCTAssertEqual(m.moveSelectionToIsland(bBase), 1, "right-click a DIFFERENT island → moves the selection there")
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], bBase, "the file now lives on island B")
    } }

    func testIslandPlateUnderAcceptsBaseAndSlab() { withTwoBases { m, aBase, _ in
        m.setBasesMode(true)
        XCTAssertEqual(m.islandPlateUnder(.base(aBase)), aBase, "an auto-BASE island plate is draggable (e.g. \"public\")")
        let slab = m.createSlab(name: "Z")
        XCTAssertEqual(m.islandPlateUnder(.base(slab)), slab, "a user SLAB plate is draggable too")
        XCTAssertNil(m.islandPlateUnder(.base("base:does-not-exist")), "a non-existent island → nil")
        XCTAssertNil(m.islandPlateUnder(.file("alpha/a1.ts")), "a file GLYPH is not an island plate (that's a file-drag)")
    } }

    func testBaseMovePersistsAsFileOffset() { withTwoBases { m, aBase, _ in
        m.setBasesMode(true)
        XCTAssertEqual(m.effectivePartition.keyByFile["alpha/a1.ts"], aBase, "precondition: the file is on aBase")
        let before = m.memberFileOffsets()["alpha/a1.ts"] ?? .zero
        m.movePlate(aBase, dx: 10, dy: 0, dz: 5)      // relocate the base island (the move-mode / drag commit)
        let after = m.memberFileOffsets()["alpha/a1.ts"] ?? .zero
        XCTAssertEqual(after.x - before.x, 10, accuracy: 0.01, "moving the base offsets its files in X — i.e. the move persists, no snap-back")
        XCTAssertEqual(after.y - before.y, 5, accuracy: 0.01, "…and in Z (SIMD2.y is the world Z)")
    } }

    func testFunctionsNeverArmAFileDrag() { withTwoBases { m, _, _ in
        m.setBasesMode(true)
        let f = FunctionSymbol(name: "fn", filePath: "alpha/a1.ts", startLine: 1, endLine: 9, kind: .impure, isAsync: false, isExported: true)
        m.selection = [NodeID.of(.function(f)), NodeID.of(.file("alpha/a1.ts"))]   // a function AND its file are selected
        XCTAssertFalse(m.pickArmsFileDrag(.function(f)), "a selected FUNCTION never arms a drag — no function moves yet")
        XCTAssertTrue(m.pickArmsFileDrag(.file("alpha/a1.ts")), "…but the selected FILE does (files are the draggable unit)")
    } }

    func testResetPlateOffsetsClearsSlabRelocations() { withTwoBases { m, _, _ in
        m.setBasesMode(true)
        let slab = m.createSlab(name: "Movable")
        m.movePlate(slab, dx: 5, dy: 0, dz: 7)               // relocate the slab island
        XCTAssertNotNil(m.overlay.slabs.first(where: { $0.id == slab })?.centerX, "the slab was relocated")
        m.resetPlateOffsets()
        XCTAssertNil(m.overlay.slabs.first(where: { $0.id == slab })?.centerX, "reset clears the slab's authored centre too (not just base offsets)")
        XCTAssertNil(m.overlay.slabs.first(where: { $0.id == slab })?.centerZ)
    } }

    func testBasePinsRoundTrip() { withTwoBases { m, _, bBase in
        m.moveFilesToIsland(bBase, ["file:alpha/a1.ts"])
        do {
            let back = try JSONDecoder().decode(SceneOverlay.self, from: JSONEncoder().encode(m.overlay))
            XCTAssertEqual(back.basePins["alpha/a1.ts"], bBase, "basePins survive the overlay Codable round-trip")
        } catch { XCTFail("round-trip: \(error)") }
    } }
}
