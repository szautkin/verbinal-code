import Metal

/// Final fullscreen pass: tonemap (ACES) the resolved HDR scene into the sRGB destination (the live
/// drawable, or the snapshot harness's offscreen texture). The only pass that writes display pixels.
/// Bloom is added into this in A6.
final class CompositePass {

    private let pipeline: MTLRenderPipelineState
    var exposure: Float = 0.90         // a touch under 1 to protect the hottest box highlights from clipping flat
    var bloomIntensity: Float = 0.15   // restrained: a beacon should glow softly, never blow into a white blob

    init(context: MetalContext, drawableFormat: MTLPixelFormat) throws {
        self.pipeline = try context.fullscreenPipeline(fragment: "composite_frag", format: drawableFormat)
    }

    func encode(into enc: MTLRenderCommandEncoder, hdr: MTLTexture, bloom: MTLTexture) {
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(hdr, index: 0)
        enc.setFragmentTexture(bloom, index: 1)
        let aspect = hdr.height > 0 ? Float(hdr.width) / Float(hdr.height) : 1
        var params = SIMD4<Float>(exposure, bloomIntensity, aspect, 0)   // z = aspect (circular vignette)
        enc.setFragmentBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}
