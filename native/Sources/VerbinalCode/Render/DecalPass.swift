import Metal
import simd

/// Paints spray-tag decals flat on file-box top faces. Each decal is a unit quad lying on the
/// XZ plane, transformed by a per-decal model matrix onto the box's top, sampling a spray
/// texture with premultiplied-alpha blending so the paint sits on (and blends into) the box.
///
/// Depth-tested `lessEqual` without writing — the quad floats a hair above the top face so it
/// passes the test there and is correctly occluded by any box in front of it.
final class DecalPass: ScenePass {

    struct Decal {
        let model: simd_float4x4
        let texture: MTLTexture
    }

    /// Quad vertex: position on the XZ plane (`pos.x`, 0, `pos.y`) + texture coord. Stride 16.
    private struct QuadVertex {
        var pos: SIMD2<Float>
        var uv: SIMD2<Float>
    }

    enum PassError: Error { case build }

    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let quad: MTLBuffer
    private var decals: [Decal] = []

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) throws {
        let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct U { float4x4 viewProj; };   // reads only the first 64 bytes of the shared uniforms
        struct VIn { float2 pos; float2 uv; };
        struct VOut { float4 position [[position]]; float2 uv; };

        vertex VOut decal_vertex(uint vid [[vertex_id]],
                                 device const VIn* v [[buffer(0)]],
                                 constant U& u [[buffer(1)]],
                                 constant float4x4& model [[buffer(2)]]) {
            VIn in = v[vid];
            float4 world = model * float4(in.pos.x, 0.0, in.pos.y, 1.0);
            VOut o;
            o.position = u.viewProj * world;
            o.uv = in.uv;
            return o;
        }

        fragment float4 decal_fragment(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
            constexpr sampler s(filter::linear, mip_filter::none, address::clamp_to_edge);
            return tex.sample(s, in.uv);   // premultiplied RGBA
        }
        """

        let library = try device.makeLibrary(source: source, options: nil)
        guard let vfn = library.makeFunction(name: "decal_vertex"),
              let ffn = library.makeFunction(name: "decal_fragment") else { throw PassError.build }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vfn
        desc.fragmentFunction = ffn
        desc.depthAttachmentPixelFormat = depthFormat
        desc.rasterSampleCount = RenderConfig.sampleCount
        let ca = desc.colorAttachments[0]!
        ca.pixelFormat = colorFormat
        ca.isBlendingEnabled = true
        ca.rgbBlendOperation = .add
        ca.alphaBlendOperation = .add
        ca.sourceRGBBlendFactor = .one                 // texture is premultiplied
        ca.sourceAlphaBlendFactor = .one
        ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
        ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        self.pipeline = try device.makeRenderPipelineState(descriptor: desc)

        let dd = MTLDepthStencilDescriptor()
        dd.depthCompareFunction = .lessEqual
        dd.isDepthWriteEnabled = false
        guard let ds = device.makeDepthStencilState(descriptor: dd) else { throw PassError.build }
        self.depthState = ds

        // Unit quad on XZ, centered at origin, with UVs (two triangles, 6 verts). v increases with
        // +Z; combined with MTKTextureLoader's default top-left origin and the upright CGImage from
        // SprayTexture, the tag reads upright/non-mirrored from the default top-down orbit. (Don't
        // "fix" a missing v-flip here — there isn't one, and adding it renders the tags upside-down.)
        let verts: [QuadVertex] = [
            QuadVertex(pos: SIMD2(-0.5, -0.5), uv: SIMD2(0, 0)),
            QuadVertex(pos: SIMD2( 0.5, -0.5), uv: SIMD2(1, 0)),
            QuadVertex(pos: SIMD2( 0.5,  0.5), uv: SIMD2(1, 1)),
            QuadVertex(pos: SIMD2(-0.5, -0.5), uv: SIMD2(0, 0)),
            QuadVertex(pos: SIMD2( 0.5,  0.5), uv: SIMD2(1, 1)),
            QuadVertex(pos: SIMD2(-0.5,  0.5), uv: SIMD2(0, 1)),
        ]
        guard let buf = device.makeBuffer(bytes: verts,
                                          length: MemoryLayout<QuadVertex>.stride * verts.count,
                                          options: .storageModeShared) else { throw PassError.build }
        self.quad = buf
    }

    func setDecals(_ d: [Decal]) { decals = d }

    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer) {
        guard !decals.isEmpty else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(quad, offset: 0, index: 0)
        encoder.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
        for d in decals {
            var m = d.model
            encoder.setVertexBytes(&m, length: MemoryLayout<simd_float4x4>.stride, index: 2)
            encoder.setFragmentTexture(d.texture, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }
    }
}
