import XCTest
import Metal
import simd
@testable import VerbinalCode

/// QA-02: a link, a cycle cage or a focus ribbon stays a LINE on screen — a few pixels wide whether the camera is
/// right on it or far away. (It was sized in world units, so `reveal_node` on a hub with cycles highlighted filled
/// the view with thick bars.) Rendered on the GPU through the real EdgePass, then measured in pixels.
@MainActor
final class LinkWidthRenderTests: XCTestCase {
    private let magenta = SIMD3<Float>(1.0, 0.16, 0.62)   // the cycle-cage colour

    /// The thickest run of cage-coloured pixels down any column near the middle of the frame.
    private func thickness(_ edges: EdgePass, _ renderer: Renderer, _ camera: Camera, distance: Float,
                           device: MTLDevice) throws -> Int {
        camera.target = SIMD3<Float>(0, 1, 0); camera.distance = distance; camera.elevation = 0.35; camera.azimuth = 0.4
        // a segment through the target, perpendicular to the view, so it crosses the frame side to side
        let fwd = simd_normalize(camera.target - camera.eye)
        let right = simd_normalize(simd_cross(fwd, SIMD3<Float>(0, 1, 0)))
        edges.setSegments([LineSeg(a: camera.target - right * 400, b: camera.target + right * 400, color: magenta)],
                          device: device)
        let w = 640, h = 480
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h,
                                                            mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        var thickest = 0
        for x in stride(from: w / 2 - 40, through: w / 2 + 40, by: 8) {
            var run = 0, best = 0
            for y in 0..<h {
                let i = (y * w + x) * 4   // BGRA
                let b = Int(bytes[i]), g = Int(bytes[i + 1]), r = Int(bytes[i + 2])
                if r > 140 && r > g + 60 && b > g + 10 { run += 1; best = max(best, run) } else { run = 0 }
            }
            thickest = max(thickest, best)
        }
        return thickest
    }

    func testACageEdgeIsAFewPixelsWideNearAndFar() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let cage = try EdgePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        cage.halfWidth = 0.06; cage.brightness = 2.4   // the cycle-highlight pass, as BoardViewport sets it
        renderer.setOverlays([cage])
        renderer.setScene(BuiltBoard(instancesByClass: [:], picks: [], fileRegions: [], dirRegions: []))

        let near = try thickness(cage, renderer, camera, distance: 1.2, device: device)
        let far = try thickness(cage, renderer, camera, distance: 260, device: device)
        XCTAssertGreaterThan(near, 0, "the cage is drawn close up")
        XCTAssertLessThanOrEqual(near, 7, "close up it stays a line, not a bar (was ~70 px)")
        XCTAssertGreaterThanOrEqual(far, 1, "far away it still shows")
        XCTAssertLessThanOrEqual(far, 7)

        // Control: the same measurement without the clamp sees the bar the QA report saw — so this test can fail.
        cage.pixelHalfWidth = SIMD2<Float>(0, .greatestFiniteMagnitude)
        let unclamped = try thickness(cage, renderer, camera, distance: 1.2, device: device)
        print("[link-width] near \(near) px · far \(far) px · unclamped near \(unclamped) px")
        XCTAssertGreaterThan(unclamped, 20, "world-sized, close up, the cage is a bar (\(unclamped) px)")
    }
}
