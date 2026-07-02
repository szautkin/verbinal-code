import XCTest
import simd
@testable import VerbinalCode

/// Coverage for the pure Core + Scene logic that the existing suites left unguarded: the SceneOverlay legacy
/// quaternion migration + tolerant/round-trip Codable, the canonical NodeID vocabulary (and the
/// NodeID≠hoverID trap), the Glossary look constants, low-signal patterns not in NoiseDisplayTests, the
/// PlateFootprint/PlateRide rubber-band primitives, BoardLayout's per-key offset grouping, Treemap
/// within-rect/non-overlap, and the small Appearance / path / colour helpers. Device-free (no Metal/GPU):
/// every type here is a plain value/enum, so it runs in CI without a renderer.
final class CoreSceneCoverageTests: XCTestCase {

    // MARK: - SceneOverlay Codable: the legacy quaternion migration (highest value)

    /// A persisted overlay whose `plateRotations` was the OLD `[String: Float]` yaw-radians form must decode
    /// to a yaw QUATERNION — `simd_quatf(angle: yaw, axis: (0,1,0)).stored` — so old plate spins survive the
    /// format change. `.stored` is `(ix, iy, iz, r)`, so a pure yaw is `(0, sin(y/2), 0, cos(y/2))`.
    func testLegacyYawRotationMigratesToQuaternion() throws {
        let yaw: Float = 1.2
        let json = Data(#"{"version":1,"plateRotations":{"core":1.2}}"#.utf8)
        let o = try JSONDecoder().decode(SceneOverlay.self, from: json)
        let q = try XCTUnwrap(o.plateRotations["core"], "legacy yaw must migrate, not drop")
        let expected = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0)).stored
        XCTAssertEqual(q.x, expected.x, accuracy: 1e-5)
        XCTAssertEqual(q.y, expected.y, accuracy: 1e-5)
        XCTAssertEqual(q.z, expected.z, accuracy: 1e-5)
        XCTAssertEqual(q.w, expected.w, accuracy: 1e-5)
        // Concretely a yaw-only quaternion: imag is (0, sin(y/2), 0), real is cos(y/2).
        XCTAssertEqual(q.x, 0, accuracy: 1e-5)
        XCTAssertEqual(q.y, sin(yaw / 2), accuracy: 1e-5)
        XCTAssertEqual(q.z, 0, accuracy: 1e-5)
        XCTAssertEqual(q.w, cos(yaw / 2), accuracy: 1e-5)
        // It must be a unit quaternion (rebuildable without renormalisation surprises).
        XCTAssertEqual(simd_length(q), 1, accuracy: 1e-5)
    }

    /// The CURRENT `[String: SIMD4]` quaternion form decodes verbatim — the migration path is for legacy data
    /// only and must NOT re-interpret an already-quaternion value as a scalar yaw.
    func testQuaternionRotationsDecodeVerbatim() throws {
        var o = SceneOverlay()
        o.plateRotations = ["m": SIMD4<Float>(0.1, 0.2, 0.3, 0.9276)]   // ~unit
        let back = try JSONDecoder().decode(SceneOverlay.self, from: try JSONEncoder().encode(o))
        let q = try XCTUnwrap(back.plateRotations["m"])
        XCTAssertEqual(q.x, 0.1, accuracy: 1e-5)
        XCTAssertEqual(q.y, 0.2, accuracy: 1e-5)
        XCTAssertEqual(q.z, 0.3, accuracy: 1e-5)
        XCTAssertEqual(q.w, 0.9276, accuracy: 1e-5)
    }

    /// Tolerant decode: an overlay JSON missing the newer keys loads with empty defaults rather than failing
    /// (a hard failure would silently reset the user's whole overlay). Existing data (groups) is preserved.
    func testTolerantDecodeMissingNewerKeysKeepsDefaults() throws {
        let json = Data(#"{"version":1,"groups":[{"id":"group:1","name":"Keep","members":["file:a.swift"]}]}"#.utf8)
        let o = try JSONDecoder().decode(SceneOverlay.self, from: json)
        // The one present key survives intact…
        XCTAssertEqual(o.groups.map(\.id), ["group:1"])
        XCTAssertEqual(o.groups.first?.members, ["file:a.swift"])
        // …and every newer key defaults to empty (not reset-to-nil-overlay).
        XCTAssertTrue(o.slabs.isEmpty)
        XCTAssertTrue(o.plateOffsets.isEmpty)
        XCTAssertTrue(o.plateRotations.isEmpty)
        XCTAssertTrue(o.plateShapes.isEmpty)
        XCTAssertTrue(o.excludedDirs.isEmpty)
        XCTAssertTrue(o.includedDirs.isEmpty)
        XCTAssertTrue(o.basePins.isEmpty)
        XCTAssertEqual(o.version, 1)
    }

    /// Round-trip (encode → decode) of a non-empty overlay across the newer collections: basePins,
    /// includedDirs, excludedDirs, slabs, plateShapes. Equatable conformance pins value identity.
    func testNonEmptyOverlayRoundTrips() throws {
        var o = SceneOverlay()
        o.basePins = ["src/a.swift": "base:core", "src/b.swift": "base:io"]
        o.includedDirs = [".github"]
        o.excludedDirs = ["vendor", "node_modules"]
        o.plateShapes = ["base:core": .rect, "base:io": .circle]
        o.slabs = [Slab(id: "slab:1", name: "Zone", rule: GroupRule(under: "src/"),
                        members: ["file:src/x.swift"], colorHex: "#112233", order: 2,
                        centerX: 5, centerZ: -7, radius: 9)]
        let back = try JSONDecoder().decode(SceneOverlay.self, from: try JSONEncoder().encode(o))
        XCTAssertEqual(back, o, "non-empty overlay must survive a Codable round-trip unchanged")
        // Spot-check a couple of fields explicitly (not just Equatable) so a broken field is legible.
        XCTAssertEqual(back.basePins["src/a.swift"], "base:core")
        XCTAssertEqual(back.plateShapes["base:io"], .circle)
        XCTAssertEqual(back.slabs.first?.radius, 9)
        XCTAssertEqual(back.excludedDirs, ["vendor", "node_modules"])
    }

    // MARK: - NodeID canonical vocabulary

    /// `NodeID.of(_:)` for EVERY `HoverTarget` case → its exact canonical string. The single place a board
    /// pick is translated into the graph's vocabulary; a drift here desyncs selection/links/MCP.
    func testNodeIDOfCoversEveryHoverTarget() {
        let f = FunctionSymbol(name: "run", filePath: "app/Main.swift", startLine: 1, endLine: 9,
                               kind: .entry, isAsync: false, isExported: true)
        XCTAssertEqual(NodeID.of(.function(f)), "fn:app/Main.swift#run#0")
        XCTAssertEqual(NodeID.of(.file("a/b.swift")), "file:a/b.swift")
        XCTAssertEqual(NodeID.of(.package(module: "React", external: true, importers: 3)), "pkg:React")
        XCTAssertEqual(NodeID.of(.channel(.network)), "ch:network")
        XCTAssertEqual(NodeID.of(.base("base:src/core")), "base:src/core")   // base ids pass through verbatim
    }

    /// The dual-vocabulary trap that bit drag-arm (see GestureDispatchTests / the slabs hoverID fix): a
    /// function's canonical NodeID carries the `fn:` prefix, but its `hoverID` does NOT — they must differ,
    /// so code that needs the canonical id can never accidentally pass the raw hoverID.
    func testNodeIDvsHoverIDDualVocabularyForFunctions() {
        let f = FunctionSymbol(name: "run", filePath: "app/Main.swift", startLine: 1, endLine: 9,
                               kind: .entry, isAsync: false, isExported: true)
        let target = HoverTarget.function(f)
        XCTAssertEqual(NodeID.of(target), "fn:app/Main.swift#run#0")
        XCTAssertEqual(target.hoverID, "app/Main.swift#run#0")
        XCTAssertNotEqual(NodeID.of(target), target.hoverID, "fn: prefix is exactly the gap")
        XCTAssertEqual(NodeID.of(target), "fn:" + target.hoverID)
        // The other strata cases share one identity in both vocabularies (only functions diverge).
        XCTAssertEqual(NodeID.of(.file("x.swift")), HoverTarget.file("x.swift").hoverID)
        XCTAssertEqual(NodeID.of(.channel(.storage)), HoverTarget.channel(.storage).hoverID)
    }

    /// The `NodeID` builder helpers emit exactly the documented prefixes.
    func testNodeIDHelperPrefixes() {
        XCTAssertEqual(NodeID.dir("src/core"), "dir:src/core")
        XCTAssertEqual(NodeID.file("src/a.swift"), "file:src/a.swift")
        XCTAssertEqual(NodeID.function("f.swift#foo#2"), "fn:f.swift#foo#2")
        XCTAssertEqual(NodeID.module("Foundation"), "pkg:Foundation")
        XCTAssertEqual(NodeID.channel(.timer), "ch:timer")
    }

    // MARK: - Glossary look constants

    /// Pin the look-defining constants and the strata-anchor invariant. These are the numbers decision #14
    /// says must not drift silently across the native + future web renderer; only `boardSize` /
    /// `resistorBandCount` are touched elsewhere, the rest are unguarded here.
    func testGlossaryLookConstantsAndStrataInvariants() {
        XCTAssertEqual(Glossary.boardSize, 24)
        XCTAssertEqual(Glossary.undergroundDepth, 6)
        XCTAssertEqual(Glossary.skyHeight, 9)
        XCTAssertEqual(Glossary.heightPerLOC, 0.02, accuracy: 1e-6)
        XCTAssertEqual(Glossary.minFuncHeight, 0.2, accuracy: 1e-6)
        XCTAssertEqual(Glossary.maxFuncHeight, 5.0, accuracy: 1e-6)
        XCTAssertEqual(Glossary.packageHeight, 1.4, accuracy: 1e-6)
        XCTAssertEqual(Glossary.resistorBandCount, 4)
        XCTAssertEqual(Glossary.resistorRadiusFrac, 0.32, accuracy: 1e-6)
        // The two hashed palettes have fixed sizes the band/district hash mod against.
        XCTAssertEqual(Glossary.resistorPalette.count, 10, "resistor digits 0…9")
        XCTAssertEqual(Glossary.districtPalette.count, 7)
        // Strata invariant: every sky channel anchor sits at exactly skyHeight; the network color matches
        // its channelColor (single source of truth for the look).
        for ch in [ExternalChannel.userEvent, .network, .storage, .console, .timer] {
            XCTAssertEqual(Glossary.skyAnchorPosition(ch).y, Glossary.skyHeight, accuracy: 1e-6,
                           "\(ch) anchor must hang at sky height")
        }
        XCTAssertEqual(Glossary.packageColor("Foundation"), Glossary.resistorBands("Foundation").first)
    }

    // MARK: - FileSignal low-signal patterns (gaps not in NoiseDisplayTests)

    /// Low-signal patterns NoiseDisplayTests does not exercise: the remaining lockfiles, the `.g.dart` /
    /// `.min.mjs` suffixes, and the `.bundle.` infix — plus the asset-size threshold boundary (the rule is
    /// strictly `loc > assetLOCThreshold`).
    func testFileSignalAdditionalLowSignalPatterns() {
        for p in ["pnpm-lock.yaml", "bun.lockb", "deno.lock", "composer.lock", "Gemfile.lock",
                  "poetry.lock", "Pipfile.lock", "flake.lock", "Podfile.lock", "packages.lock.json",
                  "model.g.dart", "app/vendor.min.mjs", "dist/app.bundle.js", "styles/reset.css"] {
            XCTAssertTrue(FileSignal.isLowSignal(p), "\(p) should be low-signal")
        }
        // The asset-size rule is a strict `>` on assetLOCThreshold (150): exactly at the threshold stays
        // full-size, one line over flips to low-signal.
        XCTAssertEqual(FileSignal.assetLOCThreshold, 150)
        XCTAssertFalse(FileSignal.isLowSignal(path: "data/cfg.json", loc: FileSignal.assetLOCThreshold))
        XCTAssertTrue(FileSignal.isLowSignal(path: "data/cfg.json", loc: FileSignal.assetLOCThreshold + 1))
        // A non-asset extension is never size-dampened, however large.
        XCTAssertFalse(FileSignal.isLowSignal(path: "server/main.rs", loc: 9000))
    }

    // MARK: - PlateTransformer: footprint membership + ride transforms

    /// `PlateFootprint` pads the plate Rect by the SSOT `margin` (3) on every side; `contains` is an
    /// inclusive padded-rect test, and `bounds` exposes the exact 4-field tuple the renderer API expects.
    func testPlateFootprintMarginContainsAndBounds() {
        XCTAssertEqual(PlateFootprint.margin, 3)
        // A 10×10 plate at (0,0) → padded to [-3, 13] on both axes.
        let foot = PlateFootprint(rect: Rect(x: 0, z: 0, w: 10, d: 10))
        let b = foot.bounds
        XCTAssertEqual(b.minX, -3); XCTAssertEqual(b.maxX, 13)
        XCTAssertEqual(b.minZ, -3); XCTAssertEqual(b.maxZ, 13)
        // Membership is the inscribed DISC (centre (5,5), r = 8), not the full rect — so the slab's own
        // footprint is carried on a drag but the rect CORNERS (which reach into neighbour islands) are not.
        XCTAssertTrue(foot.contains(5, 5), "centre belongs")
        XCTAssertTrue(foot.contains(5, 13), "on the disc edge along an axis is inclusive")   // dist 8 == r
        XCTAssertTrue(foot.contains(-3, 5), "the other axis edge too")
        XCTAssertFalse(foot.contains(-3, 13), "a bounding-rect CORNER is NOT on the plate — the disc excludes it (the vicinity-grab fix)")
        XCTAssertFalse(foot.contains(13, 13), "…nor the opposite corner")
        XCTAssertFalse(foot.contains(5, 13.1), "just beyond the disc edge")
    }

    /// `PlateRide` moves only the points whose ORIGINAL XZ lies inside the footprint (the build's
    /// "a glyph belongs to at most one plate" rule); a point outside is left byte-identical. A glow rides
    /// POSITION only — its radius is preserved.
    func testPlateRideMovesInsideLeavesOutside() {
        let foot = PlateFootprint(rect: Rect(x: 0, z: 0, w: 10, d: 10))   // padded [-3,13]
        let shift = translationMatrix(SIMD3<Float>(100, 0, 0))            // move +100 in X
        // plateRidePoint applies the matrix exactly.
        let moved = plateRidePoint(shift, SIMD3<Float>(5, 2, 5))
        XCTAssertEqual(moved.x, 105, accuracy: 1e-5)
        XCTAssertEqual(moved.y, 2, accuracy: 1e-5)
        XCTAssertEqual(moved.z, 5, accuracy: 1e-5)
        // Segment: endpoint a (inside) rides; endpoint b (outside) stays.
        let seg = LineSeg(a: SIMD3<Float>(5, 0, 5), b: SIMD3<Float>(50, 0, 50), color: SIMD3<Float>(1, 0, 0))
        let ridden = PlateRide.segment(seg, in: foot, by: shift)
        XCTAssertEqual(ridden.a.x, 105, accuracy: 1e-5, "inside endpoint moved")
        XCTAssertEqual(ridden.b.x, 50, accuracy: 1e-5, "outside endpoint untouched")
        XCTAssertEqual(ridden.color, seg.color, "colour preserved")
        // Glow inside: position rides, radius (w) preserved; glow outside: returned unchanged.
        let inGlow = PlateGlow(posRadius: SIMD4<Float>(5, 0, 5, 2.5), color: SIMD4<Float>(1, 1, 1, 1))
        let rgIn = PlateRide.glow(inGlow, in: foot, by: shift)
        XCTAssertEqual(rgIn.posRadius.x, 105, accuracy: 1e-5)
        XCTAssertEqual(rgIn.posRadius.w, 2.5, accuracy: 1e-5, "radius is preserved, only position rides")
        let outGlow = PlateGlow(posRadius: SIMD4<Float>(50, 0, 50, 2.5), color: SIMD4<Float>(1, 1, 1, 1))
        XCTAssertEqual(PlateRide.glow(outGlow, in: foot, by: shift).posRadius.x, 50, accuracy: 1e-5)
    }

    // MARK: - BoardLayout: per-key offset grouping (auto bases + slab zones)

    /// `baseFileOffsets` groups by plate key: every file's FINAL spot (global treemap + offset) lands within
    /// its own base's island, so files of one base cluster together and the two bases are spatially separated.
    func testBaseFileOffsetsGroupFilesPerBase() throws {
        let repo = RepoModel(root: "/r", files: [
            FileEntry(path: "a/x.swift", loc: 50, bytes: 500),
            FileEntry(path: "a/y.swift", loc: 50, bytes: 500),
            FileEntry(path: "b/p.swift", loc: 50, bytes: 500),
            FileEntry(path: "b/q.swift", loc: 50, bytes: 500),
        ])
        let baseByFile = ["a/x.swift": "base:A", "a/y.swift": "base:A",
                          "b/p.swift": "base:B", "b/q.swift": "base:B"]
        let offs = try XCTUnwrap(BoardLayout.baseFileOffsets(repo: repo, baseByFile: baseByFile))
        XCTAssertEqual(Set(offs.keys), Set(repo.files.map(\.path)), "every file is placed")
        let global = BoardLayout.treemapCenters(repo: repo)
        func finalPos(_ p: String) -> SIMD2<Float> { (global[p] ?? .zero) + (offs[p] ?? .zero) }
        // Intra-base spread is far smaller than inter-base spread → the files are grouped by key.
        let withinA = simd_distance(finalPos("a/x.swift"), finalPos("a/y.swift"))
        let withinB = simd_distance(finalPos("b/p.swift"), finalPos("b/q.swift"))
        let centerA = (finalPos("a/x.swift") + finalPos("a/y.swift")) / 2
        let centerB = (finalPos("b/p.swift") + finalPos("b/q.swift")) / 2
        let between = simd_distance(centerA, centerB)
        XCTAssertGreaterThan(between, max(withinA, withinB) * 2,
                             "the two islands are separated far more than members within an island")
    }

    /// A slab key with an explicit free-zone packs its files into a DISC at the zone's centre (independent of
    /// folder), while a co-existing auto-base's files group elsewhere. The zone radius is a MINIMUM — the
    /// island grows to its content radius when the global-density boxes need more room (files never scale
    /// to fill the zone). Asserts the centroid sits at the zone centre and files land inside the EFFECTIVE disc.
    func testBaseFileOffsetsPackSlabFilesWithinZone() throws {
        let repo = RepoModel(root: "/r", files: [
            FileEntry(path: "feat/a.swift", loc: 30, bytes: 300),
            FileEntry(path: "feat/b.swift", loc: 30, bytes: 300),
            FileEntry(path: "feat/c.swift", loc: 30, bytes: 300),
            FileEntry(path: "core/x.swift", loc: 30, bytes: 300),
            FileEntry(path: "core/y.swift", loc: 30, bytes: 300),
        ])
        let baseByFile = ["feat/a.swift": "slab:1", "feat/b.swift": "slab:1", "feat/c.swift": "slab:1",
                          "core/x.swift": "base:core", "core/y.swift": "base:core"]
        let zoneCenter = SIMD2<Float>(40, -25)
        let zoneRadius: Float = 8
        let offs = try XCTUnwrap(BoardLayout.baseFileOffsets(
            repo: repo, baseByFile: baseByFile,
            slabZones: ["slab:1": SlabZone(center: zoneCenter, radius: zoneRadius)]))
        let global = BoardLayout.treemapCenters(repo: repo)
        func finalPos(_ p: String) -> SIMD2<Float> { (global[p] ?? .zero) + (offs[p] ?? .zero) }
        let slabFiles = ["feat/a.swift", "feat/b.swift", "feat/c.swift"]
        // The EFFECTIVE island radius: the user zone as a floor, grown to hold the content at global density.
        let unit = BoardScene.unitArea(totalLoc: repo.files.reduce(0) { $0 + $1.loc })
        let effR = max(zoneRadius, BoardScene.discContentRadius(slabFiles.map { ($0, 30) }, unitArea: unit))
        // Every slab file packs inside the effective disc (discPack keeps centres within radius·0.9).
        for p in slabFiles {
            XCTAssertLessThanOrEqual(simd_distance(finalPos(p), zoneCenter), effR,
                                     "\(p) packs inside its slab island")
        }
        // Their centroid sits essentially at the zone centre (the disc is centred there).
        let centroid = slabFiles.map(finalPos).reduce(SIMD2<Float>(0, 0), +) / Float(slabFiles.count)
        XCTAssertEqual(centroid.x, zoneCenter.x, accuracy: effR)
        XCTAssertEqual(centroid.y, zoneCenter.y, accuracy: effR)
        // The auto-base files are NOT pulled into the slab zone (grouped separately by key).
        XCTAssertGreaterThan(simd_distance(finalPos("core/x.swift"), zoneCenter), zoneRadius,
                             "auto-base files stay out of the slab zone")
    }

    /// The grammar invariant behind "moving a file must not resize it": a box's side is √LOC at the
    /// repo-global density — the SAME side whether it packs on a tiny slab or a huge one. The disc radius
    /// only SPREADS the boxes; it never sizes them.
    func testDiscPackSizesAreZoneIndependent() {
        let unit = BoardScene.unitArea(totalLoc: 40_000)   // dense enough that neither side hits the clamps
        let files = [(path: "a", loc: 100), (path: "b", loc: 25)]
        let small = BoardScene.discPack(files, center: .zero, radius: 3, unitArea: unit)
        let big = BoardScene.discPack(files, center: SIMD2<Float>(50, 0), radius: 30, unitArea: unit)
        XCTAssertEqual(small["a"]!.w, big["a"]!.w, accuracy: 1e-5, "same file, same size — the zone only spreads")
        XCTAssertEqual(small["b"]!.w, big["b"]!.w, accuracy: 1e-5)
        XCTAssertEqual(big["a"]!.w / big["b"]!.w, 2, accuracy: 1e-4, "side ∝ √LOC (100 vs 25 LOC → 2×)")
    }

    /// The slab's content floor: little content needs little room; lots of content grows the island.
    func testDiscContentRadiusScalesWithContent() {
        let unit = BoardScene.unitArea(totalLoc: 40_000)   // a dense repo → small per-file boxes
        let one = [(path: "f", loc: 100)]
        XCTAssertLessThan(BoardScene.discContentRadius(one, unitArea: unit), 3, "one small file needs little room")
        let many = (0..<200).map { (path: "f\($0)", loc: 100) }
        XCTAssertGreaterThan(BoardScene.discContentRadius(many, unitArea: unit),
                             BoardScene.discContentRadius(one, unitArea: unit) * 5,
                             "the island's floor scales with what it holds")
    }

    // MARK: - Treemap: cells stay within the input rect and don't overlap

    /// A flat directory of sibling files squarifies into cells that all sit INSIDE the input rect and never
    /// overlap pairwise — the geometric soundness the determinism tests assume but don't assert.
    func testTreemapCellsWithinRectAndNonOverlapping() {
        let files = (0..<8).map { FileEntry(path: "dir/f\($0).swift", loc: (1 + $0) * 20, bytes: 1000) }
        let rect = Rect(x: -6, z: -4, w: 12, d: 8)
        let (cells, _) = TreemapLayout.compute(files: files, rect: rect)
        XCTAssertEqual(cells.count, files.count, "one cell per file")
        let eps: Float = 1e-3
        for (f, r) in cells {
            XCTAssertGreaterThanOrEqual(r.x, rect.x - eps, "\(f.path) left inside")
            XCTAssertGreaterThanOrEqual(r.z, rect.z - eps, "\(f.path) top inside")
            XCTAssertLessThanOrEqual(r.x + r.w, rect.x + rect.w + eps, "\(f.path) right inside")
            XCTAssertLessThanOrEqual(r.z + r.d, rect.z + rect.d + eps, "\(f.path) bottom inside")
            XCTAssertGreaterThan(r.w, 0); XCTAssertGreaterThan(r.d, 0)
        }
        // Pairwise non-overlap (touching edges are fine; only positive-area overlap is a bug).
        for i in 0..<cells.count {
            for j in (i + 1)..<cells.count {
                let a = cells[i].1, b = cells[j].1
                let overlapX = min(a.x + a.w, b.x + b.w) - max(a.x, b.x)
                let overlapZ = min(a.z + a.d, b.z + b.d) - max(a.z, b.z)
                XCTAssertFalse(overlapX > eps && overlapZ > eps,
                               "cells \(cells[i].0.path) and \(cells[j].0.path) overlap")
            }
        }
    }

    // MARK: - Small pure helpers: Appearance, BoardLayout.groupColor, PathDisplay

    /// `MaterialFinish.sheen` is the clearcoat multiplier baked into the shader uniform — pin each value, and
    /// the studio background's fogMax (the default environment). Plus `BoardLayout.groupColor`: a valid
    /// `#RRGGBB` decodes to exact normalised RGB, and a nil hex falls back to a STABLE id-hashed colour (no
    /// per-process seed). And the `pathParentOrRoot` / `pathFileName` "·root" convention.
    func testAppearancePathAndColourHelpers() {
        // Material finish sheen lobe.
        XCTAssertEqual(MaterialFinish.matte.sheen, 0.04, accuracy: 1e-6)
        XCTAssertEqual(MaterialFinish.satin.sheen, 0.16, accuracy: 1e-6)
        XCTAssertEqual(MaterialFinish.glossy.sheen, 0.45, accuracy: 1e-6)
        XCTAssertEqual(BackgroundStyle.studio.environment.fogMax, 0.32, accuracy: 1e-6)
        XCTAssertEqual(BackgroundStyle.allCases.count, 4)

        // groupColor: hex parse is exact (0xFF→1.0, 0x88→0.533…, 0x00→0).
        let c = BoardLayout.groupColor("#FF8800", "group:any")
        XCTAssertEqual(c.x, 1.0, accuracy: 1e-6)
        XCTAssertEqual(c.y, Float(0x88) / 255, accuracy: 1e-6)
        XCTAssertEqual(c.z, 0.0, accuracy: 1e-6)
        // A leading "#" is optional; bad/short hex falls through to the stable id hash.
        XCTAssertEqual(BoardLayout.groupColor("ff8800", "x"), c)
        XCTAssertEqual(BoardLayout.groupColor(nil, "group:42"), BoardLayout.groupColor(nil, "group:42"),
                       "nil hex → deterministic id-hashed colour (stable across calls)")
        XCTAssertNotEqual(BoardLayout.groupColor(nil, "group:42"), BoardLayout.groupColor(nil, "group:99"),
                          "different ids → distinguishable fallback colours")

        // Path "·root" convention shared by the hover cards.
        XCTAssertEqual("src/app/Main.swift".pathParentOrRoot, "src/app")
        XCTAssertEqual("src/app/Main.swift".pathFileName, "Main.swift")
        XCTAssertEqual("README.md".pathParentOrRoot, "·root", "top-level file → ·root")
        XCTAssertEqual("README.md".pathFileName, "README.md")
    }
}
