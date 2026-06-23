import Metal
import simd

/// Floating particulate — a few hundred soft additive motes drifting in the void, catching the key light.
/// Fills the dead-black space with atmosphere + scale + a "living space" feel (the classic dark-cinematic
/// trick the art review called out). Rendered in the main HDR pass so motes are occluded by geometry and
/// the brighter ones bloom. Camera-facing billboards, animated entirely in the shader from a seed.
final class DustPass: ScenePass {
    enum PassError: Error { case build }
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let instances: MTLBuffer
    private let count: Int

    struct Mote { var base: SIMD4<Float>; var seed: SIMD4<Float> }   // base xyz + size(w); seed xyzw (drift/phase)

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat,
         extent: Float = 26, height: Float = 16, count: Int = 1500) throws {
        // Deterministic scatter (no Date/random in the render path) — a hashed lattice fills the volume.
        // Biased LOW + toward the centre (near the geometry) so it reads as haze hugging the scene, not a
        // starfield; with size variation and depth fade so atmosphere is felt, not counted.
        var motes: [Mote] = []
        motes.reserveCapacity(count)
        func h(_ i: Int, _ s: Int) -> Float {
            let x = sin(Float(i) * 12.9898 + Float(s) * 78.233) * 43758.5453
            return x - floor(x)
        }
        for i in 0..<count {
            let rx = h(i, 1) - 0.5, rz = h(i, 3) - 0.5
            let x = rx * abs(rx) * 4 * extent            // cubic-ish → denser toward the centre
            let z = rz * abs(rz) * 4 * extent
            let y = h(i, 2) * h(i, 2) * height + 0.3     // squared → biased toward the lower/mid void
            let size = 0.010 + h(i, 4) * h(i, 4) * 0.08  // mostly tiny, a few larger
            motes.append(Mote(base: SIMD4<Float>(x, y, z, size),
                              seed: SIMD4<Float>(h(i, 5), h(i, 6), h(i, 7), h(i, 8))))
        }
        self.count = count
        guard let buf = device.makeBuffer(bytes: motes, length: MemoryLayout<Mote>.stride * count, options: .storageModeShared)
        else { throw PassError.build }
        self.instances = buf

        let source = """
        #include <metal_stdlib>
        using namespace metal;
        // Read a prefix of the shared uniforms through params0 (params0.x = time).
        struct U { float4x4 viewProj; float4 lightDir; float4 cameraPos; float4x4 lightViewProj;
                   float4 skyColor; float4 groundColor; float4 lightColor; float4 params0; };
        struct Mote { float4 base; float4 seed; };
        struct VOut { float4 position [[position]]; float2 uv; float bright; };

        vertex VOut dust_vtx(uint vid [[vertex_id]], uint iid [[instance_id]],
                             device const Mote* motes [[buffer(0)]], constant U& u [[buffer(1)]]) {
            float time = u.params0.x;
            Mote m = motes[iid];
            // Slow drift: rise + lateral sway, wrapping in a band so the field never depletes.
            float t = time * (0.03 + m.seed.x * 0.04);
            float3 p = m.base.xyz;
            p.y = fract((m.base.y / 16.0) + t) * 16.0;                         // wrap height 0..16 (low/mid void)
            p.x += sin(time * 0.15 + m.seed.y * 6.283) * (0.4 + m.seed.z);
            p.z += cos(time * 0.12 + m.seed.w * 6.283) * (0.4 + m.seed.z);
            // Camera-facing quad.
            float2 corner = float2((vid == 1 || vid == 2) ? 1.0 : -1.0, (vid >= 2) ? 1.0 : -1.0);
            float3 toCam = u.cameraPos.xyz - p;
            float3 fwd = normalize(toCam);
            // NaN-guard: camera directly above a mote (fwd ≈ vertical — the default top-down orbit) makes
            // cross((0,1,0), fwd) collapse to 0 → normalize NaN → a screen-spanning shard. Fall back to +Z.
            float3 up0 = abs(fwd.y) < 0.99 ? float3(0,1,0) : float3(0,0,1);
            float3 right = normalize(cross(up0, fwd));
            float3 up = cross(fwd, right);
            float3 world = p + (right * corner.x + up * corner.y) * m.base.w;
            VOut o;
            o.position = u.viewProj * float4(world, 1.0);
            o.uv = corner;
            // Fade at the band ends + a gentle twinkle + ATMOSPHERIC distance fade (far motes vanish into
            // haze, near ones read) so it's felt as depth, not counted as stars.
            float fade = smoothstep(0.0, 2.0, p.y) * (1.0 - smoothstep(12.0, 16.0, p.y));
            fade *= 1.0 - smoothstep(18.0, 60.0, length(toCam));
            o.bright = fade * (0.45 + 0.55 * sin(time * (0.5 + m.seed.x) + m.seed.w * 6.283));
            return o;
        }
        fragment float4 dust_frag(VOut in [[stage_in]]) {
            float d = saturate(1.0 - length(in.uv));      // soft radial dot
            float a = d * d * in.bright;
            // Cool-white motes — dim + additive so they read as haze catching light, not a starfield.
            return float4(float3(0.58, 0.66, 0.86) * a * 0.7, a);
        }
        """
        let lib = try device.makeLibrary(source: source, options: nil)
        guard let v = lib.makeFunction(name: "dust_vtx"), let f = lib.makeFunction(name: "dust_frag") else { throw PassError.build }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = v; d.fragmentFunction = f
        d.colorAttachments[0].pixelFormat = colorFormat
        d.colorAttachments[0].isBlendingEnabled = true                 // additive glow
        d.colorAttachments[0].rgbBlendOperation = .add
        d.colorAttachments[0].sourceRGBBlendFactor = .one
        d.colorAttachments[0].destinationRGBBlendFactor = .one
        d.colorAttachments[0].sourceAlphaBlendFactor = .one
        d.colorAttachments[0].destinationAlphaBlendFactor = .one
        d.depthAttachmentPixelFormat = depthFormat
        d.rasterSampleCount = RenderConfig.sampleCount
        self.pipeline = try device.makeRenderPipelineState(descriptor: d)

        let dd = MTLDepthStencilDescriptor()
        dd.depthCompareFunction = .less     // occluded by geometry…
        dd.isDepthWriteEnabled = false      // …but motes don't occlude each other
        guard let ds = device.makeDepthStencilState(descriptor: dd) else { throw PassError.build }
        self.depthState = ds
    }

    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBuffer(instances, offset: 0, index: 0)
        encoder.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }
}
