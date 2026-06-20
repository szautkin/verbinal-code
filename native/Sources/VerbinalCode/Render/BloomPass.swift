import Metal
import CoreGraphics

/// Subtle HDR bloom: soft-threshold the bright pixels (selection glow, sky-lit tops, future emissive
/// accents), then a few separable Gaussian iterations at half resolution. The composite adds the
/// result back before tonemapping. Returns the texture holding the final bloom.
final class BloomPass {
    enum Err: Error { case build }

    private let thresholdPipeline: MTLRenderPipelineState
    private let blurPipeline: MTLRenderPipelineState

    var threshold: Float = 1.25   // only true emissives (beacons/arcs/glints) bloom — not the lit box tops
    var knee: Float = 0.7
    var iterations = 4   // wider, softer halo around the emissive beacons / glowing arcs (cinematic)

    init(device: MTLDevice) throws {
        let lib = try device.makeLibrary(source: postFXShaderSource, options: nil)
        guard let v = lib.makeFunction(name: "fullscreen_vtx"),
              let th = lib.makeFunction(name: "bloom_threshold_frag"),
              let bl = lib.makeFunction(name: "bloom_blur_frag") else { throw Err.build }
        let p1 = MTLRenderPipelineDescriptor()
        p1.vertexFunction = v; p1.fragmentFunction = th
        p1.colorAttachments[0].pixelFormat = RenderConfig.hdrFormat; p1.rasterSampleCount = 1
        thresholdPipeline = try device.makeRenderPipelineState(descriptor: p1)
        let p2 = MTLRenderPipelineDescriptor()
        p2.vertexFunction = v; p2.fragmentFunction = bl
        p2.colorAttachments[0].pixelFormat = RenderConfig.hdrFormat; p2.rasterSampleCount = 1
        blurPipeline = try device.makeRenderPipelineState(descriptor: p2)
    }

    private func pass(_ cmd: MTLCommandBuffer, into target: MTLTexture, _ body: (MTLRenderCommandEncoder) -> Void) {
        let r = MTLRenderPassDescriptor()
        r.colorAttachments[0].texture = target
        r.colorAttachments[0].loadAction = .dontCare
        r.colorAttachments[0].storeAction = .store
        guard let e = cmd.makeRenderCommandEncoder(descriptor: r) else { return }
        body(e)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
    }

    @discardableResult
    func encode(commandBuffer cmd: MTLCommandBuffer, hdr: MTLTexture,
                bloomA: MTLTexture, bloomB: MTLTexture, size: CGSize) -> MTLTexture {
        let tw = Float(size.width), th = Float(size.height)
        pass(cmd, into: bloomA) { e in
            e.setRenderPipelineState(thresholdPipeline)
            e.setFragmentTexture(hdr, index: 0)
            var p = SIMD4<Float>(threshold, knee, 0, 0)
            e.setFragmentBytes(&p, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        }
        var src = bloomA, dst = bloomB
        for i in 0..<iterations {
            let step = Float(i + 1)   // grow the radius each pass (mip-like) → smooth wide halo, no constant-step ripple
            for dir in [SIMD4<Float>(step / tw, 0, 0, 0), SIMD4<Float>(0, step / th, 0, 0)] {
                pass(cmd, into: dst) { e in
                    e.setRenderPipelineState(blurPipeline)
                    e.setFragmentTexture(src, index: 0)
                    var d = dir
                    e.setFragmentBytes(&d, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
                }
                swap(&src, &dst)
            }
        }
        return src   // final bloom
    }
}
