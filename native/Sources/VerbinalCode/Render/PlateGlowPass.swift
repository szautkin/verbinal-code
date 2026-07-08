import Metal
import simd

/// Soft additive light-pools hugging each floating plate's base — the "grounded" cue that anchors plates
/// in the void without a real ground plane (the last CG tell the art review flagged). One camera-facing
/// billboard per plate, district-tinted, with a smooth radial falloff; additive so it reads as the plate's
/// light spilling into the surrounding dark. Rendered in the main HDR pass so it sits behind the geometry
/// and the brighter pools feed the bloom. Set from the built board (`board.plateGlows`).
/// NOTE: the pass is currently NOT in the render list (the contact shadow won the art review), but its
/// `glows` DATA is live state — the drag rubber-band reads it every preview frame. So the GPU half is
/// fully LAZY: no shader compile at startup, no MTLBuffer per drag frame; both happen only if the pass
/// is ever rendered again.
final class PlateGlowPass: ScenePass {
    private let device: MTLDevice
    private let colorFormat: MTLPixelFormat
    private let depthFormat: MTLPixelFormat
    private var pipeline: MTLRenderPipelineState?
    private var depthState: MTLDepthStencilState?
    private var pipelineBuildFailed = false
    private var buffer: MTLBuffer?
    private var bufferDirty = true
    private(set) var glows: [PlateGlow] = []   // last-set pools, so a live plate drag can rubber-band them

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) throws {
        self.device = device
        self.colorFormat = colorFormat
        self.depthFormat = depthFormat
    }

    private func buildPipelineIfNeeded() {
        guard pipeline == nil, !pipelineBuildFailed else { return }
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        \(sharedUniformsMSL)
        \(sharedHelpersMSL)   // billboardCorner (+ unused PCF/fog/noise/fill, dead-stripped)
        struct Glow { float4 posRadius; float4 color; };
        static_assert(sizeof(Glow) == \(MemoryLayout<PlateGlow>.stride), "Glow vs PlateGlow layout drift");
        struct VOut { float4 position [[position]]; float2 uv; float3 color; };
        vertex VOut glow_vtx(uint vid [[vertex_id]], uint iid [[instance_id]],
                             device const Glow* glows [[buffer(0)]], constant Uniforms& u [[buffer(1)]]) {
            Glow g = glows[iid];
            float3 c = g.posRadius.xyz; float r = g.posRadius.w;
            float2 corner = quadCorner(vid);
            float3 right, up;
            billboardCorner(c, u.cameraPos.xyz, right, up);   // camera-facing basis (incl. overhead NaN-guard)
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
        do {
            let lib = try device.makeLibrary(source: source, options: nil)
            guard let v = lib.makeFunction(name: "glow_vtx"), let f = lib.makeFunction(name: "glow_frag") else { throw RenderPassError.build }
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = v; d.fragmentFunction = f
            d.colorAttachments[0].pixelFormat = colorFormat
            d.colorAttachments[0].isBlendingEnabled = true
            d.colorAttachments[0].rgbBlendOperation = .add
            d.colorAttachments[0].sourceRGBBlendFactor = .one
            d.colorAttachments[0].destinationRGBBlendFactor = .one
            d.depthAttachmentPixelFormat = depthFormat
            d.rasterSampleCount = RenderConfig.sampleCount
            pipeline = try device.makeRenderPipelineState(descriptor: d)

            // Occluded by nearer geometry, doesn't write depth.
            guard let ds = MetalContext.makeDepthState(device: device, compare: .lessEqual, write: false) else { throw RenderPassError.build }
            depthState = ds
        } catch {
            pipelineBuildFailed = true   // don't retry-compile every frame if MSL breaks
        }
    }

    func setGlows(_ glows: [PlateGlow], device: MTLDevice) {
        self.glows = glows
        bufferDirty = true   // GPU upload deferred to encode — no per-drag-frame makeBuffer for a pass that isn't drawn
    }

    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer, slot: Int) {
        guard !glows.isEmpty else { return }
        buildPipelineIfNeeded()
        guard let pipeline, let depthState else { return }
        if bufferDirty {
            buffer = device.makeBuffer(bytes: glows, length: MemoryLayout<PlateGlow>.stride * glows.count, options: .storageModeShared)
            bufferDirty = false
        }
        guard let buffer else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: glows.count)
    }
}
