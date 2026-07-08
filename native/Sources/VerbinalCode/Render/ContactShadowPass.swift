import Metal
import simd

/// Subtractive contact-shadow discs that GROUND the floating district plates — the single highest-impact
/// "this is real 3D space" cue per the art review, and the deliberate INVERSE of the (rejected) additive
/// glow-pool: a soft, ground-aligned dark disc dropped onto an implied haze layer a little below each plate,
/// MULTIPLY-blended so it darkens the backdrop instead of glowing. Reuses the per-plate `PlateGlow` data
/// (centre + radius); colour is ignored. Drawn in the main HDR pass as an overlay with depth lessEqual + no
/// write, so solids in front occlude it and it only darkens the open haze around/under each plate.
final class ContactShadowPass: ScenePass {
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let device: MTLDevice
    private var discBuf = GrowBuffer()   // grow-only ring: no per-drag-frame allocation, no torn GPU read
    private var count = 0
    private(set) var shadows: [PlateGlow] = []   // last-set discs (so a live plate drag can rubber-band them)

    var drop: Float = 0.8        // how far below the plate the haze layer sits (close → reads as the plate's own shadow)
    var radiusScale: Float = 1.4 // disc a bit larger than the plate so the penumbra reads soft
    var strength: Float = 0.55   // darkening at the centre (1 = black, 0 = none)

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) throws {
        self.device = device
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        \(sharedUniformsMSL)
        \(sharedHelpersMSL)   // quadCorner (rest dead-stripped)
        struct Disc { float4 posRadius; float4 params; };   // params: x = drop, y = radiusScale, z = strength
        static_assert(sizeof(Disc) == 2 * \(MemoryLayout<SIMD4<Float>>.stride), "Disc vs the hand-packed SIMD4 pair layout drift");
        struct VOut { float4 position [[position]]; float2 uv; float strength; };
        vertex VOut cshadow_vtx(uint vid [[vertex_id]], uint iid [[instance_id]],
                                device const Disc* discs [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
            Disc d = discs[iid];
            float3 c = d.posRadius.xyz; float r = d.posRadius.w * d.params.y;
            c.y -= d.params.x;                                   // drop to the haze layer below the plate
            float2 corner = quadCorner(vid);
            float3 world = float3(c.x + corner.x * r, c.y, c.z + corner.y * r);   // GROUND-aligned (XZ) quad
            VOut o; o.position = u.viewProj * float4(world, 1.0); o.uv = corner; o.strength = d.params.z;
            return o;
        }
        fragment float4 cshadow_frag(VOut in [[stage_in]]) {
            float d = saturate(1.0 - length(in.uv));            // 1 at centre → 0 at rim
            float fall = d * d * (3.0 - 2.0 * d);               // smooth penumbra
            // MULTIPLY blend (src*dst): tint the darkening cool so it reads as a shadow, not a black hole.
            float3 mul = mix(float3(1.0), float3(0.30, 0.33, 0.42), fall * in.strength);
            return float4(mul, 1.0);
        }
        """
        let lib = try device.makeLibrary(source: source, options: nil)
        guard let v = lib.makeFunction(name: "cshadow_vtx"), let f = lib.makeFunction(name: "cshadow_frag") else { throw RenderPassError.build }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = v; d.fragmentFunction = f
        d.colorAttachments[0].pixelFormat = colorFormat
        d.colorAttachments[0].isBlendingEnabled = true
        d.colorAttachments[0].rgbBlendOperation = .add
        d.colorAttachments[0].sourceRGBBlendFactor = .destinationColor   // result = src.rgb * dst.rgb (multiply → darken)
        d.colorAttachments[0].destinationRGBBlendFactor = .zero
        d.colorAttachments[0].alphaBlendOperation = .add
        d.colorAttachments[0].sourceAlphaBlendFactor = .zero
        d.colorAttachments[0].destinationAlphaBlendFactor = .one
        d.depthAttachmentPixelFormat = depthFormat
        d.rasterSampleCount = RenderConfig.sampleCount
        self.pipeline = try device.makeRenderPipelineState(descriptor: d)

        // Occluded by nearer solids; darkens only the open haze.
        guard let ds = MetalContext.makeDepthState(device: device, compare: .lessEqual, write: false) else { throw RenderPassError.build }
        self.depthState = ds
    }

    func setShadows(_ discs: [PlateGlow], device: MTLDevice) {
        shadows = discs
        guard !discs.isEmpty else { discBuf.set([SIMD4<Float>]()); count = 0; return }
        // Pack centre+radius and the shared params into the Disc layout (two float4s).
        var packed: [SIMD4<Float>] = []
        packed.reserveCapacity(discs.count * 2)
        for g in discs {
            packed.append(g.posRadius)
            packed.append(SIMD4<Float>(drop, radiusScale, strength, 0))
        }
        discBuf.set(packed)
        count = discs.count
    }

    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer, slot: Int) {
        guard let buffer = discBuf.buffer(slot: slot, device: device), count > 0 else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }
}
