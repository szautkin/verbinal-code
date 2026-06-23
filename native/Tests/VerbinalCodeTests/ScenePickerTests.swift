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
        XCTAssertGreaterThan(all.count, 5, "a full-screen marquee should catch the visible files")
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
}
