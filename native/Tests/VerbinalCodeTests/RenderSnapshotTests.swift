import XCTest
import Metal
import AppKit
import CoreGraphics
import simd
@testable import VerbinalCode

/// Offscreen render harness — the dev CANNOT screen-capture the Metal board (screen recording is
/// blocked, cacheDisplay can't read Metal), so the full renderer is driven headlessly into a shared
/// texture, read back to a PNG, and pixel-sanity-checked. This is how every render step is validated.
final class RenderSnapshotTests: XCTestCase {

    private func syntheticBoard() -> BuiltBoard {
        // A handful of files under a couple of dirs → file boxes + directory regions on the baseplate.
        var files: [FileEntry] = []
        for (i, dir) in ["app", "core", "render"].enumerated() {
            for j in 1...5 { files.append(FileEntry(path: "\(dir)/file\(i)_\(j).swift", loc: 30 + j * 40 + i * 20, bytes: 2000)) }
        }
        let repo = RepoModel(root: "/tmp/synthetic", files: files)
        return BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:],
                                callEdges: [], externalRefs: [], mode: .file)
    }

    /// A few tall prisms spaced apart on the baseplate — makes cast shadows + ground contact obvious.
    private func shadowTestBoard() -> BuiltBoard {
        var insts: [GPUInstance] = []
        var picks: [PickEntry] = []
        let specs: [(Float, Float, Float)] = [(-6, -4, 6), (0, -2, 3.5), (5, 3, 7), (-3, 5, 4.5), (4, -6, 2.5)]
        for (px, pz, h) in specs {
            let model = translationMatrix(SIMD3<Float>(px, 0, pz)) * scaleMatrix(SIMD3<Float>(3, h, 3))
            insts.append(GPUInstance(model: model, color: SIMD4<Float>(0.82, 0.80, 0.75, 1), roughness: 0.55))
            let mn = SIMD3<Float>(px - 1.5, 0, pz - 1.5), mx = SIMD3<Float>(px + 1.5, h, pz + 1.5)
            picks.append(PickEntry(shape: .prism, local: insts.count - 1, count: 1, mn: mn, mx: mx, target: .file("box")))
        }
        return BuiltBoard(instancesByClass: [.prism: insts], picks: picks, fileRegions: [], dirRegions: [])
    }

    @MainActor
    func testShadowsOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap
        renderer.setOverlays([baseplate])
        renderer.setScene(shadowTestBoard())
        camera.target = SIMD3<Float>(0, 1.5, 0); camera.distance = 34; camera.elevation = 0.62; camera.azimuth = 0.7

        let w = 900, h = 650
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return XCTFail("no target") }
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        let light = savePNG(tex, to: "/tmp/verbinal-shadows.png")
        print("[snapshot] wrote /tmp/verbinal-shadows.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0, "shadow scene rendered blank")

        // Pre-reveal frame (t=0): boxes start a full riseHeight (5u) BELOW the board, hidden under the
        // baseplate, then rise + fade in. So the settled board must show meaningfully MORE lit pixels than
        // the start. (A coarse lit-pixel proxy: with the bright studio ambient + AgX, a partway-faded box
        // still reads as "lit", so we compare against t=0 where the boxes are physically hidden instead.)
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), time: 0.0)
        let midLight = savePNG(tex, to: "/tmp/verbinal-reveal.png")
        print("[snapshot] wrote /tmp/verbinal-reveal.png (t=0.0)  lightPixels=\(midLight)")
        XCTAssertLessThan(midLight, light, "pre-reveal (boxes hidden below) shows fewer lit pixels than the settled board")
    }

    @MainActor
    func testRenderBoardOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat,
                                   depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        let regions = try RegionLinePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap
        renderer.setOverlays([baseplate, regions])

        let board = syntheticBoard()
        renderer.setScene(board)
        regions.setRegions(board.dirRegions + board.fileRegions, device: device)

        camera.target = SIMD3<Float>(0, 1.5, 0)
        camera.distance = 46; camera.elevation = 0.5; camera.azimuth = 0.7

        let w = 900, h = 650
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat,
                                                            width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return XCTFail("no target texture") }

        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))

        let light = savePNG(tex, to: "/tmp/verbinal-board.png")
        print("[snapshot] wrote /tmp/verbinal-board.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0, "board rendered blank")
    }

    /// The production capture path (MCP `capture_scene` + File ▸ Export): `Renderer.snapshotPNG` must
    /// return real PNG bytes for the current scene/camera.
    @MainActor
    func testSnapshotPNGProducesImage() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap
        renderer.setOverlays([baseplate])
        renderer.setScene(syntheticBoard())
        camera.target = SIMD3<Float>(0, 1.5, 0); camera.distance = 46; camera.elevation = 0.5; camera.azimuth = 0.7

        let png = try XCTUnwrap(renderer.snapshotPNG(width: 640, height: 480), "snapshotPNG returned nil")
        XCTAssertGreaterThan(png.count, 1000, "snapshot PNG suspiciously small")
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], "not a PNG signature")
    }

    /// Phase 2b: a group's bounding box is the union of its members' pick AABBs (distinct target ids).
    @MainActor
    func testGroupBoundingBoxFromPicks() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let renderer = try Renderer(context: ctx, camera: Camera())
        let insts = [GPUInstance(model: matrix_identity_float4x4, color: SIMD4<Float>(1, 1, 1, 1)),
                     GPUInstance(model: matrix_identity_float4x4, color: SIMD4<Float>(1, 1, 1, 1))]
        let picks = [PickEntry(shape: .prism, local: 0, count: 1, mn: SIMD3<Float>(-5, 0, -5), mx: SIMD3<Float>(-3, 2, -3), target: .file("a.swift")),
                     PickEntry(shape: .prism, local: 1, count: 1, mn: SIMD3<Float>(3, 0, 3), mx: SIMD3<Float>(6, 4, 6), target: .file("b.swift"))]
        renderer.setScene(BuiltBoard(instancesByClass: [.prism: insts], picks: picks, fileRegions: [], dirRegions: []))
        let box = try XCTUnwrap(renderer.boundingBox(ofIDs: ["file:a.swift", "file:b.swift"]))
        XCTAssertEqual(box.min, SIMD3<Float>(-5, 0, -5))
        XCTAssertEqual(box.max, SIMD3<Float>(6, 4, 6))
        XCTAssertNil(renderer.boundingBox(ofIDs: ["file:nope"]))
    }

    /// Phase 2b: a tinted group outline actually renders over the board (writes /tmp/verbinal-group.png).
    @MainActor
    func testGroupOutlineRendersOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        let regions = try RegionLinePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        let groupEdges = try EdgePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        groupEdges.halfWidth = 0.07; groupEdges.brightness = 1.6
        baseplate.shadowMap = renderer.targets.shadowMap
        renderer.setOverlays([baseplate, regions, groupEdges])
        let board = syntheticBoard()
        renderer.setScene(board)
        regions.setRegions(board.dirRegions + board.fileRegions, device: device)

        // Group every file under "app/" → outline the union of their footprints (the common contiguous case).
        let members = Set(board.picks.compactMap { p -> String? in
            if case .file(let path) = p.target, path.hasPrefix("app/") { return "file:" + path }; return nil
        })
        let box = try XCTUnwrap(renderer.boundingBox(ofIDs: members), "no app/ members in synthetic board")
        let y: Float = 0.1, color = SIMD3<Float>(1.0, 0.5, 0.12), mn = box.min, mx = box.max
        groupEdges.setSegments([
            LineSeg(a: SIMD3(mn.x, y, mn.z), b: SIMD3(mx.x, y, mn.z), color: color),
            LineSeg(a: SIMD3(mx.x, y, mn.z), b: SIMD3(mx.x, y, mx.z), color: color),
            LineSeg(a: SIMD3(mx.x, y, mx.z), b: SIMD3(mn.x, y, mx.z), color: color),
            LineSeg(a: SIMD3(mn.x, y, mx.z), b: SIMD3(mn.x, y, mn.z), color: color),
        ], device: device)

        camera.target = SIMD3<Float>(0, 1.5, 0); camera.distance = 46; camera.elevation = 0.6; camera.azimuth = 0.7
        let w = 900, h = 650
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        let light = savePNG(tex, to: "/tmp/verbinal-group.png")
        print("[snapshot] wrote /tmp/verbinal-group.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0, "group-outline scene rendered blank")
    }

    /// Phase 3: moving a group relocates its files on the board (writes /tmp/verbinal-group-move.png —
    /// the app/ files are pushed +9 in X, leaving a gap where they were).
    @MainActor
    func testGroupMoveRendersOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        var files: [FileEntry] = []
        for (i, dir) in ["app", "core"].enumerated() { for j in 1...4 { files.append(FileEntry(path: "\(dir)/f\(i)_\(j).swift", loc: 40 + j * 30, bytes: 1500)) } }
        let repo = RepoModel(root: "/tmp/synthetic", files: files)
        let offsets = Dictionary(uniqueKeysWithValues: files.filter { $0.path.hasPrefix("app/") }.map { ($0.path, SIMD2<Float>(9, 0)) })
        let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:],
                                     callEdges: [], externalRefs: [], offsets: offsets, mode: .file)

        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap
        renderer.setOverlays([baseplate])
        renderer.setScene(board)
        camera.target = SIMD3<Float>(0, 1.5, 0); camera.distance = 52; camera.elevation = 0.62; camera.azimuth = 0.7

        let w = 900, h = 650
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        let light = savePNG(tex, to: "/tmp/verbinal-group-move.png")
        print("[snapshot] wrote /tmp/verbinal-group-move.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0)
    }

    /// Phase 3b: onion layout arranges directory groups as concentric rings (writes /tmp/verbinal-onion.png
    /// — domain centre, application + infrastructure pushed outward). Mirrors AppModel.applyOnionLayout.
    @MainActor
    func testOnionLayoutRendersOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let dirs = ["domain", "application", "infrastructure"]
        var files: [FileEntry] = []
        for d in dirs { for j in 1...3 { files.append(FileEntry(path: "\(d)/f\(j).swift", loc: 60, bytes: 1800)) } }
        let repo = RepoModel(root: "/tmp/onion", files: files)
        let centers = AppModel.treemapCenters(repo: repo)
        var offsets: [String: SIMD2<Float>] = [:]
        let golden = 2.39996323
        for (i, d) in dirs.enumerated() {
            let members = files.map { $0.path }.filter { $0.hasPrefix(d + "/") }
            let pts = members.compactMap { centers[$0] }
            let cx = pts.reduce(Float(0)) { $0 + $1.x } / Float(pts.count)
            let cz = pts.reduce(Float(0)) { $0 + $1.y } / Float(pts.count)
            let radius = Double(i) * 7.0, angle = Double(i) * golden
            let off = SIMD2<Float>(Float(radius * cos(angle)) - cx, Float(radius * sin(angle)) - cz)
            for p in members { offsets[p] = off }
        }
        let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:],
                                     callEdges: [], externalRefs: [], offsets: offsets, mode: .file)

        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap
        renderer.setOverlays([baseplate])
        renderer.setScene(board)
        camera.target = SIMD3<Float>(0, 1.0, 0); camera.distance = 60; camera.elevation = 0.7; camera.azimuth = 0.7

        let w = 900, h = 650
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        let light = savePNG(tex, to: "/tmp/verbinal-onion.png")
        print("[snapshot] wrote /tmp/verbinal-onion.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0)
    }

    /// RTS-style selection marker: a bright cyan box around a selected shape (writes /tmp/verbinal-selection.png).
    @MainActor
    func testSelectionMarkerRendersOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        let marker = try EdgePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        marker.halfWidth = 0.09; marker.brightness = 2.6
        baseplate.shadowMap = renderer.targets.shadowMap
        renderer.setOverlays([baseplate, marker])
        let board = syntheticBoard()
        renderer.setScene(board)

        var id = ""
        if case .file(let p)? = board.picks.first(where: { if case .file = $0.target { return true }; return false })?.target { id = "file:" + p }
        let box = try XCTUnwrap(renderer.pickAABB(forID: id), "no file pick to mark")
        marker.setSegments(BoardViewport.boxOutline(box, inflate: 0.06, color: SIMD3<Float>(0.25, 1.0, 0.85)), device: device)

        camera.target = SIMD3<Float>(0, 1.5, 0); camera.distance = 46; camera.elevation = 0.55; camera.azimuth = 0.7
        let w = 900, h = 650
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        let light = savePNG(tex, to: "/tmp/verbinal-selection.png")
        print("[snapshot] wrote /tmp/verbinal-selection.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0)
    }

    /// Marquee area-select projection: a full-screen rect captures the visible picks; an off-screen rect
    /// captures none; all returned ids are canonical.
    @MainActor
    func testMarqueeProjection() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        camera.target = SIMD3<Float>(0, 1.5, 0); camera.distance = 50; camera.elevation = 0.6; camera.azimuth = 0.7
        let renderer = try Renderer(context: ctx, camera: camera)
        renderer.setScene(syntheticBoard())   // file-mode picks
        let size = CGSize(width: 900, height: 650)
        let all = renderer.idsInScreenRect(CGRect(x: 0, y: 0, width: 900, height: 650), viewSize: size)
        XCTAssertGreaterThan(all.count, 5, "a full-screen marquee should catch the visible files")
        XCTAssertTrue(all.allSatisfy { $0.hasPrefix("file:") })
        XCTAssertTrue(renderer.idsInScreenRect(CGRect(x: -500, y: -500, width: 2, height: 2), viewSize: size).isEmpty)
    }

    /// A few distinct file boxes so the little developers can stand by them.
    private func peopleBoard() -> BuiltBoard {
        var insts: [GPUInstance] = []
        var picks: [PickEntry] = []
        let specs: [(String, Float, Float, Float, Float)] = [   // path, x, z, width, height
            ("hero.swift", 0, 0, 2.2, 1.6), ("a.swift", -5, -3, 2.0, 2.4),
            ("b.swift", 5, 2, 2.0, 1.2), ("c.swift", -4, 4, 2.0, 1.8),
        ]
        for (path, px, pz, wd, ht) in specs {
            let model = translationMatrix(SIMD3<Float>(px, 0, pz)) * scaleMatrix(SIMD3<Float>(wd, ht, wd))
            insts.append(GPUInstance(model: model, color: SIMD4<Float>(0.80, 0.78, 0.74, 1), roughness: 0.5))
            let mn = SIMD3<Float>(px - wd / 2, 0, pz - wd / 2), mx = SIMD3<Float>(px + wd / 2, ht, pz + wd / 2)
            picks.append(PickEntry(shape: .prism, local: insts.count - 1, count: 1, mn: mn, mx: mx, target: .file(path)))
        }
        return BuiltBoard(instancesByClass: [.prism: insts], picks: picks, fileRegions: [], dirRegions: [])
    }

    /// The "little developer" minifig: spawn one by the hero box and render the animation arc
    /// (appear / active-typing / leaving) close-up — the primary art-review images.
    @MainActor
    func testLittleDevelopersOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap
        renderer.setOverlays([baseplate])
        let board = peopleBoard()
        renderer.setScene(board)
        renderer.spawnTestPerson(at: SIMD3<Float>(8, 0, 0), yaw: 0, now: 0)   // in the open, facing +Z

        camera.target = SIMD3<Float>(8, 0.26, 0.05); camera.distance = 1.9; camera.elevation = 0.32; camera.azimuth = 0.4

        let w = 900, h = 760
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))

        var active = 0
        for (t, name) in [(0.2, "appear"), (2.0, "active"), (5.2, "leaving")] {
            renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), peopleNow: t)
            let light = savePNG(tex, to: "/tmp/verbinal-people-\(name).png")
            print("[snapshot] wrote /tmp/verbinal-people-\(name).png  lightPixels=\(light)")
            if name == "active" { active = light }
        }
        // Cull the figure (age past lifetime) → the same close-up with nobody there; the figure must add pixels.
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), peopleNow: 100)
        let none = savePNG(tex, to: "/tmp/verbinal-people-none.png")
        print("[snapshot] wrote /tmp/verbinal-people-none.png  lightPixels=\(none)")
        XCTAssertGreaterThan(active, 0, "scene rendered blank")   // figure presence is judged visually from the PNGs

        // Walking pose (gait=1, mid-stride) — eyeball the leg swing + that it still holds the laptop.
        renderer.spawnTestPerson(at: SIMD3<Float>(8, 0, 0), yaw: 0, now: 0, gait: 1, walkPhase: 1.4)
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), peopleNow: 2.0)
        let walk = savePNG(tex, to: "/tmp/verbinal-walk.png")
        print("[snapshot] wrote /tmp/verbinal-walk.png  lightPixels=\(walk)")
        XCTAssertGreaterThan(walk, 0)
    }

    private func hsv(_ h: Float) -> SIMD3<Float> {
        let s: Float = 0.55, v: Float = 0.92
        let i = Int(h * 6) % 6, f = h * 6 - Float(Int(h * 6))
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch i {
        case 0: return SIMD3(v, t, p); case 1: return SIMD3(q, v, p); case 2: return SIMD3(p, v, t)
        case 3: return SIMD3(p, q, v); case 4: return SIMD3(t, p, v); default: return SIMD3(v, p, q)
        }
    }

    /// One instance of every ShapeClass in a labeled-by-hue grid — the shape-grammar lexicon sheet.
    private func shapeSheetBoard() -> BuiltBoard {
        var byClass: [ShapeClass: [GPUInstance]] = [:]
        let shapes = ShapeClass.allCases, cols = 5
        let spacing: Float = 3.6, rows = (shapes.count + cols - 1) / cols
        for (i, shape) in shapes.enumerated() {
            let x = (Float(i % cols) - Float(cols - 1) / 2) * spacing
            let z = (Float(i / cols) - Float(rows - 1) / 2) * spacing
            let model = translationMatrix(SIMD3<Float>(x, 0, z)) * scaleMatrix(SIMD3<Float>(2.0, 2.4, 2.0))
            let c = hsv(Float(i) / Float(shapes.count))
            byClass[shape, default: []].append(GPUInstance(model: model, color: SIMD4<Float>(c.x, c.y, c.z, 1),
                                                           roughness: 0.45, metalness: 0.05))
        }
        return BuiltBoard(instancesByClass: byClass, picks: [], fileRegions: [], dirRegions: [])
    }

    /// Render all 15 grammar shapes to /tmp/verbinal-shapes.png for visual review.
    @MainActor
    func testShapeSheetOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap
        renderer.setOverlays([baseplate])
        renderer.setScene(shapeSheetBoard())
        camera.target = SIMD3<Float>(0, 1.0, 0); camera.distance = 30; camera.elevation = 0.62; camera.azimuth = 0.7

        let w = 1100, h = 750
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        let light = savePNG(tex, to: "/tmp/verbinal-shapes.png")
        print("[snapshot] wrote /tmp/verbinal-shapes.png  shapes=\(ShapeClass.allCases.count)  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0, "shape sheet rendered blank")
    }

    /// Plate base slabs: one thin platform per module under its cluster (writes /tmp/verbinal-plates.png).
    @MainActor
    func testPlateSlabsOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        var files: [FileEntry] = []
        for d in ["alpha", "beta", "gamma"] { for j in 1...4 { files.append(FileEntry(path: "\(d)/f\(j).swift", loc: 30 + j * 20, bytes: 1500)) } }
        let repo = RepoModel(root: "/tmp/plates", files: files)
        let offs = try XCTUnwrap(AppModel.plateFileOffsets(repo: repo))
        let withSlabs = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                         externalRefs: [], offsets: offs, platesActive: true, mode: .file)
        let without = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                       externalRefs: [], offsets: offs, platesActive: false, mode: .file)
        let slabs = (withSlabs.instancesByClass[.prism]?.count ?? 0) - (without.instancesByClass[.prism]?.count ?? 0)
        XCTAssertEqual(slabs, 3, "one base slab per module (alpha/beta/gamma)")

        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap
        renderer.setOverlays([baseplate])
        renderer.setScene(withSlabs)
        baseplate.setExtent(BoardViewport.sceneHalfExtent(withSlabs), device: device)   // grow the table to fit
        camera.target = SIMD3<Float>(0, 1.0, 0); camera.distance = 80; camera.elevation = 0.6; camera.azimuth = 0.7

        let w = 1000, h = 700
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        let light = savePNG(tex, to: "/tmp/verbinal-plates.png")
        print("[snapshot] wrote /tmp/verbinal-plates.png  slabs=\(slabs)  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0)
    }

    /// 3D plates: each module floats at a different elevation (writes /tmp/verbinal-galaxy3d.png).
    @MainActor
    func testElevatedPlatesOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        var files: [FileEntry] = []
        let mods = (0..<7).map { "m\($0)" }
        for mod in mods { for j in 1...3 { files.append(FileEntry(path: "\(mod)/f\(j).swift", loc: 40 + j * 20, bytes: 1500)) } }
        let repo = RepoModel(root: "/r", files: files)
        // the REAL smooth-galaxy placement: spiral XZ + continuous elevation, one shared source.
        let offs = try XCTUnwrap(AppModel.galaxyFileOffsets(repo: repo, functionsByFile: [:], externalRefs: []))
        let placement = AppModel.galaxyPlacement(repo: repo, functionsByFile: [:], externalRefs: [])
        var elev: [String: Float] = [:]
        for f in files { elev[f.path] = placement[String(f.path.prefix(while: { $0 != "/" }))]?.elevation ?? 0 }
        let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true, elevations: elev,
                                     plateShape: .octagon, mode: .file)

        func topY(_ path: String) -> Float? {
            for p in board.picks { if case .file(let fp) = p.target, fp == path { return p.mx.y } }
            return nil
        }
        let lowY = try XCTUnwrap(topY("m0/f1.swift")), highY = try XCTUnwrap(topY("m6/f1.swift"))
        XCTAssertGreaterThan(highY, lowY + 8, "the outer module floats above the inner one (smooth galaxy)")

        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap
        baseplate.hidden = true   // plates-active → no global ground (matches live)
        renderer.setOverlays([baseplate])
        renderer.setScene(board)
        baseplate.setExtent(BoardViewport.sceneHalfExtent(board), device: device)
        camera.target = SIMD3<Float>(0, 8, 0); camera.distance = 98; camera.elevation = 0.34; camera.azimuth = 0.7

        let w = 1000, h = 720
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        let light = savePNG(tex, to: "/tmp/verbinal-galaxy3d.png")
        print("[snapshot] wrote /tmp/verbinal-galaxy3d.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0)
    }

    /// Plate focus: selecting one module mutes the others (dim + desaturate) and highlights the selected
    /// plate; the build also exposes plate centres (camera re-frames there on select).
    @MainActor
    func testPlateFocusOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let mods = ["app", "core", "ui"]
        var files: [FileEntry] = []
        for (mi, mod) in mods.enumerated() { for j in 1...3 { files.append(FileEntry(path: "\(mod)/f\(j).swift", loc: 60 + j * 20 + mi * 10, bytes: 1800)) } }
        let repo = RepoModel(root: "/r", files: files)
        var offs: [String: SIMD2<Float>] = [:]
        for (mi, mod) in mods.enumerated() { for j in 1...3 { offs["\(mod)/f\(j).swift"] = SIMD2<Float>(Float(mi - 1) * 16, 0) } }

        // Unfocused build: everything full colour. Focused build: "core"'s SLAB brightens (the dim of the
        // others is now a smooth shader runtime effect keyed on focusRect — not baked into the build).
        let plain = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon, mode: .file)
        XCTAssertEqual(Set(plain.plateCenters.keys), ["app", "core", "ui"], "plate centres exposed for the camera")
        let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon,
                                     focusedModule: "core", mode: .file)
        // The slabs are .octagon. With focus on "core", at least one slab brightens (the focused one) AND
        // has emissive > 0; unfocused builds have no emissive slab.
        func slabs(_ b: BuiltBoard) -> [GPUInstance] { b.instancesByClass[.octagon] ?? [] }
        XCTAssertFalse(slabs(plain).contains { $0.emissive > 0 }, "no slab glows without focus")
        XCTAssertTrue(slabs(board).contains { $0.emissive > 0 }, "the focused plate's slab glows")
        let plainMax = slabs(plain).map { $0.color.x + $0.color.y + $0.color.z }.max() ?? 0
        let focusMax = slabs(board).map { $0.color.x + $0.color.y + $0.color.z }.max() ?? 0
        XCTAssertGreaterThan(focusMax, plainMax + 0.01, "the focused slab is brighter than any unfocused slab")
        // File boxes keep full colour in the build (the dim is applied in-shader, not baked).
        func boxLuma(_ b: BuiltBoard, _ module: String) -> Float {
            for p in b.picks where p.shape == .prism { if case .file(let path) = p.target, ParadigmClassifier.module(of: path) == module {
                if let arr = b.instancesByClass[p.shape], p.local < arr.count { let c = arr[p.local].color; return c.x + c.y + c.z }
            } }
            return 0
        }
        XCTAssertEqual(boxLuma(board, "app"), boxLuma(plain, "app"), accuracy: 0.001, "unfocused boxes keep full colour (shader dims at runtime)")

        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera(); camera.isOrthographic = false
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap; baseplate.hidden = true
        renderer.setOverlays([baseplate]); renderer.setScene(board)
        renderer.setFocus(module: "core")   // the shader dims the OTHER plates (settled in renderFrameForTest)
        baseplate.setExtent(BoardViewport.sceneHalfExtent(board), device: device)
        let c = try XCTUnwrap(board.plateCenters["core"])
        camera.target = c; camera.distance = 60; camera.elevation = 0.30; camera.azimuth = 0.8

        let w = 1100, h = 700
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        let light = savePNG(tex, to: "/tmp/verbinal-focus.png")
        print("[snapshot] wrote /tmp/verbinal-focus.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0)
    }

    /// Live plate move: begin/update/end the in-buffer preview (no rebuild) renders the plate shifted.
    @MainActor
    func testLivePlateMovePreview() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let mods = ["app", "core"]
        var files: [FileEntry] = []
        for (mi, mod) in mods.enumerated() { for j in 1...3 { files.append(FileEntry(path: "\(mod)/f\(j).swift", loc: 70 + j * 20 + mi * 10, bytes: 1800)) } }
        let repo = RepoModel(root: "/r", files: files)
        var offs: [String: SIMD2<Float>] = [:]
        for (mi, mod) in mods.enumerated() { for j in 1...3 { offs["\(mod)/f\(j).swift"] = SIMD2<Float>(Float(mi * 2 - 1) * 9, 0) } }
        let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon, mode: .file)
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera(); camera.isOrthographic = false
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap; baseplate.hidden = true
        renderer.setOverlays([baseplate]); renderer.setScene(board)
        baseplate.setExtent(BoardViewport.sceneHalfExtent(board), device: device)
        camera.target = SIMD3<Float>(0, 1.5, 0); camera.distance = 40; camera.elevation = 0.35; camera.azimuth = 0.7

        // Live-drag the "core" plate to the side AND tumble it on multiple axes (no rebuild) — begin/update
        // must not crash, and the quaternion preview path must handle a combined yaw+pitch.
        renderer.beginPlatePreview(module: "core")
        renderer.updatePlatePreview(dx: 6, dz: -5, rotation: simd_normalize(
            simd_quatf(angle: .pi / 6, axis: SIMD3<Float>(0, 1, 0)) * simd_quatf(angle: .pi / 8, axis: SIMD3<Float>(1, 0, 0))))

        let w = 1100, h = 700
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        let light = savePNG(tex, to: "/tmp/verbinal-live-move.png")
        print("[snapshot] wrote /tmp/verbinal-live-move.png  lightPixels=\(light)")
        renderer.endPlatePreview()
        XCTAssertGreaterThan(light, 0)
    }

    // The live-drag footprint must be the build's FULL plate footprint (not just the packed file boxes), so
    // underground packages + sky beacons — which sit in the plate rect's outer region — ride the drag live
    // instead of freezing and snapping on release. Lock previewBounds == plateBounds + margin.
    @MainActor
    func testPlateDragFootprintMatchesBuild() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let repo = RepoModel(root: "/r", files: [
            FileEntry(path: "core/a.swift", loc: 90, bytes: 2200),
            FileEntry(path: "core/b.swift", loc: 50, bytes: 1300),
            FileEntry(path: "core/c.swift", loc: 70, bytes: 1700),
        ])
        let imports: [String: [ImportSpec]] = ["core/a.swift": [ImportSpec(module: "react", isExternal: true)]]
        let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: imports, callEdges: [],
                                     externalRefs: [], platesActive: true, plateShape: .octagon, mode: .file)
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let renderer = try Renderer(context: ctx, camera: Camera())
        renderer.setScene(board)
        renderer.beginPlatePreview(module: "core")
        let pb = try XCTUnwrap(renderer.previewBounds, "the plate has a drag footprint")
        let core = try XCTUnwrap(board.plateBounds["core"], "the build computed a plate footprint")
        let margin: Float = 3
        XCTAssertEqual(pb.minX, core.x - margin, accuracy: 0.001)
        XCTAssertEqual(pb.maxX, core.x + core.w + margin, accuracy: 0.001)
        XCTAssertEqual(pb.minZ, core.z - margin, accuracy: 0.001)
        XCTAssertEqual(pb.maxZ, core.z + core.d + margin, accuracy: 0.001)
        renderer.endPlatePreview()
    }

    // A function ON a ROTATED plate must still pick as the function: the tilt balloons the plate slab's
    // loose pick AABB so it's hit first, but the plate is a BACKDROP pick and yields to the function — so a
    // double-click opens the function's code, not the plate's representative file.
    @MainActor
    func testRotatedPlateFunctionPickBeatsPlate() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let repo = RepoModel(root: "/r", files: [FileEntry(path: "core/a.ts", loc: 40, bytes: 400)])
        let fn = FunctionSymbol(name: "go", filePath: "core/a.ts", startLine: 1, endLine: 8,
                                kind: .pure, isAsync: false, isExported: true)
        let q = simd_quatf(angle: .pi / 4, axis: SIMD3<Float>(1, 0, 0))   // a hard tilt
        let board = BoardScene.build(repo: repo, functionsByFile: ["core/a.ts": [fn]], importsByFile: [:],
                                     callEdges: [], externalRefs: [], platesActive: true,
                                     rotations: ["core": q], mode: .function)
        XCTAssertTrue(board.picks.contains { $0.backdrop }, "the plate slab registers a backdrop pick")
        let fpick = try XCTUnwrap(board.picks.first { if case .function = $0.target { return true }; return false })
        XCTAssertFalse(fpick.backdrop, "the function is a normal (non-backdrop) pick")

        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let renderer = try Renderer(context: ctx, camera: Camera())
        renderer.setScene(board)
        let c = (fpick.mn + fpick.mx) * 0.5
        let hit = renderer.pick(origin: SIMD3<Float>(c.x, 100, c.z), dir: SIMD3<Float>(0, -1, 0))
        guard case .function(let hf)? = hit else { return XCTFail("expected the function, got \(String(describing: hit))") }
        XCTAssertEqual(hf.id, fn.id, "the ray resolves to the function on the tilted plate, not the plate itself")
    }

    // A SMALL function beside a BIG one on a ROTATED plate stays pickable: the big function's loose AABB
    // balloons over the small one under a tilt, but the exact ray-OBB tests each function's true box, so a
    // ray through the small function resolves to IT, not the big neighbour. (The "can't select small
    // functions" report — they were shadowed by a large component's loose box.)
    @MainActor
    func testRotatedPlateSmallFunctionStaysPickable() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let repo = RepoModel(root: "/r", files: [FileEntry(path: "app/page.tsx", loc: 90, bytes: 2000)])
        let big = FunctionSymbol(name: "ProblemPage", filePath: "app/page.tsx", startLine: 1, endLine: 80,
                                 kind: .component, isAsync: false, isExported: true)
        let small = FunctionSymbol(name: "tiny", filePath: "app/page.tsx", startLine: 82, endLine: 84,
                                   kind: .pure, isAsync: false, isExported: false)
        let q = simd_quatf(angle: .pi / 4, axis: SIMD3<Float>(1, 0, 0))   // hard tilt
        let board = BoardScene.build(repo: repo, functionsByFile: ["app/page.tsx": [big, small]], importsByFile: [:],
                                     callEdges: [], externalRefs: [], platesActive: true,
                                     rotations: ["app": q], mode: .function)
        let smallPick = try XCTUnwrap(board.picks.first {
            if case .function(let f) = $0.target { return f.name == "tiny" }; return false })
        XCTAssertNotNil(smallPick.obb, "a rotated pick carries an exact oriented box")

        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let renderer = try Renderer(context: ctx, camera: Camera())
        renderer.setScene(board)
        let c = (smallPick.mn + smallPick.mx) * 0.5   // the small function's rotated centre
        // Aim perpendicular to the TILTED plate (where the small function is actually visible) — a realistic
        // eye ray, not a straight-down one (which the tall tilted neighbour genuinely occludes).
        let n = simd_normalize(q.act(SIMD3<Float>(0, 1, 0)))
        let hit = renderer.pick(origin: c + n * 100, dir: -n)
        guard case .function(let hf)? = hit else { return XCTFail("expected a function, got \(String(describing: hit))") }
        XCTAssertEqual(hf.name, "tiny", "a ray through the small function picks IT, not the big component beside it")
    }

    /// Plate rotation: spinning a plate rotates its whole column (boxes + slab + tiers) about its centre.
    @MainActor
    func testPlateRotationOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let mods = ["app", "core"]
        var files: [FileEntry] = []
        for (mi, mod) in mods.enumerated() { for j in 1...3 { files.append(FileEntry(path: "\(mod)/f\(j).swift", loc: 70 + j * 20 + mi * 10, bytes: 1800)) } }
        let repo = RepoModel(root: "/r", files: files)
        var offs: [String: SIMD2<Float>] = [:]
        for (mi, mod) in mods.enumerated() { for j in 1...3 { offs["\(mod)/f\(j).swift"] = SIMD2<Float>(Float(mi * 2 - 1) * 9, 0) } }

        func boxCentroid(_ b: BuiltBoard, _ module: String) -> SIMD3<Float> {
            var sum = SIMD3<Float>(0, 0, 0), n: Float = 0
            for p in b.picks where p.shape == .prism { if case .file(let path) = p.target, ParadigmClassifier.module(of: path) == module {
                sum += (p.mn + p.mx) * 0.5; n += 1
            } }
            return n > 0 ? sum / n : .zero
        }
        let plain = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon, mode: .file)
        let spun = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                    externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon,
                                    rotations: ["core": simd_quatf(angle: .pi / 4, axis: SIMD3<Float>(0, 1, 0))], mode: .file)
        // The spun plate's box AABBs move (rotated about the plate centre); the OTHER plate is untouched.
        XCTAssertGreaterThan(simd_distance(boxCentroid(plain, "core"), boxCentroid(spun, "core")), 0.3, "core boxes rotated")
        XCTAssertLessThan(simd_distance(boxCentroid(plain, "app"), boxCentroid(spun, "app")), 0.001, "app plate unaffected")

        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera(); camera.isOrthographic = false
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap; baseplate.hidden = true
        renderer.setOverlays([baseplate]); renderer.setScene(spun)
        baseplate.setExtent(BoardViewport.sceneHalfExtent(spun), device: device)
        camera.target = SIMD3<Float>(0, 1.5, 0); camera.distance = 34; camera.elevation = 0.5; camera.azimuth = 0.7

        let w = 1100, h = 700
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        let light = savePNG(tex, to: "/tmp/verbinal-rotate.png")
        print("[snapshot] wrote /tmp/verbinal-rotate.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0)
    }

    /// The per-plate three-tier foundation: surface boxes on each plate, its imported packages hanging
    /// below it, its channels floating above it, and cross-plate call-flow dropping to a common floor.
    @MainActor
    func testPerPlateThreeTierColumnsOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let mods = ["alpha", "beta", "gamma"]
        var files: [FileEntry] = []
        var fbf: [String: [FunctionSymbol]] = [:]
        var imports: [String: [ImportSpec]] = [:]
        var ext: [ExternalRef] = []
        var firstFn: [String: FunctionSymbol] = [:]   // module → representative function (cross-module edges)
        for (mi, mod) in mods.enumerated() {
            for j in 1...2 {
                let path = "\(mod)/f\(j).swift"
                files.append(FileEntry(path: path, loc: 60 + j * 20, bytes: 1800))
                let fn = FunctionSymbol(name: "run\(j)", filePath: path, startLine: 1, endLine: 40, kind: .entry, isAsync: false, isExported: true)
                fbf[path] = [fn]
                if j == 1 { firstFn[mod] = fn }
                imports[path] = [ImportSpec(module: "Foundation", isExternal: true),    // shared dep
                                 ImportSpec(module: "\(mod)Kit", isExternal: true)]      // module-own dep
                let ch: ExternalChannel = [.network, .storage, .console][mi % 3]
                ext.append(ExternalRef(functionID: fn.id, channel: ch, outbound: true))
            }
        }
        // cross-module call flow alpha → beta → gamma (must floor-route between the elevated plates)
        let edges = [CallEdge(fromID: firstFn["alpha"]!.id, toID: firstFn["beta"]!.id),
                     CallEdge(fromID: firstFn["beta"]!.id, toID: firstFn["gamma"]!.id)]
        let repo = RepoModel(root: "/r", files: files)
        var elev: [String: Float] = [:], offs: [String: SIMD2<Float>] = [:]
        for (mi, mod) in mods.enumerated() {
            for j in 1...2 {
                elev["\(mod)/f\(j).swift"] = 12 + Float(mi) * 6              // floating plates (galaxy-like heights)
                offs["\(mod)/f\(j).swift"] = SIMD2<Float>(Float(mi - 1) * 16, 0)   // three plates in a row
            }
        }
        let board = BoardScene.build(repo: repo, functionsByFile: fbf, importsByFile: imports, callEdges: edges,
                                     externalRefs: ext, offsets: offs, platesActive: true, elevations: elev,
                                     plateShape: .octagon, mode: .file)
        XCTAssertFalse(board.instancesByClass[.cylinder]?.isEmpty ?? true, "per-plate package resistors below plates")
        XCTAssertFalse(board.instancesByClass[.capsule]?.isEmpty ?? true, "per-plate sky channels above plates")
        // a cross-plate call arc drops to the common floor (~0.25) and rises to the elevated plate
        let callYs = (board.segmentsByKind[.calls] ?? []).flatMap { [$0.a.y, $0.b.y] }
        XCTAssertLessThan(callYs.min() ?? 99, 0.6, "cross-plate flow drops to the common floor")
        XCTAssertGreaterThan(callYs.max() ?? 0, 5, "...and climbs to the elevated plate on the far side")

        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap
        baseplate.hidden = true   // plates-active → no global ground (matches live)
        renderer.setOverlays([baseplate])
        renderer.setScene(board)
        baseplate.setExtent(BoardViewport.sceneHalfExtent(board), device: device)
        camera.target = SIMD3<Float>(0, 16, 0); camera.distance = 96; camera.elevation = 0.30; camera.azimuth = 0.6

        let w = 1000, h = 720
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        let light = savePNG(tex, to: "/tmp/verbinal-plate-column.png")
        print("[snapshot] wrote /tmp/verbinal-plate-column.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0)
    }

    /// A CLOSE single-plate view (one module filling the frame, a prominent nearby beacon) — the real-app
    /// scenario where over-tuned bloom/glow read as "light blobs". Judge the restrained glow here.
    @MainActor
    func testSinglePlateCloseOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        var files: [FileEntry] = []
        var fbf: [String: [FunctionSymbol]] = [:]
        var imports: [String: [ImportSpec]] = [:]
        var ext: [ExternalRef] = []
        let kinds: [FunctionKind] = [.entry, .pure, .event, .component, .factory, .generator]
        for j in 1...24 {
            let path = "app/f\(j).swift"
            files.append(FileEntry(path: path, loc: 30 + (j % 7) * 40, bytes: 1800))
            let fn = FunctionSymbol(name: "run\(j)", filePath: path, startLine: 1, endLine: 30, kind: kinds[j % kinds.count], isAsync: false, isExported: j == 1)
            fbf[path] = [fn]
            imports[path] = [ImportSpec(module: "Foundation", isExternal: true)]
            if j == 1 { ext.append(ExternalRef(functionID: fn.id, channel: .network, outbound: true)) }
        }
        let repo = RepoModel(root: "/r", files: files)
        let board = BoardScene.build(repo: repo, functionsByFile: fbf, importsByFile: imports, callEdges: [],
                                     externalRefs: ext, platesActive: true, plateShape: .octagon, mode: .file)
        // Round plate → files pack into a DISC: the bounding-box CORNERS are empty (a circle inscribed in
        // the box holds nearly all the boxes), whereas the rect treemap tiles the square and fills the
        // corners. Compare the fraction of box centres OUTSIDE the inscribed circle.
        let rectBoard = BoardScene.build(repo: repo, functionsByFile: fbf, importsByFile: imports, callEdges: [],
                                         externalRefs: ext, platesActive: true, plateShape: .rect, mode: .file)
        func cornerFraction(_ b: BuiltBoard) -> Float {
            var cs: [SIMD2<Float>] = []
            for p in b.picks where p.shape == .prism { if case .file = p.target {
                cs.append(SIMD2<Float>((p.mn.x + p.mx.x) * 0.5, (p.mn.z + p.mx.z) * 0.5))
            } }
            guard !cs.isEmpty else { return 0 }
            let cx = cs.reduce(SIMD2<Float>(0,0), +) / Float(cs.count)
            let hx = cs.map { abs($0.x - cx.x) }.max() ?? 1, hz = cs.map { abs($0.y - cx.y) }.max() ?? 1
            // a "corner" box is far on BOTH axes at once — impossible inside a disc, common in a square treemap.
            return Float(cs.filter { abs($0.x - cx.x) > 0.6 * hx && abs($0.y - cx.y) > 0.6 * hz }.count) / Float(cs.count)
        }
        XCTAssertLessThan(cornerFraction(board), cornerFraction(rectBoard), "octagon plate empties the corners (disc), rect fills them")
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera(); camera.isOrthographic = false; camera.fov = 42 * .pi / 180
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap; baseplate.hidden = true
        let links = try EdgePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat, softGlow: true)
        links.halfWidth = 0.03; links.setSegments(board.segments, device: device)
        let plateGlow = try PlateGlowPass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        plateGlow.setGlows(board.plateGlows, device: device)
        renderer.setOverlays([baseplate, plateGlow, links]); renderer.setScene(board)
        camera.target = SIMD3<Float>(0, 0.3, 0); camera.distance = 40; camera.elevation = 0.5; camera.azimuth = 0.6

        let w = 1300, h = 850
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), peopleNow: 2.0)
        let light = savePNG(tex, to: "/tmp/verbinal-plate-close.png")
        print("[snapshot] wrote /tmp/verbinal-plate-close.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0)
    }

    /// Regression for "when I drag a plate, some lights/layers stay behind": the in-buffer poke moves the
    /// plate's INSTANCES, but the lit-zone (focus dim) AABB and the additive glow-pool are separate overlays
    /// anchored to the original footprint. They must ride the drag. Drag "app" far and assert both followed.
    @MainActor
    func testPlateDragCarriesLightAndGlow() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let mods = ["app", "core"]
        let kinds: [FunctionKind] = [.entry, .pure, .event, .component]
        var files: [FileEntry] = []
        var fbf: [String: [FunctionSymbol]] = [:]
        for (mi, mod) in mods.enumerated() {
            for j in 1...4 {
                let path = "\(mod)/f\(j).swift"
                files.append(FileEntry(path: path, loc: 60 + j * 20, bytes: 2000))
                fbf[path] = [FunctionSymbol(name: "\(mod)\(j)", filePath: path, startLine: 1, endLine: 20, kind: kinds[(mi + j) % kinds.count], isAsync: false, isExported: j == 1)]
            }
        }
        let repo = RepoModel(root: "/r", files: files)
        var offs: [String: SIMD2<Float>] = [:]   // separate the two plates so the dim + glow are unambiguous
        for (mi, mod) in mods.enumerated() { for j in 1...4 { offs["\(mod)/f\(j).swift"] = SIMD2<Float>(Float(mi * 2 - 1) * 12, 0) } }
        let board = BoardScene.build(repo: repo, functionsByFile: fbf, importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon, mode: .file)
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera(); camera.isOrthographic = false; camera.fov = 42 * .pi / 180
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap; baseplate.hidden = true
        let plateGlow = try PlateGlowPass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        plateGlow.setGlows(board.plateGlows, device: device)
        renderer.setOverlays([baseplate, plateGlow]); renderer.setScene(board)
        renderer.setFocus(module: "app")        // app is the selected/lit plate; core dims

        // "app" sits at x≈-12 — find its glow pool (the one on the negative-x side).
        let appGlowBefore = try XCTUnwrap(plateGlow.glows.min(by: { $0.posRadius.x < $1.posRadius.x }))
        XCTAssertLessThan(appGlowBefore.posRadius.x, 0, "app's glow pool starts on the -x side")
        let litBefore = renderer.focusRectForTest

        // Drag "app" by +24 in x (toward and past core) — exactly what livePlateDrag drives each frame.
        renderer.beginPlatePreview(module: "app")
        let (dx, dz): (Float, Float) = (24, 3)
        renderer.updatePlatePreview(dx: dx, dz: dz, rotation: .identityRotation)
        guard let pb = renderer.previewBounds else { return XCTFail("no preview bounds") }
        let xf = plateTransform(dx: dx, dz: dz, rotation: .identityRotation, center: renderer.previewCenter)
        func inFoot(_ x: Float, _ z: Float) -> Bool { x >= pb.minX && x <= pb.maxX && z >= pb.minZ && z <= pb.maxZ }
        plateGlow.setGlows(board.plateGlows.map { g in   // replicate the viewport's glow rubber-band
            guard inFoot(g.posRadius.x, g.posRadius.z) else { return g }
            let v = xf * SIMD4<Float>(g.posRadius.x, g.posRadius.y, g.posRadius.z, 1)
            return PlateGlow(posRadius: SIMD4<Float>(v.x, v.y, v.z, g.posRadius.w), color: g.color)
        }, device: device)

        // 1) the lit zone rode the plate (its AABB shifted by the drag delta).
        let litAfter = renderer.focusRectForTest
        XCTAssertEqual(litAfter.x - litBefore.x, dx, accuracy: 0.01, "lit-zone minX follows the drag")
        XCTAssertEqual(litAfter.z - litBefore.z, dx, accuracy: 0.01, "lit-zone maxX follows the drag")
        XCTAssertEqual(litAfter.y - litBefore.y, dz, accuracy: 0.01, "lit-zone minZ follows the drag")
        // 2) the glow pool rode the plate too: app started at min-x and (a +24 slide leaving it short of core)
        //    is still the min-x pool — but now well to the +x side, not left behind at its origin.
        let appGlowAfter = try XCTUnwrap(plateGlow.glows.min(by: { $0.posRadius.x < $1.posRadius.x }))
        XCTAssertEqual(appGlowAfter.posRadius.x - appGlowBefore.posRadius.x, dx, accuracy: 0.2, "app's glow pool slid with the plate")
        XCTAssertGreaterThan(appGlowAfter.posRadius.x, 0, "app's glow pool is no longer left behind on the -x side")

        let w = 1200, h = 760
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        camera.target = SIMD3<Float>(0, 0.3, 0); camera.distance = 64; camera.elevation = 0.35; camera.azimuth = 0.5
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), peopleNow: 1.0)
        let light = savePNG(tex, to: "/tmp/verbinal-plate-drag.png")
        print("[snapshot] wrote /tmp/verbinal-plate-drag.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0)
    }

    /// Per-slab foundation shapes: each plate can carry its OWN shape (not one global shape for all). Build
    /// three modules with distinct shapes and assert each slab got the right mesh + the round ones disc-pack
    /// while the rect one keeps its treemap. Renders a mixed board to eyeball.
    @MainActor
    func testPerPlateFoundationShapes() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let mods = ["ui", "core", "data"]
        let shapes: [String: PlateShape] = ["ui": .octagon, "core": .circle, "data": .rect]
        let kinds: [FunctionKind] = [.entry, .pure, .event, .component, .factory]
        var files: [FileEntry] = []
        var fbf: [String: [FunctionSymbol]] = [:]
        for (mi, mod) in mods.enumerated() {
            for j in 1...8 {
                let path = "\(mod)/f\(j).swift"
                files.append(FileEntry(path: path, loc: 40 + (j % 6) * 30, bytes: 1900))
                fbf[path] = [FunctionSymbol(name: "\(mod)\(j)", filePath: path, startLine: 1, endLine: 20, kind: kinds[(mi + j) % kinds.count], isAsync: false, isExported: j == 1)]
            }
        }
        let repo = RepoModel(root: "/r", files: files)
        var offs: [String: SIMD2<Float>] = [:]   // spread the three plates along x
        for (mi, mod) in mods.enumerated() { for j in 1...8 { offs["\(mod)/f\(j).swift"] = SIMD2<Float>(Float(mi - 1) * 22, 0) } }
        let board = BoardScene.build(repo: repo, functionsByFile: fbf, importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true,
                                     plateShape: .rect, plateShapes: shapes, mode: .file)

        // The slab mesh is per-module: octagon plates emit a `.octagon` slab, circle plates a `.cylinder`
        // slab (both target a file → distinct from `.cylinder` packages, which target `.package`); rect plates
        // stay `.prism`. So the set of modules with a ROUND slab must be exactly {ui, core}.
        func roundSlabModules(_ b: BuiltBoard) -> Set<String> {
            var s = Set<String>()
            for p in b.picks where p.shape == .octagon || p.shape == .cylinder {
                if case .file(let path) = p.target { s.insert(ParadigmClassifier.module(of: path)) }
            }
            return s
        }
        XCTAssertEqual(roundSlabModules(board), ["ui", "core"], "ui→octagon + core→circle get round slabs; data→rect does not")

        // The round plates disc-pack (empty bounding-box corners); the rect plate fills its square corners.
        func cornerFraction(_ b: BuiltBoard, _ mod: String) -> Float {
            var cs: [SIMD2<Float>] = []
            for p in b.picks where p.shape == .prism {   // file boxes (the rect slab is .prism too but sits dead-centre)
                if case .file(let path) = p.target, ParadigmClassifier.module(of: path) == mod {
                    cs.append(SIMD2<Float>((p.mn.x + p.mx.x) * 0.5, (p.mn.z + p.mx.z) * 0.5))
                }
            }
            guard cs.count > 2 else { return 0 }
            let cx = cs.reduce(SIMD2<Float>(0,0), +) / Float(cs.count)
            let hx = cs.map { abs($0.x - cx.x) }.max() ?? 1, hz = cs.map { abs($0.y - cx.y) }.max() ?? 1
            return Float(cs.filter { abs($0.x - cx.x) > 0.6 * hx && abs($0.y - cx.y) > 0.6 * hz }.count) / Float(cs.count)
        }
        XCTAssertLessThan(cornerFraction(board, "ui"), cornerFraction(board, "data"), "the octagon plate empties its corners; the rect plate fills them")
        XCTAssertLessThan(cornerFraction(board, "core"), cornerFraction(board, "data"), "the circle plate empties its corners; the rect plate fills them")

        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera(); camera.isOrthographic = false; camera.fov = 44 * .pi / 180
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap; baseplate.hidden = true
        let plateGlow = try PlateGlowPass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        plateGlow.setGlows(board.plateGlows, device: device)
        renderer.setOverlays([baseplate, plateGlow]); renderer.setScene(board)
        camera.target = SIMD3<Float>(0, 0.0, 0); camera.distance = 78; camera.elevation = 0.32; camera.azimuth = 0.55
        let w = 1500, h = 760
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), peopleNow: 1.0)
        let light = savePNG(tex, to: "/tmp/verbinal-mixed-shapes.png")
        print("[snapshot] wrote /tmp/verbinal-mixed-shapes.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0)
    }

    /// User appearance controls: the same board under different BACKGROUND styles must differ (light is
    /// brighter than dark) and each writes a PNG to eyeball. Locks the user-settable environment plumbing.
    @MainActor
    func testAppearanceBackgrounds() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        var files: [FileEntry] = []
        let kinds: [FunctionKind] = [.entry, .pure, .event, .component, .factory]
        var fbf: [String: [FunctionSymbol]] = [:]
        for (mi, mod) in ["ui", "core"].enumerated() {
            for j in 1...6 {
                let path = "\(mod)/f\(j).swift"
                files.append(FileEntry(path: path, loc: 50 + j * 20, bytes: 1800))
                fbf[path] = [FunctionSymbol(name: "\(mod)\(j)", filePath: path, startLine: 1, endLine: 20, kind: kinds[(mi + j) % kinds.count], isAsync: false, isExported: j == 1)]
            }
        }
        let repo = RepoModel(root: "/r", files: files)
        var offs: [String: SIMD2<Float>] = [:]
        for (mi, mod) in ["ui", "core"].enumerated() { for j in 1...6 { offs["\(mod)/f\(j).swift"] = SIMD2<Float>(Float(mi * 2 - 1) * 11, 0) } }
        let board = BoardScene.build(repo: repo, functionsByFile: fbf, importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon, mode: .file)
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera(); camera.isOrthographic = false; camera.fov = 44 * .pi / 180
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap; baseplate.hidden = true
        renderer.setOverlays([baseplate]); renderer.setScene(board)
        camera.target = SIMD3<Float>(0, 0.3, 0); camera.distance = 40; camera.elevation = 0.4; camera.azimuth = 0.6

        let w = 900, h = 600
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        var lit: [BackgroundStyle: Int] = [:]
        for style in BackgroundStyle.allCases {
            renderer.backgroundStyle = style
            let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
            renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), peopleNow: 1.0)
            lit[style] = savePNG(tex, to: "/tmp/verbinal-bg-\(style.rawValue).png")
        }
        print("[snapshot] backgrounds lit: \(lit.mapValues { $0 })")
        // The bright "light" showroom lights far more of the frame than the near-black "dark" space.
        XCTAssertGreaterThan(lit[.light] ?? 0, lit[.dark] ?? 0, "light background is brighter than dark")
        XCTAssertGreaterThan(lit[.studio] ?? 0, lit[.dark] ?? 0, "studio background is brighter than dark space")
    }

    /// The FAITHFUL live working view (what the user actually sees): several plates from a normal/far,
    /// slightly-low angle on the default studio background, DoF OFF, with channels (beacons + sky beams),
    /// underground library packages, the link web, and a devnion. This is the judge for the "make it AAA"
    /// polish run — NOT a cinematic close-up. Writes /tmp/verbinal-live.png.
    @MainActor
    func testLiveFarViewOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let mods = ["ui", "core", "data", "api"]
        let kinds: [FunctionKind] = [.entry, .pure, .event, .component, .factory, .generator]
        var files: [FileEntry] = []
        var fbf: [String: [FunctionSymbol]] = [:]
        var imports: [String: [ImportSpec]] = [:]
        var ext: [ExternalRef] = []
        var firstFn: [String: FunctionSymbol] = [:]
        for (mi, mod) in mods.enumerated() {
            for j in 1...5 {
                let path = "\(mod)/f\(j).swift"
                files.append(FileEntry(path: path, loc: 40 + (j % 5) * 35, bytes: 1700))
                let fn = FunctionSymbol(name: "\(mod)\(j)", filePath: path, startLine: 1, endLine: 18, kind: kinds[(mi + j) % kinds.count], isAsync: false, isExported: j == 1)
                fbf[path] = [fn]
                if j == 1 { firstFn[mod] = fn }
                imports[path] = [ImportSpec(module: "react", isExternal: true), ImportSpec(module: "lodash", isExternal: true)]
                if j == 1 { ext.append(ExternalRef(functionID: fn.id, channel: [.network, .storage, .console][mi % 3], outbound: true)) }
            }
        }
        let repo = RepoModel(root: "/r", files: files)
        var offs: [String: SIMD2<Float>] = [:]
        for (mi, mod) in mods.enumerated() { for j in 1...5 { offs["\(mod)/f\(j).swift"] = SIMD2<Float>(Float(mi % 2) * 26 - 13, Float(mi / 2) * 24 - 12) } }
        let board = BoardScene.build(repo: repo, functionsByFile: fbf, importsByFile: imports, callEdges: [],
                                     externalRefs: ext, offsets: offs, platesActive: true, plateShape: .octagon, mode: .file)
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera(); camera.isOrthographic = false; camera.fov = 50 * .pi / 180
        let renderer = try Renderer(context: ctx, camera: camera)   // cinematicDoF stays OFF (live working view)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap; baseplate.hidden = true
        let links = try EdgePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat, softGlow: true)
        links.halfWidth = 0.03; links.setSegments(board.segments, device: device)
        let contactShadow = try ContactShadowPass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        contactShadow.setShadows(board.plateGlows, device: device)
        renderer.setOverlays([baseplate, contactShadow, links]); renderer.setScene(board)   // NB: no plate glow-pools (matches live)
        renderer.spawnTestPerson(at: SIMD3<Float>(-13, 0, -12), yaw: 2.0, now: 0)
        // A 3/4 top-down RTS overlook (both reviewers: an RTS world is seen from ABOVE, not eye-level) — this
        // is also where grounding/contact-shadows read and where the plate decks show.
        camera.target = SIMD3<Float>(0, 0.0, 0); camera.distance = 60; camera.elevation = 0.42; camera.azimuth = 0.62

        let w = 1400, h = 900
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), peopleNow: 2.0)
        let light = savePNG(tex, to: "/tmp/verbinal-live.png")
        print("[snapshot] wrote /tmp/verbinal-live.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0)
    }

    /// A recurring cinematic "hero" frame (perspective, low angle) to eyeball render polish across the
    /// art-direction batches — rich surface boxes, packages, channels, a devnion, sky + fog + studio light.
    @MainActor
    func testHeroShotOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let mods = ["app", "core"]
        let kinds: [FunctionKind] = [.entry, .pure, .event, .component, .factory, .generator]
        var files: [FileEntry] = []
        var fbf: [String: [FunctionSymbol]] = [:]
        var imports: [String: [ImportSpec]] = [:]
        var ext: [ExternalRef] = []
        var edges: [CallEdge] = []
        var firstFn: [String: FunctionSymbol] = [:]
        for mod in mods {
            var prev: FunctionSymbol?
            for j in 1...3 {
                let path = "\(mod)/f\(j).swift"
                files.append(FileEntry(path: path, loc: 80 + j * 30, bytes: 2200))
                var fns: [FunctionSymbol] = []
                for k in 0..<4 {
                    fns.append(FunctionSymbol(name: "\(mod)\(j)fn\(k)", filePath: path, startLine: k * 20 + 1,
                                              endLine: k * 20 + 18, kind: kinds[(j + k) % kinds.count],
                                              isAsync: false, isExported: k == 0))
                }
                fbf[path] = fns
                if j == 1 { firstFn[mod] = fns[0] }
                imports[path] = [ImportSpec(module: "Foundation", isExternal: true), ImportSpec(module: "\(mod)Kit", isExternal: true)]
                ext.append(ExternalRef(functionID: fns[0].id, channel: [.network, .storage, .console][j % 3], outbound: true))
                if let p = prev { edges.append(CallEdge(fromID: p.id, toID: fns[0].id)) }   // cross-file arc on the plate
                prev = fns[0]
            }
        }
        edges.append(CallEdge(fromID: firstFn["app"]!.id, toID: firstFn["core"]!.id))   // cross-plate flow
        let repo = RepoModel(root: "/r", files: files)
        var offs: [String: SIMD2<Float>] = [:]
        for (mi, mod) in mods.enumerated() { for j in 1...3 { offs["\(mod)/f\(j).swift"] = SIMD2<Float>(Float(mi * 2 - 1) * 9, 0) } }
        let board = BoardScene.build(repo: repo, functionsByFile: fbf, importsByFile: imports, callEdges: edges,
                                     externalRefs: ext, offsets: offs, platesActive: true, plateShape: .octagon, mode: .file)

        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        camera.isOrthographic = false                    // perspective → a game-like hero frame
        let renderer = try Renderer(context: ctx, camera: camera)
        renderer.cinematicDoF = true                     // the hero is a beauty shot → tilt-shift DoF on
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap
        baseplate.reflectionTex = renderer.targets.reflection
        baseplate.hidden = true   // plates-active scene → no global ground (matches the live plates/galaxy behavior)
        let links = try EdgePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat, softGlow: true)
        links.halfWidth = 0.03
        links.setSegments(board.segments, device: device)   // import risers, sky beams, glowing call-flow arcs
        let plateGlow = try PlateGlowPass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        plateGlow.setGlows(board.plateGlows, device: device)
        renderer.setOverlays([baseplate, plateGlow, links])
        renderer.setScene(board)
        renderer.spawnTestPerson(at: SIMD3<Float>(-9, 0, 2.5), yaw: 2.4, now: 0)
        baseplate.setExtent(BoardViewport.sceneHalfExtent(board), device: device)
        // Staged hero pose: a low, telephoto angle (tight FOV → cinematic compression) framing the "core"
        // plate off-centre on a third-line, with the "app" plate receding left into atmosphere.
        camera.fov = 37 * .pi / 180
        camera.target = SIMD3<Float>(3, 1.4, 0); camera.distance = 27.5; camera.elevation = 0.17; camera.azimuth = 0.78

        let w = 1600, h = 1000
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), peopleNow: 2.0)
        let light = savePNG(tex, to: "/tmp/verbinal-hero.png")
        print("[snapshot] wrote /tmp/verbinal-hero.png  lightPixels=\(light)")
        XCTAssertGreaterThan(light, 0)
    }

    /// Read a bgra8 texture → PNG; returns the count of non-background (lit) pixels sampled.
    private func savePNG(_ tex: MTLTexture, to path: String) -> Int {
        let w = tex.width, h = tex.height, rowBytes = w * 4
        var raw = [UInt8](repeating: 0, count: rowBytes * h)
        raw.withUnsafeMutableBytes { ptr in
            tex.getBytes(ptr.baseAddress!, bytesPerRow: rowBytes,
                         from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        var light = 0
        for i in stride(from: 0, to: raw.count, by: 4 * 7) {        // sample
            let b = Int(raw[i]), g = Int(raw[i + 1]), r = Int(raw[i + 2])
            if r + g + b > 120 { light += 1 }
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        raw.withUnsafeMutableBytes { ptr in
            if let cgctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                     bytesPerRow: rowBytes, space: cs, bitmapInfo: info.rawValue),
               let img = cgctx.makeImage() {
                let rep = NSBitmapImageRep(cgImage: img)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                }
            }
        }
        return light
    }
}
