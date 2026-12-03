import XCTest
import Metal
import AppKit
import simd
@testable import VerbinalCode

/// QA-05: a colour the person (or an assistant for them) chose reads as that colour — the lit glyph keeps its
/// saturation instead of the grey-washed half it had (#10B981 drew #469372). Built-in colours keep today's look.
@MainActor
final class ChosenColorRenderTests: XCTestCase {
    func testLegendColoursAreMarkedChosenAndBuiltInsAreNot() {
        var legend = BoardLegend.default
        XCTAssertFalse(legend.resolveFunction(id: "f", kind: .pure, construct: nil, builtinShape: .prism,
                                              builtinColor: SIMD3(0.3, 0.3, 0.4)).chosenColor)
        legend.functionKindStyles[.pure] = PrimitiveStyle(color: SIMD3(0.06, 0.73, 0.51))
        XCTAssertTrue(legend.resolveFunction(id: "f", kind: .pure, construct: nil, builtinShape: .prism,
                                             builtinColor: SIMD3(0.3, 0.3, 0.4)).chosenColor)
    }

    /// Mean HSV saturation and value of the pixels around the projected top centre of each box.
    func testAChosenColourKeepsItsSaturationWhenLit() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let green = SIMD4<Float>(0x10 / 255.0, 0xB9 / 255.0, 0x81 / 255.0, 1)   // the report's #10B981
        var insts: [GPUInstance] = []
        let centres: [SIMD3<Float>] = [SIMD3(-3, 0, 0), SIMD3(3, 0, 0)]
        for (i, c) in centres.enumerated() {
            var inst = GPUInstance(model: translationMatrix(c) * scaleMatrix(SIMD3<Float>(4, 2, 4)), color: green,
                                   roughness: 0.38)
            inst.chroma = i == 1 ? 1 : 0
            insts.append(inst)
        }
        renderer.setScene(BuiltBoard(instancesByClass: [.prism: insts], picks: [], fileRegions: [], dirRegions: []))
        camera.target = SIMD3<Float>(0, 1, 0); camera.distance = 16; camera.elevation = 0.8; camera.azimuth = 0.3
        let w = 800, h = 600
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let vp = camera.viewProjection(aspect: Float(w) / Float(h))
        func hsv(around c: SIMD3<Float>) -> (s: CGFloat, v: CGFloat) {
            let p = vp * SIMD4<Float>(c.x, 2, c.z, 1)
            let px = Int((p.x / p.w * 0.5 + 0.5) * Float(w)), py = Int((0.5 - p.y / p.w * 0.5) * Float(h))
            var ss: CGFloat = 0, vv: CGFloat = 0, n: CGFloat = 0
            for y in (py - 8)...(py + 8) { for x in (px - 8)...(px + 8) {
                let i = (y * w + x) * 4   // BGRA
                let col = NSColor(srgbRed: CGFloat(bytes[i + 2]) / 255, green: CGFloat(bytes[i + 1]) / 255,
                                  blue: CGFloat(bytes[i]) / 255, alpha: 1)
                ss += col.saturationComponent; vv += col.brightnessComponent; n += 1
            } }
            return (ss / n, vv / n)
        }
        let plain = hsv(around: centres[0]), chosen = hsv(around: centres[1])
        print(String(format: "[chosen-colour] built-in look S %.2f V %.2f · chosen S %.2f V %.2f", plain.s, plain.v, chosen.s, chosen.v))
        XCTAssertGreaterThanOrEqual(chosen.s, 0.65, "a chosen #10B981 stays clearly green (its own saturation is 0.92)")
        XCTAssertGreaterThanOrEqual(chosen.v, 0.45)
        XCTAssertGreaterThan(chosen.s, plain.s + 0.1, "and is more saturated than the same colour without the mark")
    }
}
