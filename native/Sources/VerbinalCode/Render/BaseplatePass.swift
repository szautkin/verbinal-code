import Metal
import simd

/// Draws a gridded CAD baseplate (datum) on the ground plane (XZ, y = 0).
final class BaseplatePass: ScenePass {

    /// CPU-side vertex. Stride 16 to match MSL `float3`.
    struct PlateVertex {
        var position: SIMD3<Float>
    }

    enum PassError: Error { case build }

    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private var quadBuffer: MTLBuffer
    private let vertexCount: Int
    private var currentExtent: Float = 13   // half-extent of the ground quad; grows to fit spread-out layouts
    var shadowMap: MTLTexture?   // set by the viewport once; the ground receives box shadows

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) throws {
        let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct VIn { float3 position; };
        // Reads a prefix of the shared uniform buffer — through params0 (for the shadow bias).
        struct U {
            float4x4 viewProj;
            float4 lightDir;
            float4 cameraPos;
            float4x4 lightViewProj;
            float4 skyColor;
            float4 groundColor;
            float4 lightColor;
            float4 params0;   // y = shadowBias
        };
        struct VOut {
            float4 position [[position]];
            float2 world;
            float3 worldPos;
        };

        vertex VOut plate_vertex(uint vid [[vertex_id]],
                                 device const VIn* verts [[buffer(0)]],
                                 constant U& u [[buffer(1)]]) {
            VOut out;
            float3 p = verts[vid].position;
            out.position = u.viewProj * float4(p, 1.0);
            out.world = p.xz;
            out.worldPos = p;
            return out;
        }

        // PCF shadow on the ground — the boxes casting onto the gridded plane is what sells "on a table".
        static inline float plate_shadow(float3 worldPos, constant U& u, depth2d<float> shadowMap) {
            float4 lp = u.lightViewProj * float4(worldPos + float3(0.0, 0.02, 0.0), 1.0);
            float3 ndc = lp.xyz / lp.w;
            float2 uv = float2(ndc.x * 0.5 + 0.5, ndc.y * -0.5 + 0.5);
            if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0 || ndc.z > 1.0) return 1.0;
            constexpr sampler ss(filter::linear, address::clamp_to_edge, compare_func::less_equal);
            float bias = u.params0.y;
            float texel = 1.0 / 2048.0;
            float sum = 0.0;
            for (int dy = -1; dy <= 1; dy++)
                for (int dx = -1; dx <= 1; dx++)
                    sum += shadowMap.sample_compare(ss, uv + float2(dx, dy) * texel, ndc.z - bias);
            return sum / 9.0;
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
                                       constant U& u [[buffer(1)]],
                                       depth2d<float> shadowMap [[texture(0)]]) {
            // Authored sRGB-display greys → linear (the composite re-encodes sRGB after ACES).
            float3 base  = pow(float3(0.10, 0.11, 0.13), 2.2);
            float3 minor = pow(float3(0.18, 0.20, 0.24), 2.2);
            float3 major = pow(float3(0.28, 0.31, 0.36), 2.2);

            float minorCov = grid_coverage(in.world, 1.0);
            float majorCov = grid_coverage(in.world, 5.0);

            float3 color = base;
            color = mix(color, minor, minorCov);
            color = mix(color, major, majorCov);

            float sh = plate_shadow(in.worldPos, u, shadowMap);   // 1 lit → 0 shadowed
            color *= mix(0.32, 1.0, sh);

            return float4(color, 1.0);
        }
        """

        let library = try device.makeLibrary(source: source, options: nil)
        guard let vfn = library.makeFunction(name: "plate_vertex"),
              let ffn = library.makeFunction(name: "plate_fragment") else {
            throw PassError.build
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vfn
        desc.fragmentFunction = ffn
        desc.colorAttachments[0].pixelFormat = colorFormat
        desc.depthAttachmentPixelFormat = depthFormat
        desc.rasterSampleCount = RenderConfig.sampleCount
        self.pipeline = try device.makeRenderPipelineState(descriptor: desc)

        let depthDesc = MTLDepthStencilDescriptor()
        depthDesc.depthCompareFunction = .less
        depthDesc.isDepthWriteEnabled = true
        guard let ds = device.makeDepthStencilState(descriptor: depthDesc) else {
            throw PassError.build
        }
        self.depthState = ds

        // Ground quad spanning X,Z in [-13, 13] at y = 0 (two triangles, procedural grid in the shader).
        // Grows via setExtent to fit spread-out layouts (plates / galaxy / onion) so nothing overhangs.
        let verts = Self.quadVerts(13)
        self.vertexCount = verts.count
        guard let buf = device.makeBuffer(bytes: verts,
                                          length: MemoryLayout<PlateVertex>.stride * verts.count,
                                          options: .storageModeShared) else {
            throw PassError.build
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

    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(quadBuffer, offset: 0, index: 0)
        encoder.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
        encoder.setFragmentBuffer(uniformBuffer, offset: 0, index: 1)
        encoder.setFragmentTexture(shadowMap, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount)
    }
}
