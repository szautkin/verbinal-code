import Metal
import simd
import CoreGraphics

/// Screen-space ambient occlusion: from the single-sample depth prepass, reconstruct view positions
/// + normals and accumulate a hemisphere kernel (range-checked to avoid halos), then box-blur. The
/// result darkens ONLY the ambient term in the main pass — contact shadows in crevices and where
/// shapes meet, the cheap "grounding" that reads as far less plastic.
final class SSAOPass {
    enum Err: Error { case build }

    struct Uniforms {
        var proj: simd_float4x4
        var invProj: simd_float4x4
        var params: SIMD4<Float>     // radius, bias, intensity, power
        var params2: SIMD4<Float>    // screenW, screenH
    }

    private let ssaoPipeline: MTLRenderPipelineState
    private let blurPipeline: MTLRenderPipelineState

    var radius: Float = 1.4
    var bias: Float = 0.04
    var intensity: Float = 1.4
    var power: Float = 1.7

    init(device: MTLDevice) throws {
        let lib = try device.makeLibrary(source: postFXShaderSource, options: nil)
        guard let v = lib.makeFunction(name: "fullscreen_vtx"),
              let ssao = lib.makeFunction(name: "ssao_frag"),
              let blur = lib.makeFunction(name: "ssao_blur_frag") else { throw Err.build }

        let p1 = MTLRenderPipelineDescriptor()
        p1.vertexFunction = v; p1.fragmentFunction = ssao
        p1.colorAttachments[0].pixelFormat = .r8Unorm; p1.rasterSampleCount = 1
        ssaoPipeline = try device.makeRenderPipelineState(descriptor: p1)

        let p2 = MTLRenderPipelineDescriptor()
        p2.vertexFunction = v; p2.fragmentFunction = blur
        p2.colorAttachments[0].pixelFormat = .r8Unorm; p2.rasterSampleCount = 1
        blurPipeline = try device.makeRenderPipelineState(descriptor: p2)
    }

    /// Encodes the SSAO pass (depth → aoRaw) and the blur (aoRaw → aoBlur) onto `cmd`.
    func encode(commandBuffer cmd: MTLCommandBuffer, depth: MTLTexture,
                aoRaw: MTLTexture, aoBlur: MTLTexture, proj: simd_float4x4, size: CGSize) {
        let r1 = MTLRenderPassDescriptor()
        r1.colorAttachments[0].texture = aoRaw
        r1.colorAttachments[0].loadAction = .dontCare
        r1.colorAttachments[0].storeAction = .store
        if let e = cmd.makeRenderCommandEncoder(descriptor: r1) {
            e.setRenderPipelineState(ssaoPipeline)
            e.setFragmentTexture(depth, index: 0)
            var u = Uniforms(proj: proj, invProj: proj.inverse,
                             params: SIMD4<Float>(radius, bias, intensity, power),
                             params2: SIMD4<Float>(Float(size.width), Float(size.height), 0, 0))
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }

        let r2 = MTLRenderPassDescriptor()
        r2.colorAttachments[0].texture = aoBlur
        r2.colorAttachments[0].loadAction = .dontCare
        r2.colorAttachments[0].storeAction = .store
        if let e = cmd.makeRenderCommandEncoder(descriptor: r2) {
            e.setRenderPipelineState(blurPipeline)
            e.setFragmentTexture(aoRaw, index: 0)
            var texel = SIMD2<Float>(1.0 / Float(size.width), 1.0 / Float(size.height))
            e.setFragmentBytes(&texel, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
    }
}
