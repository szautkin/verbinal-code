import Metal
import simd

/// Draws a gridded CAD baseplate (datum) on the ground plane (XZ, y = 0).
final class BaseplatePass: ScenePass {

    /// CPU-side vertex. Stride 16 to match MSL `float3`.
    struct PlateVertex {
        var position: SIMD3<Float>
    }


    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private var quadBuffer: MTLBuffer
    private let vertexCount: Int
    private var currentExtent: Float = 13   // half-extent of the ground quad; grows to fit spread-out layouts
    var shadowMap: MTLTexture?   // set by the viewport once; the ground receives box shadows
    var reflectionTex: MTLTexture?   // low-res planar reflection (set once; size-independent), sampled by screen UV
    var hidden = false   // suppressed when module plates are active — each plate is its own foundation, so the
                         // global ground under them is a redundant "strange base" (the plates float independently)

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) throws {
        let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct VIn { float3 position; };
        // Reads a prefix of the shared uniform buffer — through the atmosphere block (fog).
        \(sharedUniformsMSL)
        \(sharedHelpersMSL)   // pcfShadow (shared rotated-Poisson core) + fog/noise/fill (unused here, dead-stripped)
        struct VOut {
            float4 position [[position]];
            float2 world;
            float3 worldPos;
        };

        vertex VOut plate_vertex(uint vid [[vertex_id]],
                                 device const VIn* verts [[buffer(0)]],
                                 constant Uniforms& u [[buffer(1)]]) {
            VOut out;
            float3 p = verts[vid].position;
            out.position = u.viewProj * float4(p, 1.0);
            out.world = p.xz;
            out.worldPos = p;
            return out;
        }

        // Anti-aliased coverage for a set of grid lines with the given period.
        // Returns 1.0 on the line, 0.0 between lines, smoothed by the screen-space
        // derivative so lines stay ~1px regardless of distance.
        static inline float grid_coverage(float2 world, float period) {
            float2 coord = world / period;
            float2 deriv = fwidth(coord);
            // Distance to nearest line, normalized so 0 == on the line.
            float2 g = abs(fract(coord) - 0.5);
            float2 lineDist = (g - (0.5 - deriv)) / max(deriv, float2(1e-5));
            float2 cov = clamp(1.0 - lineDist, 0.0, 1.0);
            return max(cov.x, cov.y);
        }

        fragment float4 plate_fragment(VOut in [[stage_in]],
                                       constant Uniforms& u [[buffer(1)]],
                                       constant float4& ground [[buffer(2)]],   // x = quad half-extent
                                       depth2d<float> shadowMap [[texture(0)]],
                                       texture2d<float> reflectionTex [[texture(1)]]) {
            // Near-black neutral-cool ground (was a muddy grey-mauve) + a crisp steel-cyan grid that reads
            // as a tech datum against the void. Authored sRGB → linear.
            float3 base  = pow(float3(0.022, 0.027, 0.037), 2.2);
            float3 minor = pow(float3(0.10, 0.13, 0.17), 2.2);
            float3 major = pow(float3(0.24, 0.34, 0.46), 2.2);

            // Grid fades with radial distance so far lines dissolve into the base (atmospheric, no moiré).
            float rn = length(in.world) / max(ground.x, 1.0);   // 0 center → 1 quad edge
            float gridFade = 1.0 - smoothstep(0.35, 0.95, rn);
            float minorCov = grid_coverage(in.world, 1.0) * gridFade;
            float majorCov = grid_coverage(in.world, 5.0) * gridFade;

            float3 color = base;
            color = mix(color, minor, minorCov);
            color = mix(color, major, majorCov);
            color *= mix(1.0, 0.6, smoothstep(0.45, 1.0, rn));    // darken toward the edge (a seated "pad")

            // Shared rotated-Poisson PCF core with the ground's +y offset (0.02) and a wider disk (radius 2.2)
            // → a softer ground penumbra than the solids. Same taps/texel/bias as before, byte-for-byte.
            float sh = pcfShadow(in.worldPos, float3(0.0, 0.02, 0.0), u, shadowMap, 2.2);   // 1 lit → 0 shadowed
            // Scaled by the key's intensity (lightColor.w): FLAT mode has no directional key, so the
            // ground must be shadowless too — the solids already kill key+shadow there, and the plate
            // shadow lingering alone broke the "clean, shadowless" contract. w>=1 in studio/headlight
            // keeps this byte-identical to the unconditional multiply.
            color *= mix(1.0, mix(0.45, 1.0, sh), saturate(u.lightColor.w));

            // Glassy sheen: reflect the sky gradient, stronger at grazing angles (fresnel) — a dark wet
            // floor that lifts the near-black base with sky light instead of muddy grey.
            float3 Vv = normalize(u.cameraPos.xyz - in.worldPos);
            float ry = clamp(Vv.y, 0.0, 1.0);                     // up-ness of the view (flat ground normal = +y)
            float3 skyRefl = mix(u.skyHorizon.rgb, u.skyZenith.rgb, ry);   // uniforms arrive LINEAR
            color += skyRefl * pow(1.0 - ry, 4.0) * 0.5;          // grazing → glassy horizon reflection

            // Planar reflection of the bright boxes/beacons (rendered mirrored about y=0 at low res → soft).
            // Self-masking (black where nothing's above), dim, and faded toward the edge so it never reads
            // as a hard mirror — the premium "wet floor catches the lights" cue.
            constexpr sampler rs(filter::linear, address::clamp_to_edge);
            float3 refl = reflectionTex.sample(rs, in.position.xy / max(u.params1.xy, float2(1.0))).rgb;
            color += refl * 0.28 * (1.0 - smoothstep(0.5, 1.0, rn));   // ~0.32→0.28: ease the beacon glare (final art note)

            // Recede into atmosphere: the far ground blends into the horizon color (meets the sky), plus the
            // same height haze as the geometry so tones match. Camera-independent (works at any ortho zoom).
            float3 horizon = u.fogColor.rgb;   // linear
            color = mix(color, horizon, smoothstep(0.55, 1.0, rn) * 0.9);
            float hfog = clamp((u.fogParams.x - in.worldPos.y) * u.fogParams.y, 0.0, u.fogColor.w);
            color = mix(color, horizon, hfog);

            return float4(color, 1.0);
        }
        """

        let library = try device.makeLibrary(source: source, options: nil)
        guard let vfn = library.makeFunction(name: "plate_vertex"),
              let ffn = library.makeFunction(name: "plate_fragment") else {
            throw RenderPassError.build
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vfn
        desc.fragmentFunction = ffn
        desc.colorAttachments[0].pixelFormat = colorFormat
        desc.depthAttachmentPixelFormat = depthFormat
        desc.rasterSampleCount = RenderConfig.sampleCount
        self.pipeline = try device.makeRenderPipelineState(descriptor: desc)

        guard let ds = MetalContext.makeDepthState(device: device, compare: .less, write: true) else {
            throw RenderPassError.build
        }
        self.depthState = ds

        // Ground quad spanning X,Z in [-13, 13] at y = 0 (two triangles, procedural grid in the shader).
        // Grows via setExtent to fit spread-out layouts (plates / galaxy / onion) so nothing overhangs.
        let verts = Self.quadVerts(13)
        self.vertexCount = verts.count
        guard let buf = device.makeBuffer(bytes: verts,
                                          length: MemoryLayout<PlateVertex>.stride * verts.count,
                                          options: .storageModeShared) else {
            throw RenderPassError.build
        }
        self.quadBuffer = buf
    }

    private static func quadVerts(_ e: Float) -> [PlateVertex] {
        [PlateVertex(position: SIMD3<Float>(-e, 0, -e)), PlateVertex(position: SIMD3<Float>(e, 0, -e)),
         PlateVertex(position: SIMD3<Float>(e, 0, e)),
         PlateVertex(position: SIMD3<Float>(-e, 0, -e)), PlateVertex(position: SIMD3<Float>(e, 0, e)),
         PlateVertex(position: SIMD3<Float>(-e, 0, e))]
    }

    /// Resize the ground quad to a half-extent (never below the default 13) so a spread-out layout's plates
    /// stay on the table. No-op on a tiny change, to avoid per-frame buffer churn.
    func setExtent(_ half: Float, device: MTLDevice) {
        let clamped = max(13, half)
        guard abs(clamped - currentExtent) > 0.5 else { return }
        currentExtent = clamped
        let verts = Self.quadVerts(clamped)
        if let buf = device.makeBuffer(bytes: verts, length: MemoryLayout<PlateVertex>.stride * verts.count,
                                       options: .storageModeShared) {
            quadBuffer = buf
        }
    }

    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer, slot: Int) {
        if hidden { return }   // module plates are the foundations → no global ground under them
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(quadBuffer, offset: 0, index: 0)
        encoder.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
        encoder.setFragmentBuffer(uniformBuffer, offset: 0, index: 1)
        var ground = SIMD4<Float>(currentExtent, 0, 0, 0)   // x = quad half-extent (radial fade + fog)
        encoder.setFragmentBytes(&ground, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
        encoder.setFragmentTexture(shadowMap, index: 0)
        encoder.setFragmentTexture(reflectionTex, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount)
    }
}
