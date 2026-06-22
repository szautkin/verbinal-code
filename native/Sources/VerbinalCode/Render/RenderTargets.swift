import Metal
import CoreGraphics

/// Owns every offscreen texture the frame renders through, (re)allocated when the drawable resizes.
/// View-independent (built from a `device` + a `size`) so the render-snapshot harness can drive the
/// full pipeline headlessly.
///
/// A2 allocates the HDR scene target + its MSAA source + depth. Later steps grow this with the shadow
/// map (A3), the SSAO depth/AO textures (A4), and the bloom chain (A6).
final class RenderTargets {
    let device: MTLDevice
    private(set) var size = CGSize.zero

    // Main pass: 4× MSAA HDR color (memoryless tile RAM) resolved into a sampleable 1× HDR texture.
    private(set) var hdrColorMS: MTLTexture?
    private(set) var hdrColor: MTLTexture?
    private(set) var depthMS: MTLTexture?

    // SSAO: single-sample scene depth (prepass) + the AO texture and its blur ping-pong.
    private(set) var sceneDepth: MTLTexture?
    private(set) var aoRaw: MTLTexture?
    private(set) var aoBlur: MTLTexture?

    // Bloom ping-pong (half-res HDR).
    private(set) var bloomA: MTLTexture?
    private(set) var bloomB: MTLTexture?

    // Depth-of-field output (full-res HDR) — the scene with a tilt-shift focal blur, fed into bloom.
    private(set) var hdrDof: MTLTexture?

    // Directional-light shadow map — size-independent, allocated once.
    private(set) var shadowMap: MTLTexture?

    // Planar floor reflection — a deliberately LOW, FIXED resolution (so it's heavily blurred by the
    // upscale, and size-independent → the baseplate can hold it once like the shadow map). 4× MSAA source
    // resolved into a sampleable 1× texture; transient depth.
    static let reflectionW = 480, reflectionH = 270
    private(set) var reflectionMS: MTLTexture?
    private(set) var reflection: MTLTexture?
    private(set) var reflectionDepthMS: MTLTexture?
    var reflectionSize: CGSize { CGSize(width: Self.reflectionW, height: Self.reflectionH) }

    init(device: MTLDevice) {
        self.device = device
        let sd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.depthFormat,
                                                          width: RenderConfig.shadowSize,
                                                          height: RenderConfig.shadowSize, mipmapped: false)
        sd.usage = [.renderTarget, .shaderRead]
        sd.storageMode = .private
        shadowMap = device.makeTexture(descriptor: sd)

        let rms = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.hdrFormat,
                                                           width: Self.reflectionW, height: Self.reflectionH, mipmapped: false)
        rms.textureType = .type2DMultisample
        rms.sampleCount = RenderConfig.sampleCount
        rms.usage = [.renderTarget]
        rms.storageMode = .memoryless
        reflectionMS = device.makeTexture(descriptor: rms)
        let rr = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.hdrFormat,
                                                          width: Self.reflectionW, height: Self.reflectionH, mipmapped: false)
        rr.usage = [.renderTarget, .shaderRead]
        rr.storageMode = .private
        reflection = device.makeTexture(descriptor: rr)
        let rd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.depthFormat,
                                                          width: Self.reflectionW, height: Self.reflectionH, mipmapped: false)
        rd.textureType = .type2DMultisample
        rd.sampleCount = RenderConfig.sampleCount
        rd.usage = [.renderTarget]
        rd.storageMode = .memoryless
        reflectionDepthMS = device.makeTexture(descriptor: rd)
    }

    /// (Re)allocate for `size` (pixels). No-op when the size is unchanged. Safe to call every frame.
    func ensure(size newSize: CGSize) {
        let w = max(1, Int(newSize.width.rounded())), h = max(1, Int(newSize.height.rounded()))
        if hdrColor != nil, Int(size.width) == w, Int(size.height) == h { return }
        size = CGSize(width: w, height: h)

        // 4× MSAA HDR color — transient (only feeds the resolve), so memoryless on Apple-Silicon TBDR.
        let ms = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.hdrFormat,
                                                          width: w, height: h, mipmapped: false)
        ms.textureType = .type2DMultisample
        ms.sampleCount = RenderConfig.sampleCount
        ms.usage = [.renderTarget]
        ms.storageMode = .memoryless
        hdrColorMS = device.makeTexture(descriptor: ms)

        // Resolved 1× HDR — sampled by SSAO/bloom/composite.
        let res = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.hdrFormat,
                                                           width: w, height: h, mipmapped: false)
        res.usage = [.renderTarget, .shaderRead]
        res.storageMode = .private
        hdrColor = device.makeTexture(descriptor: res)

        // DoF output — full-res HDR (the focal-blurred scene), then bloom + composite read it.
        let dof = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.hdrFormat,
                                                           width: w, height: h, mipmapped: false)
        dof.usage = [.renderTarget, .shaderRead]
        dof.storageMode = .private
        hdrDof = device.makeTexture(descriptor: dof)

        // 4× MSAA depth — transient (never read after the pass), memoryless.
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.depthFormat,
                                                         width: w, height: h, mipmapped: false)
        d.textureType = .type2DMultisample
        d.sampleCount = RenderConfig.sampleCount
        d.usage = [.renderTarget]
        d.storageMode = .memoryless
        depthMS = device.makeTexture(descriptor: d)

        // Single-sample scene depth (the SSAO prepass writes this; the SSAO pass samples it).
        let sd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.depthFormat,
                                                          width: w, height: h, mipmapped: false)
        sd.usage = [.renderTarget, .shaderRead]
        sd.storageMode = .private
        sceneDepth = device.makeTexture(descriptor: sd)

        // AO + its blur (R8). Sampled by the main pass to modulate ambient.
        func ao() -> MTLTexture? {
            let a = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
            a.usage = [.renderTarget, .shaderRead]
            a.storageMode = .private
            return device.makeTexture(descriptor: a)
        }
        aoRaw = ao()
        aoBlur = ao()

        // Bloom ping-pong at half resolution.
        let bw = max(1, w / 2), bh = max(1, h / 2)
        func bloom() -> MTLTexture? {
            let b = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.hdrFormat, width: bw, height: bh, mipmapped: false)
            b.usage = [.renderTarget, .shaderRead]
            b.storageMode = .private
            return device.makeTexture(descriptor: b)
        }
        bloomA = bloom()
        bloomB = bloom()

        // Dual-filter bloom mip chain: 6 levels from half-res down, each half the previous. Down-then-up
        // with tent filters gives a smooth, very wide, ring-free glow (vs the old fixed-res stair-step).
        var mips: [MTLTexture] = []
        var mw = bw, mh = bh
        for _ in 0..<6 {
            let md = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.hdrFormat, width: mw, height: mh, mipmapped: false)
            md.usage = [.renderTarget, .shaderRead]; md.storageMode = .private
            if let t = device.makeTexture(descriptor: md) { mips.append(t) }
            mw = max(1, mw / 2); mh = max(1, mh / 2)
            if mw <= 2 || mh <= 2 { break }
        }
        bloomMips = mips
    }

    /// Half-resolution bloom size (pixels).
    var bloomSize: CGSize { CGSize(width: max(1, Int(size.width) / 2), height: max(1, Int(size.height) / 2)) }
    /// Dual-filter bloom down/up mip chain (index 0 = half-res).
    private(set) var bloomMips: [MTLTexture] = []
}
