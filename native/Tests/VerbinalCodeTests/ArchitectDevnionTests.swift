// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import Metal
import simd
import TestSupport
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

/// An architect stands to the plan's parts as a developer stands to the code's buildings — on a real Blueprint board,
/// at the foot of each part's hologram (it used to stand on top of it, a speck in the air).
@MainActor
final class ArchitectScaleTests: XCTestCase {
    /// A small repo with three planned parts on the Blueprint layer.
    private func planned() throws -> AppModel {
        let root = try TempDir.make("verbinal-architect-scale-")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: root) }
        let m = AppModel(defaults: ephemeralDefaults("architect-scale"),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: root + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: root, name: "bp")
        m.repo = RepoModel(root: root, files: (0..<30).map { FileEntry(path: "app/" + ["signup", "core"][$0 % 2] + "/F\($0).swift",
                                                                       loc: 20 + ($0 * 37) % 400, bytes: 600) })
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true); m.workDidChangeByApp()
        let tools = VerbinalTools.all(model: m)
        for (shape, name) in [("entry", "Entry"), ("process", "Check"), ("store", "Store")] {
            _ = tools.first { $0.name == "add_blueprint_node" }!.invoke(["shapeID": shape, "name": name, "intent": "a part", "why": "test"])
        }
        return m
    }
    private func board(_ m: AppModel) throws -> BuiltBoard {
        var request = try XCTUnwrap(m.geometryBuildRequest())
        request.blueprintShells = m.blueprintShellsForBuild
        return BoardScene.build(request)
    }

    func testArchitectsAreSizedToThePartsAndStandAtTheirFoot() throws {
        let board = try board(try planned())
        let targets = PeopleSystem.targets(of: board)
        XCTAssertEqual(targets.parts.centers.count, 3)

        // Each part's feet go at its base (the ghost's pick runs from the base up), not on top of the hologram.
        for p in board.picks {
            guard case .base(let id) = p.target, BlueprintProjection.nodeID(ofSlab: id) != nil else { continue }
            let c = SIMD2((p.mn.x + p.mx.x) / 2, (p.mn.z + p.mx.z) / 2)
            let i = try XCTUnwrap(targets.parts.centers.firstIndex { simd_distance($0, c) < 0.01 })
            XCTAssertEqual(targets.parts.y[i], p.mn.y, accuracy: 0.001, "\(id) stands at its foot")
        }

        // Sized to the parts as a developer is to the buildings.
        let heights = board.picks.compactMap { p -> Float? in
            guard case .base(let id) = p.target, BlueprintProjection.nodeID(ofSlab: id) != nil else { return nil }
            return p.mx.y - p.mn.y
        }.sorted()
        XCTAssertEqual(targets.architectHeight / heights[heights.count / 2], PeopleSystem.partShare, accuracy: 0.001)
        XCTAssertGreaterThan(targets.architectHeight, PeopleSystem.developerHeight * 3, "not a speck beside a hologram")

        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let people = try XCTUnwrap(PeopleSystem(device: device, ringSize: 1))
        people.setBoardTargets(targets)
        people.spawnOne(at: .zero, yaw: 0, now: 0)
        XCTAssertEqual(people.spawnedSize(0), PeopleSystem.developerHeight, "developers keep their size")
        people.removeAll()
        people.setArchitectMode(true)
        people.setWanderers(2, now: 1)
        XCTAssertEqual(people.spawnedSize(0), targets.architectHeight, accuracy: 0.001)
    }

    /// Art review: the architect at the foot of a part, and a developer among the code's buildings, at the same framing
    /// of what each stands by — eyeball /tmp/verbinal-architect-scale-{plan,code}.png side by side.
    func testTheRatioReadsTheSameOnBothLayersOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let m = try planned()
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        renderer.peopleEnabled = false
        let w = 900, h = 700
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        func frame(_ mn: SIMD3<Float>, _ mx: SIMD3<Float>) {
            camera.azimuth = 0.6; camera.elevation = 0.32
            let p = camera.fitPose(boxMin: mn, boxMax: mx, around: (mn + mx) * 0.5, aspect: Float(w) / Float(h), margin: 0.7, floor: 4)
            camera.target = p.target; camera.distance = p.distance; camera.targetDistance = p.distance
        }
        // The plan: an architect at the foot of the Store part, pointing at it.
        let plan = try board(m)
        renderer.setScene(plan, animate: false)
        let part = try XCTUnwrap(plan.picks.first { if case .base(let id) = $0.target { return id == BlueprintProjection.slabID("store") } else { return false } })
        let c = (part.mn + part.mx) * 0.5, half = (part.mx.x - part.mn.x) * 0.5
        renderer.spawnTestPerson(at: SIMD3(c.x + half * 0.85, part.mn.y, c.z), yaw: -.pi / 2, now: 0, architect: true)
        frame(part.mn - SIMD3(half, 0, half), part.mx + SIMD3(half, 0, half))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), peopleNow: 2.0)
        if let png = ImageExport.pngData(from: tex) { try png.write(to: URL(fileURLWithPath: "/tmp/verbinal-architect-scale-plan.png")) }
        // The code: a developer among the buildings, framed the same way round a few of them.
        m.blueprintLayer = .code
        let code = try board(m)
        renderer.setScene(code, animate: false)
        let files = code.picks.filter { if case .file = $0.target { return true } else { return false } }.prefix(6)
        let fmn = files.map(\.mn).reduce(SIMD3<Float>(repeating: .greatestFiniteMagnitude), simd_min)
        let fmx = files.map(\.mx).reduce(SIMD3<Float>(repeating: -.greatestFiniteMagnitude), simd_max)
        let f0 = try XCTUnwrap(files.first)
        renderer.spawnTestPerson(at: SIMD3(f0.mx.x + 0.6, f0.mn.y, (f0.mn.z + f0.mx.z) / 2), yaw: -.pi / 2, now: 0)
        frame(fmn, fmx)
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), peopleNow: 2.0)
        if let png = ImageExport.pngData(from: tex) { try png.write(to: URL(fileURLWithPath: "/tmp/verbinal-architect-scale-code.png")) }
        XCTAssertTrue(renderer.hasDevnions)
    }

    func testAnArchitectIsNeverSmallerThanADeveloperNorTallerThanATallPart() {
        XCTAssertEqual(PeopleSystem.architectHeight(partHeights: []), PeopleSystem.developerHeight)
        XCTAssertEqual(PeopleSystem.architectHeight(partHeights: [0.6]), PeopleSystem.developerHeight)
        XCTAssertEqual(PeopleSystem.architectHeight(partHeights: [500]), 16)
    }
}
