import Metal

/// Final fullscreen pass: tonemap (ACES) the resolved HDR scene into the sRGB destination (the live
/// drawable, or the snapshot harness's offscreen texture). The only pass that writes display pixels.
/// Bloom is added into this in A6.
final class CompositePass {
    enum CompositeError: Error { case build }

    private let pipeline: MTLRenderPipelineState
    var exposure: Float = 0.90         // a touch under 1 to protect the hottest box highlights from clipping flat
    var bloomIntensity: Float = 0.56   // wide dual-filter bloom accumulates 6 mips → pulled down so beacons don't blow out

    init(device: MTLDevice, drawableFormat: MTLPixelFormat) throws {
        let library = try device.makeLibrary(source: postFXShaderSource, options: nil)
        guard let vfn = library.makeFunction(name: "fullscreen_vtx"),
              let ffn = library.makeFunction(name: "composite_frag") else { throw CompositeError.build }
        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = vfn
        pd.fragmentFunction = ffn
        pd.colorAttachments[0].pixelFormat = drawableFormat
        pd.rasterSampleCount = 1
        self.pipeline = try device.makeRenderPipelineState(descriptor: pd)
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
