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
        var billboard: Bool = false   // true = face the camera (package labels); false = flat on XZ (spray tags)
        var owner: String? = nil      // the island a name belongs to — it rides that island during a live drag
        var underground = false       // a package's name, under its resistor: it goes when the packages fold (C3)
    }

    /// Quad vertex: position on the XZ plane (`pos.x`, 0, `pos.y`) + texture coord. Stride 16.
    private struct QuadVertex {
        var pos: SIMD2<Float>
        var uv: SIMD2<Float>
    }


    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let noDepthState: MTLDepthStencilState
    private let quad: MTLBuffer
    private var decals: [Decal] = []

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) throws {
        let source = """
        #include <metal_stdlib>
        using namespace metal;

        \(sharedUniformsMSL)
        \(sharedHelpersMSL)   // billboardCorner (+ unused PCF/fog/noise/fill, dead-stripped)
        struct VIn { float2 pos; float2 uv; };
        static_assert(sizeof(VIn) == \(MemoryLayout<QuadVertex>.stride), "VIn vs QuadVertex layout drift");
        struct VOut { float4 position [[position]]; float2 uv; };

        vertex VOut decal_vertex(uint vid [[vertex_id]],
                                 device const VIn* v [[buffer(0)]],
                                 constant Uniforms& u [[buffer(1)]],
                                 constant float4x4& model [[buffer(2)]],
                                 constant int& billboard [[buffer(3)]]) {
            VIn in = v[vid];
            float3 world;
            if (billboard != 0) {
                // Camera-facing label centered on the package, sized by the model's X/Z scale. Always
                // readable + centred from ANY view (top-down galaxy, basement, side) — no parallax/mirroring.
                float3 c  = model.columns[3].xyz;
                float sx = length(model.columns[0].xyz), sz = length(model.columns[2].xyz);
                float3 right, up;
                billboardCorner(c, u.cameraPos.xyz, right, up);
                world = c + in.pos.x * sx * right + in.pos.y * sz * up;
            } else {
                world = (model * float4(in.pos.x, 0.0, in.pos.y, 1.0)).xyz;   // flat on XZ (spray tags)
            }
            VOut o;
            o.position = u.viewProj * float4(world, 1.0);
            o.uv = in.uv;
            return o;
        }

        fragment float4 decal_fragment(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
            // Mip + anisotropic filtering (QA3-06): an island name seen small or at a grazing angle reads instead of
            // breaking into jagged lines. A texture with no mips (the spray tags) samples its one level as before.
            constexpr sampler s(filter::linear, mip_filter::linear, max_anisotropy(8), address::clamp_to_edge);
            return tex.sample(s, in.uv);   // premultiplied RGBA
        }
        """

        let library = try device.makeLibrary(source: source, options: nil)
        guard let vfn = library.makeFunction(name: "decal_vertex"),
              let ffn = library.makeFunction(name: "decal_fragment") else { throw RenderPassError.build }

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

        guard let ds = MetalContext.makeDepthState(device: device, compare: .lessEqual, write: false) else { throw RenderPassError.build }
        self.depthState = ds
        // Billboard labels (package names) draw on top, like map pins — never occluded by the geometry they
        // identify (the resistor body that used to hide its own bottom-cap label).
        guard let nds = MetalContext.makeDepthState(device: device, compare: .always, write: false) else { throw RenderPassError.build }
        self.noDepthState = nds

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
                                          options: .storageModeShared) else { throw RenderPassError.build }
        self.quad = buf
    }

    func setDecals(_ d: [Decal]) { decals = d }

    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer, slot: Int) {
        guard !decals.isEmpty else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(quad, offset: 0, index: 0)
        encoder.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
        for d in decals {
            var m = d.model
            var bb: Int32 = d.billboard ? 1 : 0
            encoder.setDepthStencilState(d.billboard ? noDepthState : depthState)
            encoder.setVertexBytes(&m, length: MemoryLayout<simd_float4x4>.stride, index: 2)
            encoder.setVertexBytes(&bb, length: MemoryLayout<Int32>.stride, index: 3)
            encoder.setFragmentTexture(d.texture, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }
    }
}
