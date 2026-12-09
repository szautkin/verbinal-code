// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import Metal
import simd
@testable import VerbinalCode

/// The Blueprint layer's devnion: the architect with a pointer stick — its own figure, on the plan's parts only.
@MainActor
final class ArchitectDevnionTests: XCTestCase {

    func testTheArchitectHasAStickAndACapAndNoLaptop() {
        let mesh = PersonMesh.makePresenter()
        let parts = Set(mesh.vertices.map { Int($0.part) })
        XCTAssertTrue(parts.isSuperset(of: [0, 1, 2, 3, 4, 7, 8, 9, 10]), "body, glasses, stick, cap, tip: \(parts)")
        XCTAssertTrue(parts.isDisjoint(with: [5, 6]), "no laptop")
        let b = PersonMesh.presenterBounds
        for v in mesh.vertices {
            let p = v.position
            let inside = p.x >= b.min.x - 0.001 && p.y >= b.min.y - 0.001 && p.z >= b.min.z - 0.001
                && p.x <= b.max.x + 0.001 && p.y <= b.max.y + 0.001 && p.z <= b.max.z + 0.001
            XCTAssertTrue(inside, "\(p) inside the stated bounds")
        }
        let tip = mesh.vertices.filter { $0.part == 10 }.map(\.position).max { $0.y < $1.y } ?? .zero
        XCTAssertGreaterThan(tip.y, 1.2, "the stick is raised above the cap — it reads from any side")
        XCTAssertGreaterThan(tip.z, 0.3, "…and points ahead of the body (0.12)")
    }

    /// A board with three blueprint parts on one foundation and some code: architects walk the parts, developers the code.
    private func board() -> BuiltBoard {
        var picks: [PickEntry] = []
        for (i, x) in [Float(-6), 0, 6].enumerated() {
            picks.append(PickEntry(shape: .octagon, local: i, count: 1, mn: SIMD3(x - 2, 0.98, -2), mx: SIMD3(x + 2, 1.12, 2),
                                   target: .base(BlueprintProjection.slabID("part\(i)"))))
        }
        for i in 0..<10 {
            picks.append(PickEntry(shape: .prism, local: i, count: 1, mn: SIMD3(Float(i), 0, 20), mx: SIMD3(Float(i) + 0.8, 2, 20.8),
                                   target: .file("f\(i).swift")))
        }
        var b = BuiltBoard(instancesByClass: [:], picks: picks, fileRegions: [], dirRegions: [])
        b.plateBounds = ["container:core": Rect(x: -10, z: -4, w: 20, d: 8), "base:code": Rect(x: 0, z: 19, w: 11, d: 3)]
        return b
    }

    func testArchitectsWalkThePlanAndDevelopersTheCode() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let people = try XCTUnwrap(PeopleSystem(device: device, ringSize: 1))
        people.setBoardTargets(board())
        people.setWanderers(4, now: 0)
        XCTAssertEqual(people.architectCountForTest, 0, "the code's walkers are developers")
        XCTAssertGreaterThan(people.walkerCountForTest, 0)

        people.setArchitectMode(true)
        XCTAssertEqual(people.walkerCountForTest, 0, "switching layers sends the developers home")
        people.setWanderers(4, now: 1)
        XCTAssertGreaterThan(people.walkerCountForTest, 0)
        XCTAssertEqual(people.architectCountForTest, people.walkerCountForTest, "on the plan, every walker is an architect")
        for i in 0..<people.walkerCountForTest {
            let t = try XCTUnwrap(people.walkerTarget(i))
            XCTAssertLessThan(abs(t.y), 2.0, "an architect stands on a part (z within the parts' slabs), not by the code: \(t)")
            XCTAssertLessThan(abs(t.x), 8.0)
        }
    }

    /// Art review: the architect, close up, in the open — eyeball /tmp/verbinal-architect.png.
    func testTheArchitectOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap
        renderer.setOverlays([baseplate])
        renderer.setScene(BuiltBoard(instancesByClass: [:], picks: [], fileRegions: [], dirRegions: []))
        renderer.spawnTestPerson(at: SIMD3<Float>(0, 0, 0), yaw: 0, now: 0, architect: true)
        camera.target = SIMD3<Float>(0.3, 1.0, 0.3); camera.distance = 4.2; camera.elevation = 0.22; camera.azimuth = 0.45
        let w = 900, h = 760
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        for (name, az) in [("front", Float(0.45)), ("side", Float(1.5))] {
            camera.azimuth = az
            renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), peopleNow: 2.0)
            if let png = ImageExport.pngData(from: tex) { try png.write(to: URL(fileURLWithPath: "/tmp/verbinal-architect-\(name).png")) }
        }
        XCTAssertTrue(renderer.hasDevnions)
    }
}
