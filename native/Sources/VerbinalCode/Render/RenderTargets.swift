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

    /// Storage for TRANSIENT MSAA/depth attachments (written + resolved within a single pass, never read
    /// back). `.memoryless` keeps them in tile RAM on Apple-Silicon TBDR GPUs — but it FAILS to allocate on
    /// non-TBDR (Intel/AMD) Macs, where `makeTexture` returns nil and the renderer's guard then early-returns
    /// every frame → a permanently black board. Fall back to `.private` (real VRAM) off Apple GPUs.
    private lazy var transientStorage: MTLStorageMode = device.supportsFamily(.apple2) ? .memoryless : .private

    // Main pass: 4× MSAA HDR color (memoryless tile RAM) resolved into a sampleable 1× HDR texture.
    private(set) var hdrColorMS: MTLTexture?
    private(set) var hdrColor: MTLTexture?
    private(set) var depthMS: MTLTexture?

    // SSAO: single-sample scene depth (prepass) + the AO texture and its blur ping-pong.
    private(set) var sceneDepth: MTLTexture?
    private(set) var aoRaw: MTLTexture?
    private(set) var aoBlur: MTLTexture?

    // Depth-of-field output (full-res HDR) — the scene with a tilt-shift focal blur, fed into bloom.
    private(set) var hdrDof: MTLTexture?

    /// Allocate the DoF target on demand (first frame with cinematicDoF on at the current size).
    func ensureDoF() {
        guard hdrDof == nil, size.width > 0 else { return }
        let dof = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.hdrFormat,
                                                           width: Int(size.width), height: Int(size.height),
                                                           mipmapped: false)
        dof.usage = [.renderTarget, .shaderRead]
        dof.storageMode = .private
        hdrDof = device.makeTexture(descriptor: dof)
    }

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
        allocateStaticIfNeeded()
    }

    /// Size-INDEPENDENT targets (shadow map + planar reflection). Allocated once, but RE-tried from
    /// ensure() when nil — a transient init-time failure used to leave them nil forever, which made
    /// allocationsComplete unreachable and thrashed the size-dependent targets every frame.
    private func allocateStaticIfNeeded() {
        if shadowMap == nil {
            let sd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.depthFormat,
                                                              width: RenderConfig.shadowSize,
                                                              height: RenderConfig.shadowSize, mipmapped: false)
            sd.usage = [.renderTarget, .shaderRead]; sd.storageMode = .private
            shadowMap = device.makeTexture(descriptor: sd)
        }
        if reflectionMS == nil {
            let rms = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.hdrFormat,
                                                               width: Self.reflectionW, height: Self.reflectionH, mipmapped: false)
            rms.textureType = .type2DMultisample; rms.sampleCount = RenderConfig.sampleCount
            rms.usage = [.renderTarget]; rms.storageMode = transientStorage
            reflectionMS = device.makeTexture(descriptor: rms)
        }
        if reflection == nil {
            let rr = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.hdrFormat,
                                                              width: Self.reflectionW, height: Self.reflectionH, mipmapped: false)
            rr.usage = [.renderTarget, .shaderRead]; rr.storageMode = .private
            reflection = device.makeTexture(descriptor: rr)
        }
        if reflectionDepthMS == nil {
            let rd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.depthFormat,
                                                              width: Self.reflectionW, height: Self.reflectionH, mipmapped: false)
            rd.textureType = .type2DMultisample; rd.sampleCount = RenderConfig.sampleCount
            rd.usage = [.renderTarget]; rd.storageMode = transientStorage
            reflectionDepthMS = device.makeTexture(descriptor: rd)
        }
    }

    /// True when the last ensure() got EVERY texture it asked for — the retry key. Keying the early
    /// return on hdrColor alone meant a partial failure (memory pressure eating sceneDepth/bloom)
    /// never retried at that size: SSAO/bloom silently stayed off forever.
    private var allocationsComplete = false

    /// (Re)allocate for `size` (pixels). No-op when the size is unchanged. Safe to call every frame.
    func ensure(size newSize: CGSize) {
        let w = max(1, Int(newSize.width.rounded())), h = max(1, Int(newSize.height.rounded()))
        if allocationsComplete, Int(size.width) == w, Int(size.height) == h { return }
        allocateStaticIfNeeded()   // self-heal a transient init failure so the size targets stop thrashing
        size = CGSize(width: w, height: h)

        // 4× MSAA HDR color — transient (only feeds the resolve), so memoryless on Apple-Silicon TBDR.
        let ms = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.hdrFormat,
                                                          width: w, height: h, mipmapped: false)
        ms.textureType = .type2DMultisample
        ms.sampleCount = RenderConfig.sampleCount
        ms.usage = [.renderTarget]
        ms.storageMode = transientStorage
        hdrColorMS = device.makeTexture(descriptor: ms)

        // Resolved 1× HDR — sampled by SSAO/bloom/composite.
        let res = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.hdrFormat,
                                                           width: w, height: h, mipmapped: false)
        res.usage = [.renderTarget, .shaderRead]
        res.storageMode = .private
        hdrColor = device.makeTexture(descriptor: res)

        // DoF output — allocated LAZILY via ensureDoF(): cinematic DoF defaults off, and a full-res
        // RGBA16F target (~28MB at Retina 2560x1440) shouldn't sit in VRAM for a beauty-shot toggle.
        hdrDof = nil

        // 4× MSAA depth — transient (never read after the pass), memoryless.
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.depthFormat,
                                                         width: w, height: h, mipmapped: false)
        d.textureType = .type2DMultisample
        d.sampleCount = RenderConfig.sampleCount
        d.usage = [.renderTarget]
        d.storageMode = transientStorage
        depthMS = device.makeTexture(descriptor: d)

        // Single-sample scene depth (the SSAO prepass writes this; the SSAO pass samples it).
        let sd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.depthFormat,
                                                          width: w, height: h, mipmapped: false)
        sd.usage = [.renderTarget, .shaderRead]
        sd.storageMode = .private
        sceneDepth = device.makeTexture(descriptor: sd)

        // AO + its blur (R8) at HALF RESOLUTION: AO only modulates the ambient term and is box-blurred
        // right after, so it's low-frequency by nature — half-res cuts the heaviest per-orbit-frame aux
        // pass (21 depth samples + hemisphere ALU per pixel, then a 25-tap blur) ~4x on every GPU. The
        // main pass upsamples via its linear UV sampler; the reflection pass set the low-res precedent.
        func ao() -> MTLTexture? {
            let a = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm,
                                                             width: max(1, w / 2), height: max(1, h / 2),
                                                             mipmapped: false)
            a.usage = [.renderTarget, .shaderRead]
            a.storageMode = .private
            return device.makeTexture(descriptor: a)
        }
        aoRaw = ao()
        aoBlur = ao()

        // Dual-filter bloom mip chain: 6 levels from half-res down, each half the previous. Down-then-up
        // with tent filters gives a smooth, very wide, ring-free glow (vs the old fixed-res stair-step).
        var mips: [MTLTexture] = []
        var mw = max(1, w / 2), mh = max(1, h / 2)
        for _ in 0..<6 {
            let md = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.bloomFormat, width: mw, height: mh, mipmapped: false)
            md.usage = [.renderTarget, .shaderRead]; md.storageMode = .private
            if let t = device.makeTexture(descriptor: md) { mips.append(t) }
            mw = max(1, mw / 2); mh = max(1, mh / 2)
            if mw <= 2 || mh <= 2 { break }
        }
        bloomMips = mips
        // The retry key: every allocation above must have landed (bloom's count varies with size —
        // "non-empty" is its success test; hdrDof is deliberately lazy and excluded).
        allocationsComplete = hdrColorMS != nil && hdrColor != nil && depthMS != nil
            && sceneDepth != nil && aoRaw != nil && aoBlur != nil
            && shadowMap != nil && reflectionMS != nil && reflection != nil && reflectionDepthMS != nil
            && !bloomMips.isEmpty
    }

    /// Half-resolution bloom size (pixels).
    var bloomSize: CGSize { CGSize(width: max(1, Int(size.width) / 2), height: max(1, Int(size.height) / 2)) }
    /// Dual-filter bloom down/up mip chain (index 0 = half-res).
    private(set) var bloomMips: [MTLTexture] = []
}
