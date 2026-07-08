import Metal

/// A full-screen vertical sky gradient behind everything — encoded AFTER the opaques at far depth,
/// so occluded sky pixels are early-z rejected (it used to be drawn first and fully shaded),
/// so the scene sits in atmosphere instead of on a flat clear color. Colors come from the shared uniform
/// prefix (skyZenith / skyHorizon / skyGround) so the renderer is their single source — and the same
/// horizon color feeds the geometry fog, so far plates dissolve into the sky.
final class SkyPass {
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) throws {
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct FSOut { float4 position [[position]]; float2 uv; };
        // Prefix of the shared uniforms, through the sky colors (appended after params1).
        \(sharedUniformsMSL)
        vertex FSOut sky_vtx(uint vid [[vertex_id]]) {
            float2 p = float2(float((vid << 1) & 2), float(vid & 2));   // (0,0)(2,0)(0,2)
            FSOut o;
            o.position = float4(p * 2.0 - 1.0, 1.0, 1.0);   // z=1 (far); depth write off
            o.uv = float2(p.x, 1.0 - p.y);                  // uv.y: 0 top → 1 bottom
            return o;
        }
        fragment float4 sky_frag(FSOut in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
            // Authored sRGB stops → linear (the composite re-encodes sRGB after AgX).
            float3 zen = u.skyZenith.rgb;    // uniforms arrive LINEAR (CPU pows once)
            float3 hor = u.skyHorizon.rgb;
            float3 gnd = u.skyGround.rgb;
            float y = in.uv.y;                       // 0 top → 1 bottom
            float hb = 0.60;                         // horizon band sits ~60% down
            float up = smoothstep(hb, 0.0, y);       // 1 toward the top (zenith)
            float dn = smoothstep(hb, 1.0, y);       // 1 toward the bottom (foreground)
            float3 c = mix(mix(hor, zen, up), gnd, dn);
            return float4(c, 1.0);   // dithered downstream in the composite (this 16f target is re-graded)
        }
        """
        let library = try device.makeLibrary(source: source, options: nil)
        guard let v = library.makeFunction(name: "sky_vtx"),
              let f = library.makeFunction(name: "sky_frag") else { throw RenderPassError.build }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = v
        desc.fragmentFunction = f
        desc.colorAttachments[0].pixelFormat = colorFormat
        desc.depthAttachmentPixelFormat = depthFormat
        desc.rasterSampleCount = RenderConfig.sampleCount
        self.pipeline = try device.makeRenderPipelineState(descriptor: desc)

        // Drawn AFTER the opaques at z=1 (far): lessEqual passes only where the depth buffer still
        // holds the clear value — every sky fragment behind geometry is early-z rejected instead of
        // shaded + overwritten (full-screen 4xMSAA HDR overdraw, every frame, on every GPU).
        guard let ds = MetalContext.makeDepthState(device: device, compare: .lessEqual, write: false) else { throw RenderPassError.build }
        self.depthState = ds
    }

    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer, slot: Int) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setFragmentBuffer(uniformBuffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}
