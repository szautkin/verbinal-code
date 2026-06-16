import Metal
import simd

/// Draws silkscreen rectangle outlines for directory regions as thin lines
/// sitting just above the ground plane (XZ, y = 0.02).
final class RegionLinePass: ScenePass {

    /// CPU-side vertex. Stride 16 to match MSL `float3`.
    struct LineVertex {
        var position: SIMD3<Float>
    }

    enum RegionPassError: Error { case build }

    private let device: MTLDevice
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private var lineBuffer: MTLBuffer?
    private var count: Int = 0

    init(device: MTLDevice, colorFormat: MTLPixelFormat, depthFormat: MTLPixelFormat) throws {
        self.device = device

        let source = """
        #include <metal_stdlib>
        using namespace metal;

        struct VIn { float3 position; };
        struct U { float4x4 viewProj; }; // reads only the first 64 bytes of the bound buffer

        vertex float4 region_vertex(uint vid [[vertex_id]],
                                    device const VIn* verts [[buffer(0)]],
                                    constant U& u [[buffer(1)]]) {
            return u.viewProj * float4(verts[vid].position, 1.0);
        }

        fragment float4 region_fragment() {
            return float4(0.85, 0.88, 0.93, 1.0); // silkscreen white
        }
        """

        let library = try device.makeLibrary(source: source, options: nil)
        guard let vfn = library.makeFunction(name: "region_vertex"),
              let ffn = library.makeFunction(name: "region_fragment") else {
            throw RegionPassError.build
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vfn
        desc.fragmentFunction = ffn
        desc.colorAttachments[0].pixelFormat = colorFormat
        desc.depthAttachmentPixelFormat = depthFormat
        desc.rasterSampleCount = RenderConfig.sampleCount
        self.pipeline = try device.makeRenderPipelineState(descriptor: desc)

        // Lines sit just above the plate; don't fight depth (lessEqual, no write).
        let depthDesc = MTLDepthStencilDescriptor()
        depthDesc.depthCompareFunction = .lessEqual
        depthDesc.isDepthWriteEnabled = false
        guard let ds = device.makeDepthStencilState(descriptor: depthDesc) else {
            throw RegionPassError.build
        }
        self.depthState = ds
    }

    /// Rebuild the line geometry for the given regions. Each Rect contributes 8
    /// vertices (4 edge segments) at y = 0.02. Empty input clears the buffer.
    func setRegions(_ regions: [Rect], device: MTLDevice) {
        guard !regions.isEmpty else {
            lineBuffer = nil
            count = 0
            return
        }

        let y: Float = 0.02
        var verts: [LineVertex] = []
        verts.reserveCapacity(regions.count * 8)
        for r in regions {
            let a = SIMD3<Float>(r.x,         y, r.z)
            let b = SIMD3<Float>(r.x + r.w,   y, r.z)
            let c = SIMD3<Float>(r.x + r.w,   y, r.z + r.d)
            let dd = SIMD3<Float>(r.x,        y, r.z + r.d)
            // 4 segments: A-B, B-C, C-D, D-A
            verts.append(LineVertex(position: a))
            verts.append(LineVertex(position: b))
            verts.append(LineVertex(position: b))
            verts.append(LineVertex(position: c))
            verts.append(LineVertex(position: c))
            verts.append(LineVertex(position: dd))
            verts.append(LineVertex(position: dd))
            verts.append(LineVertex(position: a))
        }

        lineBuffer = device.makeBuffer(bytes: verts,
                                       length: MemoryLayout<LineVertex>.stride * verts.count,
                                       options: .storageModeShared)
        count = verts.count
    }

    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer) {
        guard let lineBuffer = lineBuffer, count > 0 else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)   // explicit: don't inherit a culled state from the main pass
        encoder.setVertexBuffer(lineBuffer, offset: 0, index: 0)
        encoder.setVertexBuffer(uniformBuffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: count)
    }
}
