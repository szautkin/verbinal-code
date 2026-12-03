import Metal
import simd

/// Draws each `LineSeg` as a camera-facing ribbon: a flat quad whose width axis is
/// recomputed per-frame to face the camera, so links read as solid connectors from
/// any viewing angle (unlike 1px GPU lines, which thin out and alias edge-on).
///
/// The ribbon is built on the CPU as two endpoint-anchored triangles. The shader does
/// the camera-facing work: it offsets each vertex along `cross(segmentDir, toCamera)`,
/// which is the screen-perpendicular direction for that point, scaled by a half-width.
final class EdgePass: ScenePass {

    /// CPU-side vertex. Every field is a `SIMD4<Float>` so the Swift stride (48) matches
    /// the MSL `VIn` layout exactly — three tightly packed `float4`s, 16-byte aligned.
    struct EdgeVertex {
        /// `.xyz` = the segment endpoint (`a` or `b`) this vertex sits on. `.w` unused.
        var position: SIMD4<Float>
        /// `.xyz` = the segment direction `(b - a)`, not normalized (shader normalizes).
        /// `.w` = the side sign, `+1` or `-1`, selecting which edge of the ribbon.
        var dirSide: SIMD4<Float>
        /// `.xyz` = RGB color. `.w` unused.
        var color: SIMD4<Float>
    }


    private let device: MTLDevice
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState

    private var vertexBuf = GrowBuffer()   // grow-only: no per-drag-frame allocation
    private var indexBuf = GrowBuffer()
    private var indexCount: Int = 0
    var halfWidth: Float = 0.035   // ribbon width (bolder for the focused pass)
    /// The ribbon's half-width ON SCREEN is held inside this range, in render-target pixels (QA-02). Inside it a link
    /// keeps its perspective (nearer reads a touch bolder); outside it, close up a world-sized ribbon no longer grows
    /// into a bar that hides the code, and far away it never thins to nothing. Soft-glow beams get a wider budget —
    /// their falloff needs the room — but their hot core stays a fraction of it.
    var pixelHalfWidth: SIMD2<Float>
    var brightness: Float = 1.0    // color multiplier (dim the non-focused links on selection)
    var glowScale: Float = 1.0     // user Glow slider — scales the blooming hot core of soft-glow beams

    let softGlow: Bool   // links read as volumetric energy (additive hot-core glow); cages stay crisp
    static let crispPixelHalfWidth = SIMD2<Float>(0.75, 2.5)   // cages, focus ribbons: 1.5–5 px wide (≤ 2.5 pt on Retina)
    static let glowPixelHalfWidth  = SIMD2<Float>(0.75, 3.0)   // ambient beams: the soft falloff lives inside this

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat, softGlow: Bool = false) throws {
        self.device = device
        self.softGlow = softGlow
        self.pixelHalfWidth = softGlow ? Self.glowPixelHalfWidth : Self.crispPixelHalfWidth

        // Inline MSL. Binds the shared Uniforms (sharedUniformsMSL); reads only viewProj and cameraPos and
        // read only `viewProj` and `cameraPos`. The ribbon is widened in the vertex stage.
        let source = """
        #include <metal_stdlib>
        using namespace metal;

        \(sharedUniformsMSL)
        struct VIn { float4 position; float4 dirSide; float4 color; };
        static_assert(sizeof(VIn) == \(MemoryLayout<EdgeVertex>.stride), "VIn vs EdgeVertex layout drift");
        struct VOut { float4 position [[position]]; float3 color; float side; };

        vertex VOut edge_vertex(uint vid [[vertex_id]],
                                device const VIn* v [[buffer(0)]],
                                constant Uniforms& u [[buffer(1)]],
                                constant float& halfWidth [[buffer(2)]],
                                constant float& softGlow [[buffer(3)]],
                                constant float2& pxClamp [[buffer(4)]]) {
            VIn in = v[vid];
            float3 P = in.position.xyz;
            float3 dir = normalize(in.dirSide.xyz);
            float3 toCam = normalize(u.cameraPos.xyz - P);
            // Camera-facing width axis = cross(dir, toCam). When the camera looks down the
            // length of a segment (dir ~parallel to toCam) this cross product collapses to
            // ~0, and normalize() of it yields NaN — which rasterizes as giant screen-spanning
            // shards. Guard the degenerate case with a stable fallback perpendicular to dir.
            float3 axis = cross(dir, toCam);
            float axisLen = length(axis);
            float3 side;
            if (axisLen > 1e-3) {
                side = axis / axisLen;
            } else {
                float3 up = abs(dir.y) < 0.99 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
                side = normalize(cross(dir, up));              // ribbon seen edge-on; any perp will do
            }
            // Soft-glow beams widen so the radial falloff has room to read as a volumetric energy conduit.
            float w = halfWidth * (1.0 + softGlow * 3.0);
            // Hold the ribbon's on-screen half-width inside pxClamp (target pixels): project the centre and the
            // edge, measure the gap in pixels (params1.xy = target size), and scale the world offset to fit.
            float3 offset = side * w;
            float4 c0 = u.viewProj * float4(P, 1.0);
            float4 c1 = u.viewProj * float4(P + offset, 1.0);
            float k = 1.0;
            if (c0.w > 1e-4 && c1.w > 1e-4) {
                float px = length((c1.xy / c1.w - c0.xy / c0.w) * 0.5 * u.params1.xy);
                if (px > 1e-6) k = clamp(px, pxClamp.x, pxClamp.y) / px;
            }
            float3 world = P + offset * (k * in.dirSide.w);
            VOut o;
            o.position = u.viewProj * float4(world, 1.0);
            o.color = in.color.xyz;
            o.side = in.dirSide.w;        // ±1 across the ribbon → cross-width coordinate for the falloff
            return o;
        }

        // params: x = brightness, y = softGlow, z = glow scale (user Glow slider). Crisp (cages): solid.
        // Soft (links): a hot thin core + a wide soft glow. The HOT (blooming) core scales by the user glow
        // level so Glow=0 leaves a plain readable line with no bloom; the dim wide glow keeps it visible.
        fragment float4 edge_fragment(VOut in [[stage_in]], constant float3& params [[buffer(0)]]) {
            if (params.y < 0.5) return float4(in.color * params.x, 1.0);
            float core = 1.0 - abs(in.side);                       // 1 at centreline → 0 at the edge
            float glow = core * core;                              // soft wide falloff
            float hot = pow(core, 8.0);                            // a tight bright core (blooms)
            return float4(in.color * params.x * (glow * 0.5 + hot * 1.8 * params.z), 1.0);
        }
        """

        let library = try device.makeLibrary(source: source, options: nil)
        guard let vfn = library.makeFunction(name: "edge_vertex"),
              let ffn = library.makeFunction(name: "edge_fragment") else {
            throw RenderPassError.build
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vfn
        desc.fragmentFunction = ffn
        desc.colorAttachments[0].pixelFormat = colorFormat
        if softGlow {   // beams add their light into the scene rather than replacing it
            desc.colorAttachments[0].isBlendingEnabled = true
            desc.colorAttachments[0].rgbBlendOperation = .add
            desc.colorAttachments[0].sourceRGBBlendFactor = .one
            desc.colorAttachments[0].destinationRGBBlendFactor = .one
        }
        desc.depthAttachmentPixelFormat = depthFormat
        desc.rasterSampleCount = RenderConfig.sampleCount
        self.pipeline = try device.makeRenderPipelineState(descriptor: desc)

        // Edges layer over geometry but must not occlude one another, so we test against
        // existing depth (lessEqual) without writing back.
        guard let ds = MetalContext.makeDepthState(device: device, compare: .lessEqual, write: false) else {
            throw RenderPassError.build
        }
        self.depthState = ds
    }

    /// Rebuild ribbon geometry for the given segments. Each segment becomes a quad of
    /// 4 `EdgeVertex` (endpoints `a`/`b`, each with side `±1`) plus 6 indices forming
    /// two triangles. `dirSide.xyz` is `b - a` for all four vertices. Empty input clears.
    func setSegments(_ segments: [LineSeg], device: MTLDevice) {
        guard !segments.isEmpty else {
            vertexBuf.set([EdgeVertex]())
            indexBuf.set([UInt32]())
            indexCount = 0
            return
        }

        var verts: [EdgeVertex] = []
        var indices: [UInt32] = []
        verts.reserveCapacity(segments.count * 4)
        indices.reserveCapacity(segments.count * 6)

        for seg in segments {
            let dir = seg.b - seg.a
            let dir4 = SIMD4<Float>(dir.x, dir.y, dir.z, 0)
            let col4 = SIMD4<Float>(seg.color.x, seg.color.y, seg.color.z, 1)
            let a4 = SIMD4<Float>(seg.a.x, seg.a.y, seg.a.z, 1)
            let b4 = SIMD4<Float>(seg.b.x, seg.b.y, seg.b.z, 1)

            // Vertex order: a+ , a- , b+ , b-  (side sign packed into dirSide.w).
            let base = UInt32(verts.count)
            verts.append(EdgeVertex(position: a4, dirSide: SIMD4(dir4.x, dir4.y, dir4.z,  1), color: col4)) // 0: a+
            verts.append(EdgeVertex(position: a4, dirSide: SIMD4(dir4.x, dir4.y, dir4.z, -1), color: col4)) // 1: a-
            verts.append(EdgeVertex(position: b4, dirSide: SIMD4(dir4.x, dir4.y, dir4.z,  1), color: col4)) // 2: b+
            verts.append(EdgeVertex(position: b4, dirSide: SIMD4(dir4.x, dir4.y, dir4.z, -1), color: col4)) // 3: b-

            // Two triangles: (a+, a-, b+) and (b+, a-, b-).
            indices.append(base + 0)
            indices.append(base + 1)
            indices.append(base + 2)
            indices.append(base + 2)
            indices.append(base + 1)
            indices.append(base + 3)
        }

        vertexBuf.set(verts)
        indexBuf.set(indices)
        indexCount = indices.count
    }

    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer, slot: Int) {
        guard let vertexBuffer = vertexBuf.buffer(slot: slot, device: device),
              let indexBuffer = indexBuf.buffer(slot: slot, device: device),
              indexCount > 0 else { return }

        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)   // explicit: don't inherit a culled state from the main pass
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
        var hw = halfWidth
        encoder.setVertexBytes(&hw, length: MemoryLayout<Float>.stride, index: 2)
        var sg: Float = softGlow ? 1 : 0
        encoder.setVertexBytes(&sg, length: MemoryLayout<Float>.stride, index: 3)
        var px = pixelHalfWidth
        encoder.setVertexBytes(&px, length: MemoryLayout<SIMD2<Float>>.stride, index: 4)
        var params = SIMD3<Float>(brightness, sg, glowScale)
        encoder.setFragmentBytes(&params, length: MemoryLayout<SIMD3<Float>>.stride, index: 0)
        encoder.drawIndexedPrimitives(type: .triangle,
                                      indexCount: indexCount,
                                      indexType: .uint32,
                                      indexBuffer: indexBuffer,
                                      indexBufferOffset: 0)
    }
}
