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

        // Mid-reveal frame (boxes partway risen + faded in) — assemble-in animation.
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), time: 0.45)
        let midLight = savePNG(tex, to: "/tmp/verbinal-reveal.png")
        print("[snapshot] wrote /tmp/verbinal-reveal.png (t=0.45)  lightPixels=\(midLight)")
        XCTAssertLessThan(midLight, light, "mid-reveal should show fewer lit pixels than the settled board")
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
