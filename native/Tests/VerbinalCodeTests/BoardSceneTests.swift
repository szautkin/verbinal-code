import XCTest
import simd
@testable import VerbinalCode

// BoardScene.build is the scene assembler — the densest, most regression-prone code in the app.
// These pin its load-bearing decisions: the link-focus keying (which differs by view mode AND by
// element type), one decal face per file, and one abbreviated label per package. A one-character
// change to a key string silently breaks hover/focus highlighting, so these assertions matter.
final class BoardSceneTests: XCTestCase {

    private func fn(_ name: String, _ path: String, _ start: Int, _ end: Int,
                    _ kind: FunctionKind = .impure) -> FunctionSymbol {
        FunctionSymbol(name: name, filePath: path, startLine: start, endLine: end,
                       kind: kind, isAsync: false, isExported: false)
    }

    // a.swift(alpha) calls b.swift(beta); alpha imports Foundation and touches the network.
    private func fixture() -> (repo: RepoModel, fbf: [String: [FunctionSymbol]],
                               ibf: [String: [ImportSpec]], edges: [CallEdge],
                               refs: [ExternalRef], alpha: FunctionSymbol, beta: FunctionSymbol) {
        let alpha = fn("alpha", "a.swift", 1, 10)
        let beta = fn("beta", "b.swift", 1, 12)
        let repo = RepoModel(root: "/tmp/x", files: [
            FileEntry(path: "a.swift", loc: 40, bytes: 400),
            FileEntry(path: "b.swift", loc: 60, bytes: 600),
        ])
        return (repo,
                ["a.swift": [alpha], "b.swift": [beta]],
                ["a.swift": [ImportSpec(module: "Foundation", isExternal: true)]],
                [CallEdge(fromID: alpha.id, toID: beta.id)],
                [ExternalRef(functionID: alpha.id, channel: .network, outbound: true)],
                alpha, beta)
    }

    private func nonEmpty(_ links: [String: [LineSeg]], _ key: String) -> Bool {
        !(links[key]?.isEmpty ?? true)
    }

    func testFunctionModeLinkKeying() {
        let f = fixture()
        let board = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                     callEdges: f.edges, externalRefs: f.refs, mode: .function)
        // The cross-file call arc is reachable from BOTH function ids (select either end → it glows).
        // alpha owns its call arc (12) AND its own network beam (10, keyed under ref.functionID) = 22;
        // beta owns only the shared arc (12).
        XCTAssertEqual(board.linksBySelectable[f.alpha.id]?.count, 22,
                       "alpha = 12-seg call arc + 10-seg network beam (the beam keys under its function id)")
        XCTAssertEqual(board.linksBySelectable[f.beta.id]?.count, 12,
                       "…and the same arc is reachable from beta (no beam — beta touches no channel)")
        // The sky beam is keyed under the channel.
        XCTAssertEqual(board.linksBySelectable["ch:network"]?.count, 10, "the network beam (10 segments) is keyed under the channel")
        // The import riser belongs to the PACKAGE key — never the importing file (load-bearing).
        XCTAssertEqual(board.linksBySelectable["pkg:Foundation"]?.count, 1, "exactly one import riser (a.swift→Foundation) under the package key")
        XCTAssertNil(board.linksBySelectable["a.swift"], "function mode never keys links by bare file path")
    }

    func testFileModeLinkKeying() {
        let f = fixture()
        let board = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                     callEdges: f.edges, externalRefs: f.refs, mode: .file)
        // The aggregated cross-file arc is keyed under the file paths.
        XCTAssertTrue(nonEmpty(board.linksBySelectable, "a.swift"))
        XCTAssertTrue(nonEmpty(board.linksBySelectable, "b.swift"))
        // Beam under the channel; import still under the package only.
        XCTAssertTrue(nonEmpty(board.linksBySelectable, "ch:network"))
        XCTAssertTrue(nonEmpty(board.linksBySelectable, "pkg:Foundation"))
    }

    func testOneDecalFacePerFileInBothModes() {
        let f = fixture()
        for mode in [ViewMode.function, ViewMode.file] {
            let board = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                         callEdges: f.edges, externalRefs: f.refs, mode: mode)
            XCTAssertEqual(Set(board.fileFaces.keys), ["a.swift", "b.swift"],
                           "one spray face per file (mode: \(mode))")
        }
    }

    // Golden regression net: locks the EXACT BuiltBoard output for a fixture across the full pipeline
    // (surface + slabs + packages + sky beacons + call arcs), so the deferred build() decomposition — and
    // any geometry refactor — is provably behavior-preserving. Any drift in counts or positions fails here.
    func testBuiltBoardGolden() {
        let f = fixture()
        let board = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                     callEdges: f.edges, externalRefs: f.refs,
                                     platesActive: true, plateShape: .octagon, mode: .function)
        var fp = 0.0
        for (_, insts) in board.instancesByClass { for i in insts { let t = i.model.columns.3; fp += Double(t.x + t.y + t.z) } }
        for p in board.picks { fp += Double(p.mn.x + p.mn.y + p.mn.z + p.mx.x + p.mx.y + p.mx.z) }
        let fingerprint = (fp * 1000).rounded() / 1000
        XCTAssertEqual(board.instancesByClass[.prism]?.count ?? 0, 2,    "surface boxes + slab")
        XCTAssertEqual(board.instancesByClass[.cylinder]?.count ?? 0, 4, "one resistor (4 bands) for Foundation")
        XCTAssertEqual(board.instancesByClass[.capsule]?.count ?? 0, 1,  "one channel beacon")
        XCTAssertEqual(board.instancesByClass[.octagon]?.count ?? 0, 1,  "one octagon plate slab")
        XCTAssertEqual(board.picks.count, 5)
        XCTAssertEqual(board.segments.count, 23)
        XCTAssertEqual(board.packageLabels.count, 1)
        // 43.746 → 12.589: file boxes are now sized √LOC at the repo-global density (not scaled to fill
        // their plate) and the octagon plate HUGS its packed content (discPlateRadius) instead of
        // circumscribing the sparse treemap spread — both footprints and the slab shrank together.
        XCTAssertEqual(fingerprint, 12.589, accuracy: 0.01, "layout position fingerprint (instances + pick AABBs)")
    }

    func testOneAbbreviatedPackageLabel() {
        let f = fixture()
        let board = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                     callEdges: f.edges, externalRefs: f.refs, mode: .file)
        XCTAssertEqual(board.packageLabels.count, 1)
        XCTAssertEqual(board.packageLabels.first?.text, "FOUND")
    }

    // Underground = THIRD-PARTY libraries ONLY. The project's own modules/files/constants (relative &
    // in-project imports, isExternal == false) are NOT buried as packages — only foundational libs are.
    func testUndergroundBuriesOnlyExternalImports() {
        let repo = RepoModel(root: "/tmp/x", files: [FileEntry(path: "app/a.ts", loc: 30, bytes: 300)])
        let imports: [String: [ImportSpec]] = ["app/a.ts": [
            ImportSpec(module: "react", isExternal: true),       // third-party lib → buried
            ImportSpec(module: "lodash", isExternal: true),      // third-party lib → buried
            ImportSpec(module: "./content", isExternal: false),  // project file → NOT buried
            ImportSpec(module: "../util/constants", isExternal: false),  // in-project → NOT buried
        ]]
        let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: imports,
                                     callEdges: [], externalRefs: [], mode: .file)
        var buried = Set<String>()
        for p in board.picks { if case .package(let mod, _, _) = p.target { buried.insert(mod) } }
        XCTAssertEqual(buried, ["react", "lodash"], "only third-party libs are buried; project imports are not")
        XCTAssertEqual(board.packageLabels.count, 2, "two package labels — react + lodash, no relative imports")
    }

    // A plate tumble reaches ALL THREE axes, not just yaw. A yaw about world-up leaves every box at its
    // original height (Ry never touches Y); a pitch about world-X tips the plate so boxes visibly change
    // height — exactly what the old single-axis (Ry-only) rotation could never do.
    func testPlateTumbleReachesAllAxes() {
        let repo = RepoModel(root: "/tmp/x", files: [
            FileEntry(path: "core/a.ts", loc: 40, bytes: 400),
            FileEntry(path: "core/b.ts", loc: 25, bytes: 250),
            FileEntry(path: "core/c.ts", loc: 60, bytes: 600),
            FileEntry(path: "core/d.ts", loc: 15, bytes: 150),
        ])
        func boxYs(_ q: simd_quatf) -> [Float] {
            let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:],
                                         callEdges: [], externalRefs: [], platesActive: true,
                                         rotations: ["core": q], mode: .file)
            return (board.instancesByClass[.prism] ?? []).map { $0.model.columns.3.y }
        }
        let base  = boxYs(.identityRotation)
        let yaw   = boxYs(simd_quatf(angle: .pi / 3, axis: SIMD3<Float>(0, 1, 0)))
        let pitch = boxYs(simd_quatf(angle: .pi / 3, axis: SIMD3<Float>(1, 0, 0)))
        XCTAssertFalse(base.isEmpty, "the plate emitted box instances")
        XCTAssertEqual(base.count, yaw.count); XCTAssertEqual(base.count, pitch.count)
        let yawDY   = zip(base, yaw).map { abs($0 - $1) }.max() ?? 0
        let pitchDY = zip(base, pitch).map { abs($0 - $1) }.max() ?? 0
        XCTAssertLessThan(yawDY, 0.02, "yaw about vertical keeps box heights")
        XCTAssertGreaterThan(pitchDY, 0.3, "a pitch tips the plate, moving boxes in Y (all-axis tumble)")
    }

    // The no-pop guarantee: a live drag previews R(delta)·(baked = R(old)·orig) and the commit bakes
    // R(delta·old)·orig. They're equal iff R(delta)·R(old) == R(delta·old) — asserted directly for a
    // non-trivial multi-axis pair so a regression in rotationMatrix can't reintroduce a commit pop.
    func testRotationComposeNoPop() {
        let old   = simd_normalize(simd_quatf(angle: 0.6, axis: simd_normalize(SIMD3<Float>(0.2, 1, 0.4))))
        let delta = simd_normalize(simd_quatf(angle: -0.9, axis: simd_normalize(SIMD3<Float>(1, 0.3, -0.7))))
        let a = rotationMatrix(simd_normalize(delta * old))
        let b = rotationMatrix(delta) * rotationMatrix(old)
        var maxErr: Float = 0
        for c in 0..<4 { for r in 0..<4 { maxErr = max(maxErr, abs(a[c][r] - b[c][r])) } }
        XCTAssertLessThan(maxErr, 1e-5, "R(delta·old) == R(delta)·R(old): the live tumble commits with no pop")
    }

    // A persisted overlay from before the 3-axis change stored plateRotations as [module: yawRadians];
    // decoding must migrate each to the equivalent yaw quaternion so old plate spins survive the change.
    func testPlateRotationLegacyMigration() throws {
        let legacyJSON = #"{"plateRotations":{"core":0.7853981633974483},"version":1}"#
        let overlay = try JSONDecoder().decode(SceneOverlay.self, from: Data(legacyJSON.utf8))
        let stored = try XCTUnwrap(overlay.plateRotations["core"])
        let mq = rotationMatrix(simd_quatf(stored: stored))
        let me = rotationMatrix(simd_quatf(angle: .pi / 4, axis: SIMD3<Float>(0, 1, 0)))
        var maxErr: Float = 0
        for c in 0..<4 { for r in 0..<4 { maxErr = max(maxErr, abs(mq[c][r] - me[c][r])) } }
        XCTAssertLessThan(maxErr, 1e-5, "legacy yaw radians migrate to the matching yaw quaternion")
    }

    // The current quaternion form round-trips through Codable (decodes via the SIMD4 branch, not the
    // legacy-Float fallback) so a tumbled plate persists across launches.
    func testPlateRotationQuatRoundTrips() throws {
        var overlay = SceneOverlay()
        let q = simd_normalize(simd_quatf(angle: 0.7, axis: simd_normalize(SIMD3<Float>(0.3, 1, 0.2))))
        overlay.plateRotations["core"] = q.stored
        let back = try JSONDecoder().decode(SceneOverlay.self, from: JSONEncoder().encode(overlay))
        let stored = try XCTUnwrap(back.plateRotations["core"])
        XCTAssertEqual(simd_length(stored - q.stored), Float(0), accuracy: 1e-6, "quaternion plate rotation round-trips")
    }

    // A buried library's caption must ride its plate RIGIDLY when the plate rotates: its anchor moves with
    // the package AND the plate's rotation is baked into the label orientation, so it stays stuck to the
    // package face — not stranded at its old spot (detached) nor keeping a world-fixed heading while the
    // package spins under it ("labels rotate independently").
    func testPlateRotationCarriesPackageLabels() throws {
        let repo = RepoModel(root: "/tmp/x", files: [
            FileEntry(path: "core/a.ts", loc: 30, bytes: 300),
            FileEntry(path: "core/b.ts", loc: 80, bytes: 800),
        ])
        let imports: [String: [ImportSpec]] = ["core/a.ts": [ImportSpec(module: "react", isExternal: true)]]
        func label(_ q: simd_quatf) throws -> PackageLabel {
            let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: imports,
                                         callEdges: [], externalRefs: [], platesActive: true,
                                         rotations: ["core": q], mode: .file)
            return try XCTUnwrap(board.packageLabels.first, "the buried package emits a label")
        }
        let tilt = simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(1, 0, 0))   // pitch swings the underground package
        let plain = try label(.identityRotation)
        let spun = try label(tilt)
        // the anchor rides the rotated plate…
        XCTAssertGreaterThan(simd_distance(plain.center, spun.center), 0.5, "the caption anchor rides the rotated plate")
        // …AND the plate's rotation is baked into the label orientation (rigid on the package face).
        let baked = rotationMatrix(simd_quatf(stored: spun.rotation)), want = rotationMatrix(tilt)
        var maxErr: Float = 0
        for c in 0..<4 { for r in 0..<4 { maxErr = max(maxErr, abs(baked[c][r] - want[c][r])) } }
        XCTAssertLessThan(maxErr, 1e-5, "the plate's rotation is baked into the label (rigid, not independent)")
        XCTAssertEqual(simd_length(plain.rotation - SIMD4<Float>(0, 0, 0, 1)), Float(0), accuracy: 1e-6, "no rotation → identity")
    }

    // File mode: each function is one stripe prism but a SINGLE pick owns all n stripes; an empty
    // file is one solid box (count 1). This count-aggregation drives whole-box glow on select.
    func testFileModeStripePickAggregation() {
        let repo = RepoModel(root: "/tmp/x", files: [
            FileEntry(path: "a.swift", loc: 40, bytes: 400),
            FileEntry(path: "b.swift", loc: 20, bytes: 200),
        ])
        let board = BoardScene.build(
            repo: repo,
            functionsByFile: ["a.swift": [fn("a1", "a.swift", 1, 5), fn("a2", "a.swift", 6, 10)]],
            importsByFile: [:], callEdges: [], externalRefs: [], mode: .file)

        // 2 stripes (a.swift) + 1 solid box (b.swift) = 3 prisms; no packages/glyphs in file mode.
        XCTAssertEqual(board.instancesByClass[.prism]?.count, 3)

        let aPick = board.picks.first { if case .file("a.swift") = $0.target { return true }; return false }
        let bPick = board.picks.first { if case .file("b.swift") = $0.target { return true }; return false }
        XCTAssertEqual(aPick?.count, 2, "the a.swift pick owns both stripes")
        XCTAssertEqual(bPick?.count, 1, "the empty b.swift pick owns its one box")
    }

    // Phase 3: a group's (dx,dz) offset shifts every member file's footprint — its functions move with it,
    // non-member files don't, and the file count is unchanged (nothing is added/removed, only relocated).
    func testGroupOffsetRelocatesFileNotOthers() {
        let f = fixture()
        func center(_ board: BuiltBoard, _ fnID: String) -> (x: Float, z: Float)? {
            guard let p = board.picks.first(where: { if case .function(let s) = $0.target { return s.id == fnID }; return false }) else { return nil }
            return ((p.mn.x + p.mx.x) / 2, (p.mn.z + p.mx.z) / 2)
        }
        let base = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                    callEdges: f.edges, externalRefs: f.refs, mode: .function)
        let moved = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                     callEdges: f.edges, externalRefs: f.refs,
                                     offsets: ["a.swift": SIMD2<Float>(8, -3)], mode: .function)
        let a0 = center(base, f.alpha.id)!, a1 = center(moved, f.alpha.id)!
        XCTAssertEqual(a1.x - a0.x, 8, accuracy: 0.01, "a.swift's function shifts +8 in X")
        XCTAssertEqual(a1.z - a0.z, -3, accuracy: 0.01, "…and -3 in Z")
        let b0 = center(base, f.beta.id)!, b1 = center(moved, f.beta.id)!
        XCTAssertEqual(b1.x, b0.x, accuracy: 0.01, "b.swift (not in the group) does not move")
        XCTAssertEqual(b1.z, b0.z, accuracy: 0.01)
        XCTAssertEqual(base.picks.count, moved.picks.count, "offset relocates, never adds/removes")
    }

    func testFileOfNode() {
        XCTAssertEqual(AppModel.fileOfNode("file:a/b.swift"), "a/b.swift")
        XCTAssertEqual(AppModel.fileOfNode("fn:a/b.swift#foo#3"), "a/b.swift")
        XCTAssertNil(AppModel.fileOfNode("pkg:Foundation"))
        XCTAssertNil(AppModel.fileOfNode("dir:a/b"))
    }

    // Phase 5 declutter: links are tagged by kind, and the tagging is exact (every segment lands in
    // exactly one bucket — union == the flat list). The fixture has all three kinds.
    func testSegmentsTaggedByKind() {
        let f = fixture()   // alpha imports Foundation (riser), → network (beam), → beta (call arc)
        let board = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                     callEdges: f.edges, externalRefs: f.refs, mode: .function)
        let imp = board.segmentsByKind[.imports]?.count ?? 0
        let ext = board.segmentsByKind[.external]?.count ?? 0
        let cal = board.segmentsByKind[.calls]?.count ?? 0
        XCTAssertEqual(imp, 1, "one import riser — a.swift imports Foundation (a single straight segment)")
        XCTAssertEqual(ext, 10, "one network beam = 10 gradient segments (addBeam n=10)")
        XCTAssertEqual(cal, 12, "one alpha→beta call arc = 12 bézier segments (arc() steps=12)")
        XCTAssertEqual(imp + ext + cal, board.segments.count, "kind tagging must partition the segments")
    }

    // Tier visibility: a hidden tier emits no picks (unselectable) and no links of that tier.
    func testTierVisibilityHidesTier() {
        let f = fixture()
        func has(_ board: BuiltBoard, _ pred: (HoverTarget) -> Bool) -> Bool { board.picks.contains { pred($0.target) } }

        let noSky = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf, callEdges: f.edges,
                                     externalRefs: f.refs, visibleTiers: [.surface, .underground], mode: .function)
        XCTAssertFalse(has(noSky) { if case .channel = $0 { return true }; return false })
        XCTAssertTrue((noSky.segmentsByKind[.external] ?? []).isEmpty, "no sky → no beams")

        let noUnder = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf, callEdges: f.edges,
                                       externalRefs: f.refs, visibleTiers: [.surface, .sky], mode: .function)
        XCTAssertFalse(has(noUnder) { if case .package = $0 { return true }; return false })
        XCTAssertTrue((noUnder.segmentsByKind[.imports] ?? []).isEmpty, "no underground → no risers")

        let noSurface = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf, callEdges: f.edges,
                                         externalRefs: f.refs, visibleTiers: [.sky, .underground], mode: .function)
        XCTAssertFalse(has(noSurface) { if case .function = $0 { return true }; return false })
    }

    func testTreemapCentersWithinBoard() {
        let repo = RepoModel(root: "/tmp/x", files: [
            FileEntry(path: "app/a.swift", loc: 40, bytes: 400),
            FileEntry(path: "core/b.swift", loc: 60, bytes: 600),
        ])
        let centers = AppModel.treemapCenters(repo: repo)
        XCTAssertEqual(Set(centers.keys), ["app/a.swift", "core/b.swift"])
        for (_, c) in centers {   // every cell centre is on the ±12 board
            XCTAssertLessThanOrEqual(abs(c.x), 12.01); XCTAssertLessThanOrEqual(abs(c.y), 12.01)
        }
    }

    // Every island shows a name on first load: an un-renamed auto-base paints its clustering name MUTED
    // (smaller, fainter — readable map, not "mine"); a user-authored caption wins over the auto name and
    // stays bright + full-size. Eight anonymous islands can't say "this is your repo".
    func testAutoBaseCaptionsEmitMutedAndUserNamesWin() {
        let repo = RepoModel(root: "/tmp/x", files: [   // equal LOC → equal plates, so the half-size
            FileEntry(path: "src/a.swift", loc: 50, bytes: 500),   // comparison below is island-size-neutral
            FileEntry(path: "docs/b.md", loc: 50, bytes: 500),
        ])
        var r = BoardBuildRequest(repo: repo, functionsByFile: [:], importsByFile: [:],
                                  callEdges: [], externalRefs: [], mode: .file)
        r.platesActive = true
        r.baseOf = ["src/a.swift": "base:src", "docs/b.md": "base:docs"]
        r.plateAutoCaptions = ["base:src": "src", "base:docs": "docs"]
        r.plateCaptions = ["base:src": "engine room"]   // the user renamed src

        let board = BoardScene.build(r)
        let labels = board.packageLabels.filter { $0.faceUp }
        let bySrc = labels.first { $0.text == "engine room" }
        let byDocs = labels.first { $0.text == "docs" }
        XCTAssertNotNil(bySrc, "the renamed island paints the USER name")
        XCTAssertNotNil(byDocs, "the un-renamed island paints its auto name")
        XCTAssertEqual(bySrc?.muted, false, "a user-authored name is bright")
        XCTAssertEqual(byDocs?.muted, true, "an auto name is muted")
        XCTAssertFalse(labels.contains { $0.text == "src" }, "no duplicate auto caption under a user name")
        if let b = bySrc, let d = byDocs {
            XCTAssertLessThan(d.half, b.half, "the muted atlas label is smaller than a user caption")
        }
        // Both names sit on the sea BESIDE their island (south of the plate), never under the glyph carpet —
        // the user's name too (QA-04: a name painted on the plate was buried under its own buildings).
        if let d = byDocs, let plate = board.plateBounds["base:docs"] {
            XCTAssertGreaterThan(d.center.z, plate.z + plate.d, "auto label prints south of the island edge")
        } else { XCTFail("docs plate bounds missing") }
        if let b = bySrc, let plate = board.plateBounds["base:src"] {
            XCTAssertGreaterThan(b.center.z, plate.z + plate.d, "the user's name prints south of the island edge too")
            XCTAssertEqual(b.owner, "base:src", "and belongs to its island")
        } else { XCTFail("src plate bounds missing") }
    }

    // The sky tier must exist in the ARCHIPELAGO too: anchors group by the same plate key the plates use
    // (base ids), so a channel beacon floats over the island whose file touches it and the beam connects.
    // (Regression: grouping by top-level module made every plateBounds lookup miss in bases mode — the
    // whole sky tier silently vanished from the flagship layout.)
    func testSkyChannelsRenderInBasesMode() {
        let f = fixture()   // alpha in a.swift touches the network
        var r = BoardBuildRequest(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                  callEdges: f.edges, externalRefs: f.refs, mode: .function)
        r.platesActive = true
        r.baseOf = ["a.swift": "base:core", "b.swift": "base:core"]

        let board = BoardScene.build(r)
        XCTAssertEqual(board.instancesByClass[.capsule]?.count ?? 0, 1, "one channel beacon over the island")
        XCTAssertTrue(board.picks.contains { if case .channel = $0.target { return true }; return false },
                      "the beacon is pickable")
        XCTAssertFalse((board.linksBySelectable["ch:network"] ?? []).isEmpty, "the beam keys under the channel")
        // And the anchor actually sits ABOVE the island's plate footprint, not at a phantom module spot.
        if let plate = board.plateBounds["base:core"],
           let beacon = board.picks.first(where: { if case .channel = $0.target { return true }; return false }) {
            let cx = (beacon.mn.x + beacon.mx.x) / 2, cz = (beacon.mn.z + beacon.mx.z) / 2
            XCTAssertTrue(cx >= plate.x - 1 && cx <= plate.x + plate.w + 1, "anchor x over the island")
            XCTAssertTrue(cz >= plate.z - 1 && cz <= plate.z + plate.d + 1, "anchor z over the island")
            XCTAssertGreaterThan(beacon.mn.y, 2, "…floating in the sky stratum")
        } else { XCTFail("missing plate bounds or beacon pick") }
    }

    // The LIBRARIES exist in island layouts too: the per-plate basement groups by the same plate key
    // the plates use (base:… AND slab:…), so a slab island gets the resistors + risers of the packages
    // its files import. (Regression: grouping by top-level module made every plateBounds lookup miss in
    // bases/slabs mode — the whole underground tier silently vanished there; "no libraries when we
    // switch to slabs".)
    func testUndergroundBasementExistsUnderSlabIslands() {
        let f = fixture()   // a.swift imports Foundation
        var r = BoardBuildRequest(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                  callEdges: f.edges, externalRefs: f.refs, mode: .function)
        r.platesActive = true
        r.baseOf = ["a.swift": "slab:zone", "b.swift": "slab:zone"]
        let board = BoardScene.build(r)
        XCTAssertEqual(board.instancesByClass[.cylinder]?.count ?? 0, 4,
                       "the Foundation resistor (4 bands) hangs in the slab island's basement")
        XCTAssertTrue(board.picks.contains { if case .package("Foundation", _, _) = $0.target { return true }; return false },
                      "…and is pickable")
        XCTAssertFalse((board.linksBySelectable["pkg:Foundation"] ?? []).isEmpty,
                       "the import riser connects the file to ITS island's basement")
    }

    // Call-flow routing keys by ISLAND, not top-level dir: two files re-homed onto the SAME slab get the
    // direct lifted arc (12 segs); split across two islands they get the floor-routed detour (14 segs).
    func testCallFlowRoutingKeysByIsland() {
        let f = fixture()
        var r = BoardBuildRequest(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                  callEdges: f.edges, externalRefs: [], mode: .file)
        r.platesActive = true
        r.baseOf = ["a.swift": "slab:one", "b.swift": "slab:one"]
        XCTAssertEqual(BoardScene.build(r).linksBySelectable["a.swift"]?.count, 12,
                       "same island → the direct lifted arc")
        r.baseOf = ["a.swift": "slab:one", "b.swift": "slab:two"]
        XCTAssertEqual(BoardScene.build(r).linksBySelectable["a.swift"]?.count, 14,
                       "different islands → the floor-routed crossing")
    }

    // Content primacy: the clustering-flagged HUB plate carries a whisper of emissive (well under the
    // 0.15 focus pop) and a slightly brighter tint; a NON-CODE (dimmed) island's plate desaturates —
    // its RGB channels pull toward each other — versus the same district color un-dimmed.
    func testHubAndDimmedIslandPlateTreatment() {
        let repo = RepoModel(root: "/tmp/x", files: [
            FileEntry(path: "src/a.swift", loc: 50, bytes: 500),
            FileEntry(path: "docs/b.md", loc: 50, bytes: 500),
        ])
        var r = BoardBuildRequest(repo: repo, functionsByFile: [:], importsByFile: [:],
                                  callEdges: [], externalRefs: [], mode: .file)
        r.platesActive = true
        r.baseOf = ["src/a.swift": "base:src", "docs/b.md": "base:docs"]

        func plates(_ req: BoardBuildRequest) -> [GPUInstance] {
            BoardScene.build(req).instancesByClass[.octagon] ?? []
        }
        let plain = plates(r)
        XCTAssertEqual(plain.count, 2)
        XCTAssertTrue(plain.allSatisfy { $0.emissive == 0 }, "no hub flag → no plate emissive")

        var hubReq = r; hubReq.hubBases = ["base:src"]
        let hubPlates = plates(hubReq)
        XCTAssertEqual(hubPlates.filter { $0.emissive > 0 }.count, 1, "exactly the hub plate glows")
        let hubGlow = hubPlates.first { $0.emissive > 0 }!
        XCTAssertLessThan(hubGlow.emissive, 0.15, "the hub whisper stays under the focus pop")

        var dimReq = r; dimReq.dimmedBases = ["base:docs"]
        func spread(_ c: SIMD4<Float>) -> Float { max(c.x, max(c.y, c.z)) - min(c.x, min(c.y, c.z)) }
        // Match plates across builds by their model transform (same layout inputs → same positions).
        for (a, b) in zip(plain.sorted { $0.model.columns.3.x < $1.model.columns.3.x },
                          plates(dimReq).sorted { $0.model.columns.3.x < $1.model.columns.3.x }) {
            if a.color != b.color {   // the changed plate is the dimmed one
                XCTAssertLessThan(spread(b.color), spread(a.color), "dimmed plate is less saturated")
            }
        }
        XCTAssertNotEqual(plain.map(\.color), plates(dimReq).map(\.color), "dimming visibly changes one plate")
    }
}
