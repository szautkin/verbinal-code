import Metal
import simd

/// Soft additive light-pools hugging each floating plate's base — the "grounded" cue that anchors plates
/// in the void without a real ground plane (the last CG tell the art review flagged). One camera-facing
/// billboard per plate, district-tinted, with a smooth radial falloff; additive so it reads as the plate's
/// light spilling into the surrounding dark. Rendered in the main HDR pass so it sits behind the geometry
/// and the brighter pools feed the bloom. Set from the built board (`board.plateGlows`).
final class PlateGlowPass: ScenePass {
    enum PassError: Error { case build }
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private var buffer: MTLBuffer?
    private var count = 0
    private(set) var glows: [PlateGlow] = []   // last-set pools, so a live plate drag can rubber-band them

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) throws {
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct U { float4x4 viewProj; float4 lightDir; float4 cameraPos; };
        struct Glow { float4 posRadius; float4 color; };
        struct VOut { float4 position [[position]]; float2 uv; float3 color; };
        vertex VOut glow_vtx(uint vid [[vertex_id]], uint iid [[instance_id]],
                             device const Glow* glows [[buffer(0)]], constant U& u [[buffer(1)]]) {
            Glow g = glows[iid];
            float3 c = g.posRadius.xyz; float r = g.posRadius.w;
            float2 corner = float2((vid == 1 || vid == 2) ? 1.0 : -1.0, (vid >= 2) ? 1.0 : -1.0);
            float3 fwd = normalize(u.cameraPos.xyz - c);
            float3 up0 = abs(fwd.y) < 0.99 ? float3(0,1,0) : float3(0,0,1);   // NaN-guard for an overhead camera
            float3 right = normalize(cross(up0, fwd));
            float3 up = cross(fwd, right);
            float3 world = c + (right * corner.x + up * corner.y) * r;
            VOut o; o.position = u.viewProj * float4(world, 1.0); o.uv = corner; o.color = g.color.rgb;
            return o;
        }
        fragment float4 glow_frag(VOut in [[stage_in]]) {
            float d = saturate(1.0 - length(in.uv));     // soft radial pool
            float a = d * d * d;                         // tight-ish, smooth falloff
            return float4(in.color * a, a);
        }
        """
        let lib = try device.makeLibrary(source: source, options: nil)
        guard let v = lib.makeFunction(name: "glow_vtx"), let f = lib.makeFunction(name: "glow_frag") else { throw PassError.build }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = v; d.fragmentFunction = f
        d.colorAttachments[0].pixelFormat = colorFormat
        d.colorAttachments[0].isBlendingEnabled = true
        d.colorAttachments[0].rgbBlendOperation = .add
        d.colorAttachments[0].sourceRGBBlendFactor = .one
        d.colorAttachments[0].destinationRGBBlendFactor = .one
        d.depthAttachmentPixelFormat = depthFormat
        d.rasterSampleCount = RenderConfig.sampleCount
        self.pipeline = try device.makeRenderPipelineState(descriptor: d)

        let dd = MTLDepthStencilDescriptor()
        dd.depthCompareFunction = .lessEqual   // occluded by nearer geometry, doesn't write depth
        dd.isDepthWriteEnabled = false
        guard let ds = device.makeDepthStencilState(descriptor: dd) else { throw PassError.build }
        self.depthState = ds
    }

    func setGlows(_ glows: [PlateGlow], device: MTLDevice) {
        self.glows = glows
        guard !glows.isEmpty else { buffer = nil; count = 0; return }
        buffer = device.makeBuffer(bytes: glows, length: MemoryLayout<PlateGlow>.stride * glows.count, options: .storageModeShared)
        count = glows.count
    }

    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer) {
        guard let buffer, count > 0 else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }
}
