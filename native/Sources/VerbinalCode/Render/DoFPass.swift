import Metal
import simd

/// Tilt-shift depth of field — the "is that a real miniature?" cue the art review flagged. A circle-of-
/// confusion from the prepass depth drives a golden-spiral bokeh gather of the resolved HDR: whatever sits
/// at the orbit target (focusDist = camera distance) stays razor-sharp; nearer/farther falls off, and the
/// out-of-focus emissive beacons bloom into soft bokeh discs (DoF runs BEFORE bloom). Tasteful, not f/1.2.
final class DoFPass {
    enum PassError: Error { case build }
    private let pipeline: MTLRenderPipelineState

    struct Uniforms {
        var invProj: simd_float4x4
        var params: SIMD4<Float>    // x=focusDist, y=focusRange, z=maxCoC(px), w unused
        var params2: SIMD4<Float>   // x=screenW, y=screenH
    }

    init(device: MTLDevice) throws {
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct FSOut { float4 position [[position]]; float2 uv; };
        vertex FSOut dof_vtx(uint vid [[vertex_id]]) {
            float2 p = float2(float((vid << 1) & 2), float(vid & 2));
            FSOut o; o.position = float4(p * 2.0 - 1.0, 0.0, 1.0); o.uv = float2(p.x, 1.0 - p.y); return o;
        }
        struct U { float4x4 invProj; float4 params; float4 params2; };
        inline float viewDist(float2 uv, float depth, float4x4 invProj) {
            float4 clip = float4(uv.x * 2.0 - 1.0, (1.0 - uv.y) * 2.0 - 1.0, depth, 1.0);
            float4 v = invProj * clip;
            return -v.z / v.w;                       // positive distance from the camera (RH looks down -z)
        }
        fragment float4 dof_frag(FSOut in [[stage_in]],
                                 texture2d<float> hdr [[texture(0)]],
                                 depth2d<float> depthTex [[texture(1)]],
                                 constant U& u [[buffer(0)]]) {
            constexpr sampler s(filter::linear, address::clamp_to_edge);
            constexpr sampler ds(filter::nearest, address::clamp_to_edge);
            float depth = depthTex.sample(ds, in.uv);
            float dist = (depth >= 1.0) ? 1e6 : viewDist(in.uv, depth, u.invProj);   // background = far
            float coc = saturate(abs(dist - u.params.x) / max(u.params.y, 1e-3));
            float radius = coc * u.params.z;
            if (radius < 0.6) return float4(hdr.sample(s, in.uv).rgb, 1.0);           // in focus → sharp
            float2 texel = 1.0 / max(u.params2.xy, float2(1.0));
            float rnd = fract(sin(dot(in.position.xy, float2(12.9898, 78.233))) * 43758.5453) * 6.2831853;
            const int K = 24;
            float3 sum = hdr.sample(s, in.uv).rgb; float wsum = 1.0;
            for (int i = 0; i < K; i++) {
                float t = (float(i) + 0.5) / float(K);
                float ang = float(i) * 2.3999632 + rnd;                              // golden-angle disk
                float2 suv = in.uv + float2(cos(ang), sin(ang)) * sqrt(t) * radius * texel;
                float sd = depthTex.sample(ds, suv);
                float sdist = (sd >= 1.0) ? 1e6 : viewDist(suv, sd, u.invProj);
                float scoc = saturate(abs(sdist - u.params.x) / max(u.params.y, 1e-3));
                float w = max(scoc, 0.04);             // a blurred tap contributes; a sharp foreground tap barely bleeds
                sum += hdr.sample(s, suv).rgb * w; wsum += w;
            }
            return float4(sum / wsum, 1.0);
        }
        """
        let lib = try device.makeLibrary(source: source, options: nil)
        guard let v = lib.makeFunction(name: "dof_vtx"), let f = lib.makeFunction(name: "dof_frag") else { throw PassError.build }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = v; d.fragmentFunction = f
        d.colorAttachments[0].pixelFormat = RenderConfig.hdrFormat
        d.rasterSampleCount = 1
        self.pipeline = try device.makeRenderPipelineState(descriptor: d)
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
