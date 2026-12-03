import XCTest
import Metal
import AppKit
import simd
@testable import VerbinalCode

/// GIT-02: a glyph with a working-tree change glows in its state's colour — poked in place, kept across a new board,
/// and gone when the person turns the glow off. Rendered on the GPU and measured.
@MainActor
final class GitGlowRenderTests: XCTestCase {
    private func board() -> BuiltBoard {
        let grey = SIMD4<Float>(0.45, 0.47, 0.52, 1)
        let insts = [SIMD3<Float>(-3, 0, 0), SIMD3<Float>(3, 0, 0)].map {
            GPUInstance(model: translationMatrix($0) * scaleMatrix(SIMD3<Float>(4, 2, 4)), color: grey, roughness: 0.4)
        }
        let picks = insts.indices.map { i in
            PickEntry(shape: .prism, local: i, count: 1, mn: SIMD3(Float(i) * 6 - 5, 0, -2), mx: SIMD3(Float(i) * 6 - 1, 2, 2),
                      target: .file(i == 0 ? "edited.swift" : "clean.swift"))
        }
        return BuiltBoard(instancesByClass: [.prism: insts], picks: picks, fileRegions: [], dirRegions: [])
    }

    /// Mean colour (0…1 sRGB) around each box's projected top centre.
    private func render(_ renderer: Renderer, _ camera: Camera, _ device: MTLDevice) throws -> [SIMD3<Float>] {
        camera.target = SIMD3<Float>(0, 1, 0); camera.distance = 16; camera.elevation = 0.7; camera.azimuth = 0.3
        let w = 640, h = 480
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let vp = camera.viewProjection(aspect: Float(w) / Float(h))
        return [SIMD3<Float>(-3, 2, 0), SIMD3<Float>(3, 2, 0)].map { c in
            let p = vp * SIMD4<Float>(c.x, c.y, c.z, 1)
            let px = Int((p.x / p.w * 0.5 + 0.5) * Float(w)), py = Int((0.5 - p.y / p.w * 0.5) * Float(h))
            var sum = SIMD3<Float>.zero, n: Float = 0
            for y in (py - 6)...(py + 6) { for x in (px - 6)...(px + 6) {
                let i = (y * w + x) * 4
                sum += SIMD3(Float(bytes[i + 2]), Float(bytes[i + 1]), Float(bytes[i])) / 255; n += 1
            } }
            return sum / n
        }
    }

    func testAChangedGlyphGlowsInItsStatesColourAndOnlyWhileOn() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        renderer.gitBreathes = false
        renderer.setScene(board(), animate: false)
        let plain = try render(renderer, camera, device)

        renderer.setGitCodes(["file:edited.swift": GitChange.unstaged.glowCode])
        let unstaged = try render(renderer, camera, device)
        XCTAssertGreaterThan(unstaged[0].x - unstaged[0].z, plain[0].x - plain[0].z + 0.08, "the edited box turns warm (orange)")
        XCTAssertEqual(unstaged[1], plain[1], "the clean one is untouched")

        renderer.setScene(board(), animate: false)
        XCTAssertEqual(try render(renderer, camera, device)[0], unstaged[0], "a new board keeps the glow")

        renderer.setGitCodes(["file:edited.swift": GitChange.staged.glowCode])
        let staged = try render(renderer, camera, device)
        XCTAssertGreaterThan(staged[0].y - unstaged[0].y, 0.02, "staged is gold: more green in it than the hot orange")

        renderer.gitGlow.enabled = false
        let off = try render(renderer, camera, device)
        XCTAssertEqual(off[0].x, plain[0].x, accuracy: 0.01, "off is off")
    }
}
