import Metal
import CoreGraphics

/// Dual-filter HDR bloom (Jimenez / "Next-gen post in Call of Duty"): soft-threshold the bright pixels,
/// then a down/up mip pyramid — 13-tap downsample to the smallest mip, then 9-tap tent upsample additively
/// back up. The result is a very wide, smooth, ring-free glow (vs the old fixed-res growing-Gaussian that
/// stair-stepped). The composite adds the returned half-res texture before tonemapping.
final class BloomPass {
    enum Err: Error { case build }

    private let thresholdPipeline: MTLRenderPipelineState
    private let downPipeline: MTLRenderPipelineState
    private let upPipeline: MTLRenderPipelineState

    var threshold: Float = 1.3   // only true emissives (beacons/arcs) bloom — higher so nothing balloons into a sun
    var knee: Float = 0.7

    init(device: MTLDevice) throws {
        let lib = try device.makeLibrary(source: postFXShaderSource, options: nil)
        guard let v = lib.makeFunction(name: "fullscreen_vtx"),
              let th = lib.makeFunction(name: "bloom_threshold_frag"),
              let dn = lib.makeFunction(name: "bloom_down13_frag"),
              let up = lib.makeFunction(name: "bloom_up_tent_frag") else { throw Err.build }
        func pipe(_ f: MTLFunction, additive: Bool) throws -> MTLRenderPipelineState {
            let p = MTLRenderPipelineDescriptor()
            p.vertexFunction = v; p.fragmentFunction = f
            p.colorAttachments[0].pixelFormat = RenderConfig.hdrFormat; p.rasterSampleCount = 1
            if additive {   // upsample accumulates each mip onto the higher one
                p.colorAttachments[0].isBlendingEnabled = true
                p.colorAttachments[0].rgbBlendOperation = .add
                p.colorAttachments[0].sourceRGBBlendFactor = .one
                p.colorAttachments[0].destinationRGBBlendFactor = .one
            }
            return try device.makeRenderPipelineState(descriptor: p)
        }
        thresholdPipeline = try pipe(th, additive: false)
        downPipeline = try pipe(dn, additive: false)
        upPipeline = try pipe(up, additive: true)
    }

    private func draw(_ cmd: MTLCommandBuffer, into target: MTLTexture, load: MTLLoadAction = .dontCare,
                      _ body: (MTLRenderCommandEncoder) -> Void) {
        let r = MTLRenderPassDescriptor()
        r.colorAttachments[0].texture = target
        r.colorAttachments[0].loadAction = load
        r.colorAttachments[0].storeAction = .store
        guard let e = cmd.makeRenderCommandEncoder(descriptor: r) else { return }
        body(e)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
    }

    /// `mips[0]` is half-res; each subsequent mip is half again. Returns mips[0] (the accumulated bloom).
    @discardableResult
    func encode(commandBuffer cmd: MTLCommandBuffer, hdr: MTLTexture, mips: [MTLTexture]) -> MTLTexture {
        guard let m0 = mips.first else { return hdr }
        // Threshold the full HDR straight into mip0 (half-res).
        draw(cmd, into: m0) { e in
            e.setRenderPipelineState(thresholdPipeline)
            e.setFragmentTexture(hdr, index: 0)
            var p = SIMD4<Float>(threshold, knee, 0, 0)
            e.setFragmentBytes(&p, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        }
        // Downsample chain: each mip[i] = down13(mip[i-1]).
        for i in 1..<mips.count {
            let src = mips[i - 1]
            var texel = SIMD2<Float>(1.0 / Float(src.width), 1.0 / Float(src.height))
            draw(cmd, into: mips[i]) { e in
                e.setRenderPipelineState(downPipeline)
                e.setFragmentTexture(src, index: 0)
                e.setFragmentBytes(&texel, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            }
        }
        // Upsample chain: additively accumulate the lower mip's tent into the higher mip, bottom-up.
        for i in stride(from: mips.count - 1, to: 0, by: -1) {
            let src = mips[i]
            var texel = SIMD2<Float>(1.0 / Float(src.width), 1.0 / Float(src.height))
            draw(cmd, into: mips[i - 1], load: .load) { e in   // load → keep the higher mip, add onto it
                e.setRenderPipelineState(upPipeline)
                e.setFragmentTexture(src, index: 0)
                e.setFragmentBytes(&texel, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            }
        }
        return m0
    }
}
