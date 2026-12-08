import XCTest
import CoreGraphics
import simd
@testable import VerbinalCode

/// Device-free unit tests for `ScenePicker` — the pure ray-OBB / marquee / hover / bbox math. These run on
/// ANY machine (no MetalContext, no XCTSkip): the picking logic is exercised directly, so a regression in
/// the hit test is caught even without a GPU. The GPU-gated `RenderSnapshotTests` still validate the same
/// behaviour end-to-end through `Renderer`'s forwarding API + the render path.
final class ScenePickerTests: XCTestCase {

    /// A surface element wins over the module plate slab it rides: the plate is a BACKDROP pick whose loose
    /// AABB covers the file, but `pick` yields the backdrop to ANY non-backdrop element on it. (Mirrors
    /// RenderSnapshotTests.testRotatedPlateFunctionPickBeatsPlate, here without Metal.)
    func testRayOBBPickBeatsLoosePlate() {
        // A big plate slab (backdrop) spanning the whole footprint, low and flat.
        let plate = PickEntry(shape: .octagon, local: 0, count: 1,
                              mn: SIMD3<Float>(-10, 0, -10), mx: SIMD3<Float>(10, 0.4, 10),
                              target: .file("plate"), backdrop: true)
        // A small file box sitting ON the plate (non-backdrop), well inside the slab footprint.
        let file = PickEntry(shape: .prism, local: 1, count: 1,
                             mn: SIMD3<Float>(-1, 0, -1), mx: SIMD3<Float>(1, 2, 1),
                             target: .file("a.swift"))
        let picker = ScenePicker(picks: [plate, file])
        // A straight-down ray through the file's column hits both the file and the plate slab beneath it;
        // the file (surface element) must win, not the plate (backdrop fallback).
        let hit = picker.pick(origin: SIMD3<Float>(0, 100, 0), dir: SIMD3<Float>(0, -1, 0))
        guard case .file(let p)? = hit else { return XCTFail("expected the file, got \(String(describing: hit))") }
        XCTAssertEqual(p, "a.swift", "the ray resolves to the surface file, not the plate slab beneath it")
    }

    /// The exact ray-OBB test: a SMALL function beside a BIG one on a ROTATED plate stays pickable — the big
    /// box's loose AABB balloons over the small one under a tilt, but each pick's TRUE oriented box is tested,
    /// so a ray through the small box resolves to IT. (Mirrors testRotatedPlateSmallFunctionStaysPickable.)
    func testRayOBBExactBoxNotLooseAABB() {
        let q = simd_quatf(angle: .pi / 4, axis: SIMD3<Float>(1, 0, 0))   // hard tilt about X
        let center = SIMD3<Float>(0, 1, 0)                                // plate centre the rotation pivots about
        let R = rotationMatrix(q)
        let about = translationMatrix(center) * R * translationMatrix(-center)   // rotate-about-centre
        let inv = about.inverse

        // Two un-rotated local boxes side by side on the plate: a tall BIG one and a SMALL one beside it.
        func obbPick(localMn: SIMD3<Float>, localMx: SIMD3<Float>, local: Int, name: String) -> PickEntry {
            // Loose WORLD AABB = the rotated corners' axis-aligned bound (what balloons under a tilt).
            var wmn = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
            var wmx = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
            for cx in [localMn.x, localMx.x] { for cy in [localMn.y, localMx.y] { for cz in [localMn.z, localMx.z] {
                let w = about * SIMD4<Float>(cx, cy, cz, 1)
                wmn = simd_min(wmn, SIMD3<Float>(w.x, w.y, w.z)); wmx = simd_max(wmx, SIMD3<Float>(w.x, w.y, w.z))
            }}}
            let fn = FunctionSymbol(name: name, filePath: "app/page.tsx", startLine: 1, endLine: 8,
                                    kind: .pure, isAsync: false, isExported: false)
            return PickEntry(shape: .prism, local: local, count: 1, mn: wmn, mx: wmx, target: .function(fn),
                             obb: PickOBB(inv: inv, mn: localMn, mx: localMx))
        }
        let big = obbPick(localMn: SIMD3<Float>(-3, 0, -3), localMx: SIMD3<Float>(3, 9, 3), local: 0, name: "ProblemPage")
        let small = obbPick(localMn: SIMD3<Float>(4, 0, -1), localMx: SIMD3<Float>(6, 1.5, 1), local: 1, name: "tiny")
        let picker = ScenePicker(picks: [big, small])

        // Aim perpendicular to the TILTED plate, through the small box's rotated centre (a realistic eye ray
        // where the small box is actually visible). The exact OBB test must resolve to "tiny", not the big
        // neighbour whose loose AABB also contains this point under the tilt.
        let localCenter = (SIMD3<Float>(4, 0, -1) + SIMD3<Float>(6, 1.5, 1)) * 0.5
        let wc4 = about * SIMD4<Float>(localCenter, 1)
        let wc = SIMD3<Float>(wc4.x, wc4.y, wc4.z)
        let n = simd_normalize(q.act(SIMD3<Float>(0, 1, 0)))
        let hit = picker.pick(origin: wc + n * 100, dir: -n)
        guard case .function(let hf)? = hit else { return XCTFail("expected a function, got \(String(describing: hit))") }
        XCTAssertEqual(hf.name, "tiny", "a ray through the small box picks IT via the exact OBB, not the big neighbour")
    }

    /// The OBB-true-centre fix for marquee + hover: on a ROTATED plate a pick's LOOSE axis-aligned AABB
    /// centre `(mn+mx)*0.5` is displaced off the shape, so the marquee membership point and the hover-card
    /// anchor must be taken from the stored OBB (the un-rotated box's centre mapped back to world via
    /// `obb.inv.inverse`), exactly as `pickIndex` does for the hit test — NOT from the loose AABB centre.
    /// Builds a pick whose loose AABB is deliberately offset from its OBB box (the real ballooned-bound case)
    /// and proves both queries resolve to the TRUE centre and reject the loose one.
    func testMarqueeAndHoverUseOBBTrueCenterNotLooseAABB() {
        let q = simd_quatf(angle: .pi / 4, axis: SIMD3<Float>(1, 0, 0))   // hard tilt about X
        let pivot = SIMD3<Float>(0, 1, 0)
        let R = translationMatrix(pivot) * rotationMatrix(q) * translationMatrix(-pivot)   // rotate-about-centre
        let inv = R.inverse

        // The pick's TRUE (un-rotated) box, off the pivot so the rotation actually moves its centre.
        let localMn = SIMD3<Float>(2, 0, -1), localMx = SIMD3<Float>(6, 2, 1)
        let localCenter = (localMn + localMx) * 0.5
        let tc4 = R * SIMD4<Float>(localCenter, 1)
        let trueCenter = SIMD3<Float>(tc4.x, tc4.y, tc4.z)

        // A deliberately LOOSE, asymmetric world AABB (as a big tilted neighbour balloons one) whose centre is
        // far from the true shape centre — the displaced point the old code used.
        let looseMn = SIMD3<Float>(-8, 0, -8), looseMx = SIMD3<Float>(8, 7, 4)
        let looseCenter = (looseMn + looseMx) * 0.5
        XCTAssertGreaterThan(simd_distance(SIMD3<Float>(looseCenter.x, 0, looseCenter.z),
                                           SIMD3<Float>(trueCenter.x, 0, trueCenter.z)), 1.0,
                             "the fixture's loose centre is genuinely displaced from the true centre (test is meaningful)")

        let fn = FunctionSymbol(name: "Tilted", filePath: "app/page.tsx", startLine: 1, endLine: 8,
                                kind: .pure, isAsync: false, isExported: false)
        let pick = PickEntry(shape: .prism, local: 0, count: 1, mn: looseMn, mx: looseMx,
                             target: .function(fn), obb: PickOBB(inv: inv, mn: localMn, mx: localMx))
        let picker = ScenePicker(picks: [pick])

        // A perpendicular eye ray through the rotated box's true centre (where it is actually visible) hits it.
        let n = simd_normalize(q.act(SIMD3<Float>(0, 1, 0)))
        let origin = trueCenter + n * 100, dir = -n

        let size = CGSize(width: 900, height: 650)
        let view = lookAtRH(eye: SIMD3<Float>(0, 30, 30), center: SIMD3<Float>(0, 1, 0), up: SIMD3<Float>(0, 1, 0))
        let proj = perspectiveRH(fovyRadians: .pi / 3, aspect: Float(size.width / size.height), near: 0.1, far: 200)
        let vp = proj * view

        func project(_ p: SIMD3<Float>) -> CGPoint {
            let clip = vp * SIMD4<Float>(p, 1)
            return CGPoint(x: (CGFloat(clip.x / clip.w) * 0.5 + 0.5) * size.width,
                           y: (1 - (CGFloat(clip.y / clip.w) * 0.5 + 0.5)) * size.height)
        }

        // HOVER: the card anchors at (trueCentre.xz, looseTop.y). It must match the TRUE-centre projection,
        // and must NOT match the loose-AABB-centre projection.
        let hoverTrue = project(SIMD3<Float>(trueCenter.x, looseMx.y, trueCenter.z))
        let hoverLoose = project(SIMD3<Float>(looseCenter.x, looseMx.y, looseCenter.z))
        let info = picker.hoverInfo(origin: origin, dir: dir, viewProjection: vp, viewSize: size)
        let anchor = try! XCTUnwrap(info, "the ray hits the rotated box → a hover anchor").point
        XCTAssertEqual(anchor.x, hoverTrue.x, accuracy: 0.5, "hover card anchors at the OBB true centre (x)")
        XCTAssertEqual(anchor.y, hoverTrue.y, accuracy: 0.5, "hover card anchors at the OBB true centre (y)")
        XCTAssertGreaterThan(abs(anchor.x - hoverLoose.x), 5, "…and NOT at the displaced loose-AABB centre")

        // MARQUEE: a tiny rect around the TRUE-centre projection captures the pick; one around the displaced
        // loose-centre projection does not (membership now tests the true centre).
        let canonical = NodeID.of(.function(fn))   // marquee speaks canonical NodeIDs ("fn:<symbolID>")
        let tTrue = project(trueCenter), tLoose = project(looseCenter)
        func rect(around p: CGPoint) -> CGRect { CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12) }
        XCTAssertTrue(picker.idsInScreenRect(rect(around: tTrue), viewProjection: vp, viewSize: size).contains(canonical),
                      "marquee over the TRUE centre selects the rotated pick")
        XCTAssertFalse(picker.idsInScreenRect(rect(around: tLoose), viewProjection: vp, viewSize: size).contains(canonical),
                       "marquee over the displaced loose-AABB centre does NOT — the loose centre is off-shape")
    }

    /// A group's bounding box is the union of its members' pick AABBs; an unknown id yields nil. (Mirrors
    /// testGroupBoundingBoxFromPicks.)
    func testBoundingBoxUnionAndMiss() {
        let picks = [
            PickEntry(shape: .prism, local: 0, count: 1, mn: SIMD3<Float>(-5, 0, -5), mx: SIMD3<Float>(-3, 2, -3), target: .file("a.swift")),
            PickEntry(shape: .prism, local: 1, count: 1, mn: SIMD3<Float>(3, 0, 3), mx: SIMD3<Float>(6, 4, 6), target: .file("b.swift")),
        ]
        let picker = ScenePicker(picks: picks)
        let box = picker.boundingBox(ofIDs: ["file:a.swift", "file:b.swift"])
        XCTAssertEqual(box?.min, SIMD3<Float>(-5, 0, -5))
        XCTAssertEqual(box?.max, SIMD3<Float>(6, 4, 6))
        XCTAssertNil(picker.boundingBox(ofIDs: ["file:nope"]))
    }

    /// A full-screen marquee captures the visible picks; an off-screen rect captures none; all returned ids
    /// are canonical. Uses an explicit perspective view-projection (no Camera/Metal). (Mirrors
    /// testMarqueeProjection.)
    func testMarqueeProjectionPure() {
        var picks: [PickEntry] = []
        for (i, x) in [Float(-4), 0, 4].enumerated() {
            for (j, z) in [Float(-4), 0, 4].enumerated() {
                let c = SIMD3<Float>(x, 1, z)
                picks.append(PickEntry(shape: .prism, local: i * 3 + j, count: 1,
                                       mn: c - SIMD3<Float>(1, 1, 1), mx: c + SIMD3<Float>(1, 1, 1),
                                       target: .file("f\(i)_\(j).swift")))
            }
        }
        let picker = ScenePicker(picks: picks)
        let size = CGSize(width: 900, height: 650)
        // A standard look-at framing the cluster from above-front.
        let eye = SIMD3<Float>(0, 30, 30), target = SIMD3<Float>(0, 1, 0)
        let view = lookAtRH(eye: eye, center: target, up: SIMD3<Float>(0, 1, 0))
        let proj = perspectiveRH(fovyRadians: .pi / 3, aspect: Float(size.width / size.height), near: 0.1, far: 200)
        let vp = proj * view

        let all = picker.idsInScreenRect(CGRect(x: 0, y: 0, width: 900, height: 650), viewProjection: vp, viewSize: size)
        XCTAssertEqual(all.count, 9, "a full-screen marquee catches ALL nine visible files")
        XCTAssertTrue(all.allSatisfy { $0.hasPrefix("file:") })
        let none = picker.idsInScreenRect(CGRect(x: -500, y: -500, width: 2, height: 2), viewProjection: vp, viewSize: size)
        XCTAssertTrue(none.isEmpty, "an off-screen rect catches nothing")
    }

    /// `pickAABB(forID:)` returns a single pick's world AABB by canonical NodeID; unknown id → nil.
    func testPickAABBByID() {
        let picks = [
            PickEntry(shape: .prism, local: 0, count: 1, mn: SIMD3<Float>(-2, 0, -2), mx: SIMD3<Float>(2, 3, 2), target: .file("a.swift")),
        ]
        let picker = ScenePicker(picks: picks)
        let box = picker.pickAABB(forID: "file:a.swift")
        XCTAssertEqual(box?.min, SIMD3<Float>(-2, 0, -2))
        XCTAssertEqual(box?.max, SIMD3<Float>(2, 3, 2))
        XCTAssertNil(picker.pickAABB(forID: "file:missing"))
    }

    /// `focusPoint(forID:)` returns the centre of the pick matching a raw id (file path / fn id / pkg: / ch:);
    /// unknown id → nil. Note the id form here is the RAW match key the camera-frame API uses (file path,
    /// not the "file:" NodeID — preserved verbatim from the original Renderer behaviour).
    func testFocusPointByID() {
        let fn = FunctionSymbol(name: "go", filePath: "core/a.ts", startLine: 1, endLine: 8,
                                kind: .pure, isAsync: false, isExported: true)
        let picks = [
            PickEntry(shape: .prism, local: 0, count: 1, mn: SIMD3<Float>(0, 0, 0), mx: SIMD3<Float>(2, 4, 2), target: .file("a.swift")),
            PickEntry(shape: .prism, local: 1, count: 1, mn: SIMD3<Float>(-2, 0, -2), mx: SIMD3<Float>(0, 2, 0), target: .function(fn)),
        ]
        let picker = ScenePicker(picks: picks)
        XCTAssertEqual(picker.focusPoint(forID: "a.swift"), SIMD3<Float>(1, 2, 1))   // file matched by raw path
        XCTAssertEqual(picker.focusPoint(forID: fn.id), SIMD3<Float>(-1, 1, -1))      // function matched by fn id
        XCTAssertNil(picker.focusPoint(forID: "nope"))
    }

    /// `index(forID:)` drives setSelection's GLOW and beginGlyphDrag's LIFT — both feed it `NodeID.of` ids
    /// (what `selection` stores). It must resolve a function by its canonical "fn:<id>", NOT the bare hoverID
    /// (the form that silently broke the drag-arm). Lock both directions so the two id vocabularies can't drift.
    func testIndexForIDResolvesCanonicalNotHoverID() {
        let fn = FunctionSymbol(name: "go", filePath: "core/a.ts", startLine: 1, endLine: 8,
                                kind: .pure, isAsync: false, isExported: true)
        let picker = ScenePicker(picks: [
            PickEntry(shape: .prism, local: 0, count: 1, mn: SIMD3<Float>(0, 0, 0), mx: SIMD3<Float>(2, 4, 2), target: .file("a.ts")),
            PickEntry(shape: .prism, local: 1, count: 1, mn: SIMD3<Float>(-2, 0, -2), mx: SIMD3<Float>(0, 2, 0), target: .function(fn)),
        ])
        XCTAssertNotNil(picker.index(forID: NodeID.of(.function(fn))), "lift/glow finds the function by its canonical id")
        XCTAssertNotNil(picker.index(forID: NodeID.of(.file("a.ts"))), "…and the file")
        XCTAssertNil(picker.index(forID: HoverTarget.function(fn).hoverID), "NOT by the bare hoverID — that is the bug's id")
    }

    /// Dense-cluster click-through: `pickAll` returns the ray's FULL target stack front-to-back with the
    /// island plate LAST — the source the depth cycler walks (tower ▸ box behind ▸ island).
    func testPickAllReturnsFrontToBackStackWithPlateLast() {
        let plate = PickEntry(shape: .octagon, local: 0, count: 1,
                              mn: SIMD3<Float>(-10, -0.3, -10), mx: SIMD3<Float>(10, 0, 10),
                              target: .base("base:isle"), backdrop: true)
        let tower = PickEntry(shape: .prism, local: 1, count: 1,
                              mn: SIMD3<Float>(-1, 0, -1), mx: SIMD3<Float>(1, 8, 1), target: .file("tower.ts"))
        let hidden = PickEntry(shape: .prism, local: 2, count: 1,
                               mn: SIMD3<Float>(-0.6, 0, 3), mx: SIMD3<Float>(0.6, 1.2, 4), target: .file("hidden.ts"))
        let picker = ScenePicker(picks: [plate, tower, hidden])
        // A shallow ray skimming through the tower THEN the small box behind it, then the plate.
        let o = SIMD3<Float>(0, 2.5, -12), d = simd_normalize(SIMD3<Float>(0, -0.12, 1))
        let stack = picker.pickAll(origin: o, dir: d)
        XCTAssertEqual(stack.map { NodeID.of($0) }, ["file:tower.ts", "file:hidden.ts", "base:isle"],
                       "front-most first, occluded next, the island plate last")
    }

    /// The depth cycler: repeat clicks on the same spot walk the stack and wrap; a double-click KEEPS the
    /// current target (its second event must not open the code of the shape behind); moving resets.
    func testPickCyclerWalksWrapsAndHoldsForDoubleClick() {
        var c = PickCycler()
        let o = SIMD3<Float>(0, 10, 0), d = SIMD3<Float>(0, -1, 0)
        XCTAssertEqual(c.index(origin: o, dir: d, clicks: 1, count: 3), 0, "first click → front-most")
        XCTAssertEqual(c.index(origin: o, dir: d, clicks: 1, count: 3), 1, "repeat click → the one behind")
        XCTAssertEqual(c.index(origin: o, dir: d, clicks: 2, count: 3), 1, "double-click's 2nd event HOLDS (opens what you see)")
        XCTAssertEqual(c.index(origin: o, dir: d, clicks: 1, count: 3), 2, "…walking on")
        XCTAssertEqual(c.index(origin: o, dir: d, clicks: 1, count: 3), 0, "…and wrapping")
        XCTAssertEqual(c.index(origin: SIMD3<Float>(5, 10, 0), dir: d, clicks: 1, count: 3), 0, "a new spot resets to front")
    }

    /// The pick assist: a click that would fall through to the plate still grabs the closest small glyph
    /// the ray passes near — selecting tiny glyphs in a packed cluster shouldn't need pixel aim.
    func testPickNearGrabsTheClosestSmallGlyph() {
        let tiny = PickEntry(shape: .prism, local: 0, count: 1,
                             mn: SIMD3<Float>(-0.1, 0, -0.1), mx: SIMD3<Float>(0.1, 0.4, 0.1), target: .file("tiny.ts"))
        let picker = ScenePicker(picks: [tiny])
        let down = SIMD3<Float>(0, -1, 0)
        XCTAssertEqual(picker.pickNear(origin: SIMD3<Float>(0.3, 10, 0), dir: down, inflate: 0.3).map { NodeID.of($0) },
                       "file:tiny.ts", "a near-miss within the tolerance still picks the glyph")
        XCTAssertNil(picker.pickNear(origin: SIMD3<Float>(2, 10, 0), dir: down, inflate: 0.3),
                     "a genuinely far ray picks nothing")
    }

    /// reveal_node / camera_frame on a FILE in FUNCTION view: the file has no pick of its own there — it
    /// resolves to the union of its function glyphs (focusPoint), and the reveal flash covers all of them.
    func testFileResolvesToItsFunctionGlyphsInFunctionView() {
        func fn(_ i: Int) -> FunctionSymbol {
            FunctionSymbol(name: "f\(i)", filePath: "a.ts", startLine: i, endLine: i + 5, kind: .impure, isAsync: false, isExported: true)
        }
        let picks = [
            PickEntry(shape: .prism, local: 0, count: 1, mn: SIMD3<Float>(0, 0, 0), mx: SIMD3<Float>(2, 2, 2), target: .function(fn(1))),
            PickEntry(shape: .prism, local: 1, count: 1, mn: SIMD3<Float>(4, 0, 0), mx: SIMD3<Float>(6, 2, 2), target: .function(fn(2))),
            PickEntry(shape: .prism, local: 2, count: 1, mn: SIMD3<Float>(20, 0, 20), mx: SIMD3<Float>(22, 2, 22), target: .file("other.ts")),
        ]
        let picker = ScenePicker(picks: picks)
        let p = picker.focusPoint(forID: "file:a.ts")
        XCTAssertEqual(p.map { SIMD2<Float>($0.x, $0.z) }, SIMD2<Float>(3, 1), "the file frames at its functions' union centre")
        XCTAssertEqual(picker.flashIndices(forID: "file:a.ts").sorted(), [0, 1], "…and the reveal pulses ALL its function glyphs")
        XCTAssertEqual(picker.flashIndices(forID: "file:other.ts"), [2], "a file with its own pick flashes just that")
        XCTAssertNil(picker.focusPoint(forID: "file:gone.ts"), "an absent file still resolves to nothing")
    }

    /// The forgiving file-grab: a ray that MISSES a tiny selected glyph by less than the tolerance still
    /// counts as grabbing it (the exact pick resolved to the huge plate → "moving a file dragged the slab").
    /// Only the named ids get the tolerance, and a genuinely-far ray still misses.
    func testRayHitsAnyInflatesOnlyTheNamedPicks() {
        let file = PickEntry(shape: .prism, local: 0, count: 1,
                             mn: SIMD3<Float>(-0.1, 0, -0.1), mx: SIMD3<Float>(0.1, 0.3, 0.1),
                             target: .file("tiny.ts"))
        let other = PickEntry(shape: .prism, local: 1, count: 1,
                              mn: SIMD3<Float>(5, 0, 5), mx: SIMD3<Float>(5.2, 0.3, 5.2),
                              target: .file("other.ts"))
        let picker = ScenePicker(picks: [file, other])
        let down = SIMD3<Float>(0, -1, 0)
        let nearMiss = SIMD3<Float>(0.4, 100, 0)     // 0.3 outside the box — inside the 0.6 tolerance
        XCTAssertTrue(picker.rayHitsAny(ids: ["file:tiny.ts"], origin: nearMiss, dir: down, inflate: 0.6),
                      "a near-miss within the tolerance grabs the selected file")
        XCTAssertFalse(picker.rayHitsAny(ids: ["file:other.ts"], origin: nearMiss, dir: down, inflate: 0.6),
                       "the tolerance applies per named pick — a far glyph doesn't match")
        XCTAssertFalse(picker.rayHitsAny(ids: ["file:tiny.ts"], origin: SIMD3<Float>(2, 100, 0), dir: down, inflate: 0.6),
                       "a genuinely far ray still misses")
    }

    /// BVH spatial index: on a 15,000-pick large-repo board, ray picking matches exact grid targets, respects
    /// backdrop precedence, and completes 200 hover probes in a handful of milliseconds (vs linear O(N) stalls).
    func testBVHPicksAccuratelyAndFastOn15000LargeRepoPicks() {
        var picks: [PickEntry] = []
        picks.reserveCapacity(15_001)
        // Wide backdrop plate under the entire grid.
        picks.append(PickEntry(shape: .prism, local: 0, count: 1,
                               mn: SIMD3<Float>(-10, -1, -10), mx: SIMD3<Float>(260, 0, 260),
                               target: .base("base:huge"), backdrop: true))
        let cols = 125
        for i in 0..<15_000 {
            let gx = Float(i % cols) * 2.0
            let gz = Float(i / cols) * 2.0
            picks.append(PickEntry(shape: .prism, local: i + 1, count: 1,
                                   mn: SIMD3<Float>(gx, 0, gz), mx: SIMD3<Float>(gx + 1.0, 2.0, gz + 1.0),
                                   target: .file("f\(i).cc")))
        }
        let picker = ScenePicker(picks: picks)
        let down = SIMD3<Float>(0, -1, 0)
        // Exact hit checks across grid corners and center.
        for idx in [0, 777, 7_500, 14_999] {
            let gx = Float(idx % cols) * 2.0 + 0.5
            let gz = Float(idx / cols) * 2.0 + 0.5
            let hit = picker.pickInteractive(origin: SIMD3<Float>(gx, 50, gz), dir: down)
            XCTAssertEqual(hit.map { NodeID.of($0) }, "file:f\(idx).cc")
            let stack = picker.pickAll(origin: SIMD3<Float>(gx, 50, gz), dir: down)
            XCTAssertEqual(stack.map { NodeID.of($0) }, ["file:f\(idx).cc", "base:huge"])
        }
        // Gap between cells falls through cleanly to the backdrop plate.
        let gapHit = picker.pickInteractive(origin: SIMD3<Float>(1.5, 50, 1.5), dir: down)
        XCTAssertEqual(gapHit.map { NodeID.of($0) }, "base:huge")

        // Measure 200 hover probes across 15,000 picks.
        let t0 = CFAbsoluteTimeGetCurrent()
        for k in 0..<200 {
            let gx = Float((k * 73) % cols) * 2.0 + 0.5
            let gz = Float((k * 41) % (15_000 / cols)) * 2.0 + 0.5
            _ = picker.pickInteractive(origin: SIMD3<Float>(gx, 50, gz), dir: down)
        }
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        print(String(format: "[perf] BVH 200 hover raycasts across 15,000 picks: %.2f ms", ms))
        XCTAssertLessThan(ms, 250, "200 hover raycasts over 15k picks via BVH must stay well under 250 ms")
    }
}
