import Metal
import simd

/// Tilt-shift depth of field — the "is that a real miniature?" cue the art review flagged. A circle-of-
/// confusion from the prepass depth drives a golden-spiral bokeh gather of the resolved HDR: whatever sits
/// at the orbit target (focusDist = camera distance) stays razor-sharp; nearer/farther falls off, and the
/// out-of-focus emissive beacons bloom into soft bokeh discs (DoF runs BEFORE bloom). Tasteful, not f/1.2.
final class DoFPass {
    private let pipeline: MTLRenderPipelineState

    struct Uniforms {
        var invProj: simd_float4x4
        var params: SIMD4<Float>    // x=focusDist, y=focusRange, z=maxCoC(px), w unused
        var params2: SIMD4<Float>   // x=screenW, y=screenH
    }

    init(context: MetalContext) throws {
        // MSL lives in the shared postFX library (dof_frag) — the pass used to hand-roll its own
        // library, fullscreen vertex, and depth reconstruction (all duplicates of PostFXShaders').
        pipeline = try context.fullscreenPipeline(fragment: "dof_frag", format: RenderConfig.hdrFormat)
    }

    func encode(commandBuffer cmd: MTLCommandBuffer, hdr: MTLTexture, depth: MTLTexture, out: MTLTexture,
                invProj: simd_float4x4, focusDist: Float, focusRange: Float, maxCoC: Float, size: CGSize) {
        let r = MTLRenderPassDescriptor()
        r.colorAttachments[0].texture = out
        r.colorAttachments[0].loadAction = .dontCare
        r.colorAttachments[0].storeAction = .store
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: r) else { return }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(hdr, index: 0)
        enc.setFragmentTexture(depth, index: 1)
        var u = Uniforms(invProj: invProj,
                         params: SIMD4<Float>(focusDist, focusRange, maxCoC, 0),
                         params2: SIMD4<Float>(Float(size.width), Float(size.height), 0, 0))
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }
}
