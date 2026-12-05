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

    // testGroupBoundingBoxFromPicks moved device-free → RenderValueTests (ScenePicker.boundingBox; the
    // Renderer only forwarded to it). The GPU group-OUTLINE render stays below.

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

    /// Tracer bullet for DecalPass: BOTH draw branches (flat spray tag + camera-facing billboard
    /// label) actually rasterize on the GPU — the pass had zero snapshot coverage, so a broken
    /// pipeline would have shipped silently as "no decals anywhere".
    @MainActor
    func testDecalsRenderOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let decals = try DecalPass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        renderer.setOverlays([decals])
        renderer.setScene(syntheticBoard())

        // A solid 8×8 white texture — decal content is irrelevant, only that the quad rasterizes.
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 8, height: 8, mipmapped: false)
        td.usage = [.shaderRead]; td.storageMode = .shared
        let white = try XCTUnwrap(device.makeTexture(descriptor: td))
        var px = [UInt8](repeating: 255, count: 8 * 8 * 4)
        white.replace(region: MTLRegionMake2D(0, 0, 8, 8), mipmapLevel: 0, withBytes: &px, bytesPerRow: 8 * 4)

        camera.target = SIMD3<Float>(0, 1.5, 0); camera.distance = 30; camera.elevation = 0.9; camera.azimuth = 0.7
        let w = 640, h = 480
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))

        func render() -> Int {
            renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
            return savePNG(tex, to: "/tmp/verbinal-decals.png")
        }
        decals.setDecals([])
        let bare = render()
        var flat = matrix_identity_float4x4          // 6×6 flat tag above the board centre
        flat.columns.0.x = 6; flat.columns.2.z = 6
        flat.columns.3 = SIMD4<Float>(0, 6, 0, 1)
        decals.setDecals([DecalPass.Decal(model: flat, texture: white)])
        let withFlat = render()
        XCTAssertNotEqual(withFlat, bare, "the FLAT decal branch changed pixels")
        decals.setDecals([DecalPass.Decal(model: flat, texture: white, billboard: true)])
        let withBillboard = render()
        XCTAssertNotEqual(withBillboard, bare, "the BILLBOARD decal branch changed pixels")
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

    /// Phase C: the archipelago layout renders ISOLATED OCTAGON ISLANDS — one per clustering base, spread
    /// across the plane and joined by cross-island call arcs (writes /tmp/verbinal-bases.png). Mirrors
    /// AppModel.basesMode: cluster → baseFileOffsets (separation) → build with baseOf (per-base octagon slabs).
    @MainActor
    func testArchipelagoRendersOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        // One top-level module `src`: a cohesive store hub + decoupled role/shared subtrees → many islands.
        let paths = [
            "src/store/slices/a", "src/store/sagas/b", "src/store/selectors/c",
            "src/roles/guardian/home", "src/roles/guardian/card",
            "src/roles/coach/home", "src/roles/coach/list",
            "src/roles/skater/home",
            "src/shared/ui", "src/shared/forms",
        ]
        let files = paths.map { FileEntry(path: $0 + ".ts", loc: 240, bytes: 5000) }
        let repo = RepoModel(root: "/tmp/bases", files: files)
        func fn(_ p: String) -> FunctionSymbol { FunctionSymbol(name: "fn", filePath: p + ".ts", startLine: 1, endLine: 40, kind: .impure, isAsync: false, isExported: true) }
        let byFile = Dictionary(grouping: paths.map { fn($0) }, by: { $0.filePath })
        let id: (String) -> String = { "\($0).ts#fn#0" }
        var calls: [CallEdge] = [
            CallEdge(fromID: id("src/store/slices/a"), toID: id("src/store/sagas/b")),       // store internal (hub)
            CallEdge(fromID: id("src/store/sagas/b"), toID: id("src/store/selectors/c")),
            CallEdge(fromID: id("src/store/selectors/c"), toID: id("src/store/slices/a")),
            CallEdge(fromID: id("src/roles/guardian/home"), toID: id("src/roles/guardian/card")),  // intra-role cohesion
            CallEdge(fromID: id("src/roles/coach/home"), toID: id("src/roles/coach/list")),
            CallEdge(fromID: id("src/shared/ui"), toID: id("src/shared/forms")),
        ]
        for r in ["src/roles/guardian/home", "src/roles/coach/home", "src/roles/skater/home", "src/shared/ui"] {
            calls.append(CallEdge(fromID: id(r), toID: id("src/store/slices/a")))            // every island → store hub
        }
        let graph = CodeGraph.build(repo: repo, functionsByFile: byFile, importsByFile: [:], callEdges: calls, externalRefs: [])
        let partition = BaseClustering.cluster(graph)
        let offsets = BoardLayout.baseFileOffsets(repo: repo, baseByFile: partition.baseByFile) ?? [:]
        let board = BoardScene.build(repo: repo, functionsByFile: byFile, importsByFile: [:], callEdges: calls,
                                     externalRefs: [], offsets: offsets, platesActive: true,
                                     baseOf: partition.baseByFile, baseLinks: partition.links, mode: .file)

        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap
        // Feed an EdgePass the link segments (call arcs + the bundled inter-base ribbons) so they render.
        let edges = try EdgePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat, softGlow: true)
        edges.brightness = 1.0
        edges.setSegments(board.segments, device: device)
        renderer.setOverlays([baseplate, edges])
        renderer.setScene(board)
        camera.target = SIMD3<Float>(0, 1.0, 0); camera.distance = 80; camera.elevation = 0.6; camera.azimuth = 0.7

        let w = 1200, h = 820
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        let light = savePNG(tex, to: "/tmp/verbinal-bases.png")
        print("[snapshot] wrote /tmp/verbinal-bases.png  lightPixels=\(light)  bases=\(partition.bases.count) hubs=\(partition.bases.filter { $0.isHub }.count)")
        XCTAssertGreaterThan(light, 0)
        XCTAssertGreaterThanOrEqual(partition.bases.count, 4, "the archipelago has several islands")
    }

    /// Focus-dim footprint in BASES mode: setFocus(baseID) must resolve via the build's plate bounds. The old
    /// code only matched ParadigmClassifier.module(of:), which an island/base key never equals, so the
    /// "pop the active island, dim the rest" effect was dead in the archipelago (the default view).
    @MainActor
    func testFocusUsesPlateBoundsForBaseKeyInBasesMode() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let paths = ["alpha/a1", "alpha/a2", "beta/b1", "beta/b2"]
        let files = paths.map { FileEntry(path: $0 + ".ts", loc: 100, bytes: 1000) }
        let repo = RepoModel(root: "/tmp/bf", files: files)
        func fn(_ p: String) -> FunctionSymbol { FunctionSymbol(name: "fn", filePath: p + ".ts", startLine: 1, endLine: 20, kind: .impure, isAsync: false, isExported: true) }
        let byFile = Dictionary(grouping: paths.map { fn($0) }, by: { $0.filePath })
        let graph = CodeGraph.build(repo: repo, functionsByFile: byFile, importsByFile: [:], callEdges: [], externalRefs: [])
        let partition = BaseClustering.cluster(graph)
        let offsets = BoardLayout.baseFileOffsets(repo: repo, baseByFile: partition.baseByFile) ?? [:]
        let board = BoardScene.build(repo: repo, functionsByFile: byFile, importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offsets, platesActive: true,
                                     baseOf: partition.baseByFile, baseLinks: partition.links, mode: .file)
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let renderer = try Renderer(context: ctx, camera: Camera())
        renderer.setScene(board)
        let baseID = try XCTUnwrap(partition.baseByFile["alpha/a1.ts"], "alpha clusters into a base")
        renderer.setFocus(module: baseID)            // a BASE id, NOT a paradigm module
        let r = renderer.focusRectForTest            // (minX, minZ, maxX, maxZ)
        XCTAssertGreaterThan(r.z, r.x, "the base-key focus footprint resolved (degenerate/zero when setFocus only matched paradigm modules)")
        XCTAssertGreaterThan(r.w, r.y, "…non-degenerate in Z too")
    }

    /// Focus-dim footprint for a USER SLAB key: the SlabsPanel "Files" button (IslandFocus) and focus_base
    /// both focus `slab:` keys — setFocus must resolve those through the slab's free-zone plate bounds,
    /// including an EMPTY slab (its zone renders regardless of content).
    @MainActor
    func testFocusResolvesSlabZoneKeys() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let paths = ["alpha/a1", "alpha/a2"]
        let files = paths.map { FileEntry(path: $0 + ".ts", loc: 100, bytes: 1000) }
        let repo = RepoModel(root: "/tmp/sf", files: files)
        var req = BoardBuildRequest(repo: repo, functionsByFile: [:], importsByFile: [:],
                                    callEdges: [], externalRefs: [], mode: .file)
        req.platesActive = true
        req.baseOf = ["alpha/a1.ts": "slab:claims", "alpha/a2.ts": "base:alpha"]
        req.slabZones = ["slab:claims": SlabZone(center: SIMD2<Float>(30, -10), radius: 5),
                         "slab:empty":  SlabZone(center: SIMD2<Float>(-40, 25), radius: 4)]
        let board = BoardScene.build(req)
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let renderer = try Renderer(context: ctx, camera: Camera())
        renderer.setScene(board)
        for (key, zone) in [("slab:claims", SIMD2<Float>(30, -10)), ("slab:empty", SIMD2<Float>(-40, 25))] {
            renderer.setFocus(module: key)
            let r = renderer.focusRectForTest   // (minX, minZ, maxX, maxZ)
            XCTAssertGreaterThan(r.z, r.x, "\(key): slab-key focus footprint resolved")
            XCTAssertEqual((r.x + r.z) * 0.5, zone.x, accuracy: 1.0, "\(key): lit zone centred on the slab's own centre")
            XCTAssertEqual((r.y + r.w) * 0.5, zone.y, accuracy: 1.0, "\(key): …in Z too")
        }
    }

    /// The scene MEMBERSHIP INDEX (the slab→children hierarchy): every pick is tagged with its island, so a
    /// plate move can gather exactly that slab's column. Build-only (no GPU). Locks: parallel to picks, each
    /// file → its base, each plate slab → its own id.
    func testPickIslandTagsEachGlyphWithItsIsland() {
        let paths = ["alpha/a1", "alpha/a2", "beta/b1", "beta/b2"]
        let files = paths.map { FileEntry(path: $0 + ".ts", loc: 100, bytes: 1000) }
        let repo = RepoModel(root: "/tmp/pi", files: files)
        func fn(_ p: String) -> FunctionSymbol { FunctionSymbol(name: "fn", filePath: p + ".ts", startLine: 1, endLine: 20, kind: .impure, isAsync: false, isExported: true) }
        let byFile = Dictionary(grouping: paths.map { fn($0) }, by: { $0.filePath })
        let graph = CodeGraph.build(repo: repo, functionsByFile: byFile, importsByFile: [:], callEdges: [], externalRefs: [])
        let partition = BaseClustering.cluster(graph)
        let offsets = BoardLayout.baseFileOffsets(repo: repo, baseByFile: partition.baseByFile) ?? [:]
        let board = BoardScene.build(repo: repo, functionsByFile: byFile, importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offsets, platesActive: true,
                                     baseOf: partition.baseByFile, baseLinks: partition.links, mode: .file)
        XCTAssertEqual(board.pickIsland.count, board.picks.count, "the island index is parallel to picks")
        var checkedFile = false, checkedBase = false
        for (i, p) in board.picks.enumerated() {
            switch p.target {
            case .file(let path): XCTAssertEqual(board.pickIsland[i], partition.baseByFile[path], "file \(path) tagged with its base island"); checkedFile = true
            case .base(let id):   XCTAssertEqual(board.pickIsland[i], id, "a plate slab is its own island"); checkedBase = true
            default: break
            }
        }
        XCTAssertTrue(checkedFile, "saw at least one file pick"); XCTAssertTrue(checkedBase, "saw at least one plate pick")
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

    /// The hover rim (flag 5): hovering a file changes the rendered frame; hover-off restores it EXACTLY
    /// (the setHover restore invariant, checked byte-for-byte — renderFrameForTest is deterministic).
    @MainActor
    func testHoverRimRendersAndRestoresExactly() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let board = syntheticBoard()
        renderer.setScene(board, animate: false)
        camera.target = SIMD3<Float>(0, 1.5, 0); camera.distance = 46; camera.elevation = 0.55; camera.azimuth = 0.7

        let w = 640, h = 480
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        func grab() -> [UInt8] {
            renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            return bytes
        }
        var id = ""
        if case .file(let p)? = board.picks.first(where: { if case .file = $0.target { return true }; return false })?.target { id = "file:" + p }
        let base = grab()
        renderer.setHover(id: id)
        let hovered = grab()
        XCTAssertNotEqual(hovered, base, "the hover rim visibly changes the frame")
        renderer.setHover(id: nil)
        XCTAssertEqual(grab(), base, "hover-off restores the exact pre-hover frame (flag restore is lossless)")
    }

    /// The command-flash is a real PULSE: at phase ~0 it visibly pops; near the end of its 0.6s it has
    /// (almost) fully decayed. Compared per-time-slice against unflashed baselines, since other time-driven
    /// elements (dust) also move between slices.
    @MainActor
    func testCommandFlashPulsesAndDecays() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        // A hand-built island: one broad slab whose pick is a .base plate (what flashIsland targets).
        let model = translationMatrix(SIMD3<Float>(0, 0, 0)) * scaleMatrix(SIMD3<Float>(8, 0.4, 8))
        let inst = GPUInstance(model: model, color: SIMD4<Float>(0.7, 0.7, 0.72, 1), roughness: 0.6)
        let pick = PickEntry(shape: .prism, local: 0, count: 1,
                             mn: SIMD3<Float>(-4, 0, -4), mx: SIMD3<Float>(4, 0.4, 4), target: .base("base:x"))
        let board = BuiltBoard(instancesByClass: [.prism: [inst]], picks: [pick], fileRegions: [], dirRegions: [])
        renderer.setScene(board, animate: false)   // scene clock ≈ 1000 by renderFrameForTest's `time`
        camera.target = SIMD3<Float>(0, 0.5, 0); camera.distance = 30; camera.elevation = 0.6; camera.azimuth = 0.7

        let w = 480, h = 360
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        func grab(_ time: Float) -> [UInt8] {
            renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), time: time)
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            return bytes
        }
        func diff(_ a: [UInt8], _ b: [UInt8]) -> Int { zip(a, b).reduce(0) { $0 + ($1.0 != $1.1 ? 1 : 0) } }
        let base0 = grab(1000), base59 = grab(1000.59)
        // The flash's phase origin is WALL-clock — `flashStart - sceneSetTime`, both `CACurrentMediaTime()` — so
        // every millisecond spent rendering the baselines above pushed it later in scene time. On a fast GPU
        // that was ~50 ms and harmless; on a CI runner's virtual GPU (pipeline warm-up on the first frames) it
        // was hundreds, and the "late" frame landed mid-pulse. Re-seat the scene clock right before flashing
        // so the origin is scene-time 1000 to within microseconds, whatever the GPU.
        renderer.setScene(board, animate: false)
        renderer.flashIsland("base:x")                     // flash phase origin = scene-time 1000 (+µs)
        let pop = grab(1000), late = grab(1000.59)
        let dPop = diff(pop, base0), dLate = diff(late, base59)
        XCTAssertGreaterThan(dPop, 1000, "at phase 0 the pulse visibly pops (many changed bytes)")
        XCTAssertLessThan(dLate, dPop / 2, "near the end of the 0.6s the pulse has (mostly) decayed")
    }

    /// Rebuild morph: a rebuild with `morph: true` does NOT hard-cut — the matched pick is seated at its
    /// OLD spot the moment the new scene lands (frame == the old layout, byte-exact), and finishMorph()
    /// lands it on the new layout (frame == a fresh build of it, byte-exact).
    @MainActor
    func testRebuildMorphSeatsOldPositionThenLandsFinal() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        func board(x: Float) -> BuiltBoard {
            let model = translationMatrix(SIMD3<Float>(x, 0, 0)) * scaleMatrix(SIMD3<Float>(2.5, 2, 2.5))
            let inst = GPUInstance(model: model, color: SIMD4<Float>(0.85, 0.4, 0.3, 1), roughness: 0.5)
            let pick = PickEntry(shape: .prism, local: 0, count: 1,
                                 mn: SIMD3<Float>(x - 1.25, 0, -1.25), mx: SIMD3<Float>(x + 1.25, 2, 1.25),
                                 target: .file("mover.swift"))
            return BuiltBoard(instancesByClass: [.prism: [inst]], picks: [pick], fileRegions: [], dirRegions: [])
        }
        camera.target = SIMD3<Float>(0, 1, 0); camera.distance = 40; camera.elevation = 0.55; camera.azimuth = 0.7
        let w = 480, h = 360
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        func grab() -> [UInt8] {
            renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            return bytes
        }
        renderer.setScene(board(x: 8), animate: false)      // reference: the NEW layout, built cold
        let atNew = grab()
        renderer.setScene(board(x: -8), animate: false)     // the OLD layout on screen
        let atOld = grab()
        XCTAssertNotEqual(atOld, atNew, "precondition: the two layouts render differently")
        renderer.setScene(board(x: 8), animate: false, morph: true)   // the rebuild lands…
        XCTAssertTrue(renderer.morphActive)
        XCTAssertEqual(grab(), atOld, "…but the box is SEATED where it was — no hard cut on the rebuild frame")
        renderer.finishMorph()
        XCTAssertFalse(renderer.morphActive)
        XCTAssertEqual(grab(), atNew, "finishMorph lands the box exactly on the new layout")
    }

    // testMarqueeProjection moved device-free → RenderValueTests (ScenePicker.idsInScreenRect + Camera's
    // view-projection; both GPU-free — the Renderer only forwarded the matrix in).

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

        camera.target = SIMD3<Float>(8, 0.85, 0.12); camera.distance = 5.0; camera.elevation = 0.32; camera.azimuth = 0.4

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
        // The slab-count value check is device-free → RenderValueTests.testPlateSlabsAddOnePerModule.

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
        print("[snapshot] wrote /tmp/verbinal-plates.png  lightPixels=\(light)")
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
        // The elevation value check (outer plate floats above inner) is device-free →
        // RenderValueTests.testGalaxyOuterPlateFloatsAboveInner.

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

        // The focused build: "core"'s SLAB brightens (the dim of the others is a shader runtime effect keyed
        // on focusRect — not baked). The build-side value checks (emissive + brighter focused slab, plate
        // centres exposed, file boxes keep full colour) are device-free →
        // RenderValueTests.testPlateFocusBuildBrightensTheFocusedSlab.
        let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon,
                                     focusedModule: "core", mode: .file)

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

    // testRotatedPlateFunctionPickBeatsPlate + testRotatedPlateSmallFunctionStaysPickable moved device-free
    // → RenderValueTests: the build (backdrop/obb) and the ray-OBB resolution both run on the GPU-free
    // ScenePicker that Renderer.pick forwards to — no device needed.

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

        // The rotation value checks (the spun module's box centroid moves; the other plate is untouched) are
        // device-free → RenderValueTests.testPlateRotationMovesOnlyTheSpunPlate.
        let spun = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                    externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon,
                                    rotations: ["core": simd_quatf(angle: .pi / 4, axis: SIMD3<Float>(0, 1, 0))], mode: .file)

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
        // The build-side value checks (package resistors below + sky channels above + the cross-plate call
        // arc dropping to the floor and climbing the far plate) are device-free →
        // RenderValueTests.testPerPlateThreeTierBuild.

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
        // The disc-packing value check (octagon plate empties the bounding-box corners vs rect) is
        // device-free → RenderValueTests.testOctagonPlateEmptiesCornersVsRect.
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
        // The per-plate-shape value checks (each module's slab mesh + the round plates disc-packing their
        // corners empty) are device-free → RenderValueTests.testPerPlateFoundationShapesBuild.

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

    /// Blueprint Mode spike 0.3: four planned parts of the sign-up chain — empty slabs on three tiers, each with its
    /// role's silhouette standing on it as a GHOST (flags 0x400: dithered faces, solid glowing rim, no shadow, no AO).
    /// Writes /tmp/verbinal-blueprint-ghosts.png (and -solid.png, the same shells as solids) for judging the look.
    @MainActor
    func testBlueprintGhostsOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let m = AppModel(defaults: UserDefaults(suiteName: "VerbinalTest.ghosts")!, autoLoadOnInit: false, liveWatcher: false)
        m.repo = RepoModel(root: "/r", files: [])
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        let parts: [(String, String, Float, Float, ShapeClass)] = [
            ("Sign-Up Entry", "#F59E0B", -45, 20, .cone), ("Validate Access", "#3B82F6", -15, 10, .prism),
            ("Account Store", "#10B981", 15, 0, .cylinder), ("Route Dashboard", "#06B6D4", 45, 10, .octahedron)]
        var steps: [[String: Any]] = parts.map { ["tool": "create_slab", "args": ["name": $0.0, "under": "x/\($0.0)", "color": $0.1]] }
        steps += parts.map { ["tool": "set_island", "args": ["id": $0.0, "x": Double($0.2), "z": 0.0, "y": Double($0.3)]] }
        let r = VerbinalTools.all(model: m).first { $0.name == "apply_changes" }!.invoke(["steps": steps])
        XCTAssertTrue(r.hasPrefix("applied"), r)
        let request = try XCTUnwrap(m.geometryBuildRequest())
        let base = BoardScene.build(request)
        func withShells(ghost: Bool) -> BuiltBoard {
            var board = base
            for (i, p) in parts.enumerated() {
                let key = m.overlay.slabs.first { $0.name == p.0 }!.id
                guard let b = board.plateBounds[key], let c = board.plateCenters[key] else { XCTFail("no plate for \(p.0)"); continue }
                XCTAssertEqual(c.y - 1.5, p.3, accuracy: 0.01, "\(p.0) stands at its own height though it has no files")
                let w = b.w * 0.62, h: Float = 9
                let model = translationMatrix(SIMD3<Float>(c.x, c.y - 1.5 + 1.2, c.z)) * scaleMatrix(SIMD3<Float>(w, h, w))
                let rgb = BoardLayout.parseHexColor(p.1) ?? SIMD3(1, 1, 1)
                let flags: UInt32 = ghost ? (0x400 | (i == 1 ? 0x800 : 0)) : 0
                board.instancesByClass[p.4, default: []].append(GPUInstance(model: model, color: SIMD4(rgb, 1), flags: flags, roughness: 0.4))
            }
            return board
        }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        camera.isOrthographic = false
        let renderer = try Renderer(context: ctx, camera: camera)
        let plateGlow = try PlateGlowPass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        plateGlow.setGlows(base.plateGlows, device: device)
        renderer.setOverlays([plateGlow])
        camera.target = SIMD3<Float>(0, 9, 0); camera.distance = 78; camera.elevation = 0.32; camera.azimuth = 0.5
        let w = 1400, h = 800
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        func shot(_ ghost: Bool, _ path: String) -> [UInt8] {
            renderer.setScene(withShells(ghost: ghost), animate: false)
            renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
            _ = savePNG(tex, to: path)
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            return bytes
        }
        let ghosts = shot(true, "/tmp/verbinal-blueprint-ghosts.png")
        let solids = shot(false, "/tmp/verbinal-blueprint-ghosts-solid.png")
        let differ = stride(from: 0, to: ghosts.count, by: 4).filter { i in (0..<3).contains { abs(Int(ghosts[i + $0]) - Int(solids[i + $0])) > 24 } }.count
        print("[snapshot] wrote /tmp/verbinal-blueprint-ghosts.png  pixels that differ from solid: \(differ)")
        XCTAssertGreaterThan(differ, w * h / 400, "a ghost reads differently from a solid")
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
