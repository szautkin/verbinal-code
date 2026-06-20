import Metal

/// A full-screen vertical sky gradient drawn behind everything (first in the main pass, no depth write),
/// so the scene sits in atmosphere instead of on a flat clear color. Colors come from the shared uniform
/// prefix (skyZenith / skyHorizon / skyGround) so the renderer is their single source — and the same
/// horizon color feeds the geometry fog, so far plates dissolve into the sky.
final class SkyPass {
    enum PassError: Error { case build }
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) throws {
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct FSOut { float4 position [[position]]; float2 uv; };
        // Prefix of the shared uniforms, through the sky colors (appended after params1).
        struct U {
            float4x4 viewProj; float4 lightDir; float4 cameraPos; float4x4 lightViewProj;
            float4 skyColor; float4 groundColor; float4 lightColor; float4 params0; float4 params1;
            float4 skyZenith; float4 skyHorizon; float4 skyGround;
        };
        vertex FSOut sky_vtx(uint vid [[vertex_id]]) {
            float2 p = float2(float((vid << 1) & 2), float(vid & 2));   // (0,0)(2,0)(0,2)
            FSOut o;
            o.position = float4(p * 2.0 - 1.0, 1.0, 1.0);   // z=1 (far); depth write off
            o.uv = float2(p.x, 1.0 - p.y);                  // uv.y: 0 top → 1 bottom
            return o;
        }
        fragment float4 sky_frag(FSOut in [[stage_in]], constant U& u [[buffer(1)]]) {
            // Authored sRGB stops → linear (the composite re-encodes sRGB after ACES).
            float3 zen = pow(max(u.skyZenith.rgb,  0.0), 2.2);
            float3 hor = pow(max(u.skyHorizon.rgb, 0.0), 2.2);
            float3 gnd = pow(max(u.skyGround.rgb,  0.0), 2.2);
            float y = in.uv.y;                       // 0 top → 1 bottom
            float hb = 0.60;                         // horizon band sits ~60% down
            float up = smoothstep(hb, 0.0, y);       // 1 toward the top (zenith)
            float dn = smoothstep(hb, 1.0, y);       // 1 toward the bottom (foreground)
            float3 c = mix(mix(hor, zen, up), gnd, dn);
            // a faint vertical dither breaks 16f → display banding in the smooth gradient
            float d = fract(sin(dot(in.position.xy, float2(12.9898, 78.233))) * 43758.5453);
            c += (d - 0.5) * (1.0 / 255.0);
            return float4(c, 1.0);
        }
        """
        let library = try device.makeLibrary(source: source, options: nil)
        guard let v = library.makeFunction(name: "sky_vtx"),
              let f = library.makeFunction(name: "sky_frag") else { throw PassError.build }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = v
        desc.fragmentFunction = f
        desc.colorAttachments[0].pixelFormat = colorFormat
        desc.depthAttachmentPixelFormat = depthFormat
        desc.rasterSampleCount = RenderConfig.sampleCount
        self.pipeline = try device.makeRenderPipelineState(descriptor: desc)

        let dd = MTLDepthStencilDescriptor()
        dd.depthCompareFunction = .always     // always draw the background…
        dd.isDepthWriteEnabled = false        // …without touching depth, so geometry draws over it
        guard let ds = device.makeDepthStencilState(descriptor: dd) else { throw PassError.build }
        self.depthState = ds
    }

    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setFragmentBuffer(uniformBuffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}
