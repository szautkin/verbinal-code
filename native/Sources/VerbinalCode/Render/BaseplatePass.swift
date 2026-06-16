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
    private let quadBuffer: MTLBuffer
    private let vertexCount: Int

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) throws {
        let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct VIn { float3 position; };
        struct U { float4x4 viewProj; }; // reads only the first 64 bytes of the bound buffer
        struct VOut {
            float4 position [[position]];
            float2 world;
        };

        vertex VOut plate_vertex(uint vid [[vertex_id]],
                                 device const VIn* verts [[buffer(0)]],
                                 constant U& u [[buffer(1)]]) {
            VOut out;
            float3 p = verts[vid].position;
            out.position = u.viewProj * float4(p, 1.0);
            out.world = p.xz;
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

        fragment float4 plate_fragment(VOut in [[stage_in]]) {
            float3 base  = float3(0.10, 0.11, 0.13);
            float3 minor = float3(0.18, 0.20, 0.24);
            float3 major = float3(0.28, 0.31, 0.36);

            float minorCov = grid_coverage(in.world, 1.0);
            float majorCov = grid_coverage(in.world, 5.0);

            float3 color = base;
            color = mix(color, minor, minorCov);
            color = mix(color, major, majorCov);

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

        // Ground quad spanning X,Z in [-13, 13] at y = 0, two triangles (6 verts).
        let e: Float = 13.0
        let verts: [PlateVertex] = [
            PlateVertex(position: SIMD3<Float>(-e, 0, -e)),
            PlateVertex(position: SIMD3<Float>( e, 0, -e)),
            PlateVertex(position: SIMD3<Float>( e, 0,  e)),

            PlateVertex(position: SIMD3<Float>(-e, 0, -e)),
            PlateVertex(position: SIMD3<Float>( e, 0,  e)),
            PlateVertex(position: SIMD3<Float>(-e, 0,  e)),
        ]
        self.vertexCount = verts.count
        guard let buf = device.makeBuffer(bytes: verts,
                                          length: MemoryLayout<PlateVertex>.stride * verts.count,
                                          options: .storageModeShared) else {
            throw PassError.build
        }
        self.quadBuffer = buf
    }

    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(quadBuffer, offset: 0, index: 0)
        encoder.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount)
    }
}
