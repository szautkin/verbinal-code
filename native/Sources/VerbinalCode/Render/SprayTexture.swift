import Metal
import MetalKit
import CoreGraphics
import CoreText
import AppKit
import simd

/// Generates and caches the spray-paint decal textures painted on file boxes.
///
/// Each texture is produced once on the CPU with Core Graphics — feathered glyph stamps for
/// soft paint edges plus mask-weighted overspray speckle so the grain follows the letterforms
/// (a real "rattle-can" look) — then uploaded as an `MTLTexture` the DecalPass samples on the
/// GPU. The look is deterministic (seeded by text+color) so the same tag always renders the
/// same image and live edits hit the cache instead of re-rendering.
final class SprayTextureCache {
    private let device: MTLDevice
    private let loader: MTKTextureLoader
    private let cache = NSCache<NSString, MTLTexture>()   // bounded, LRU-evicting

    init(device: MTLDevice) {
        self.device = device
        self.loader = MTKTextureLoader(device: device)
        cache.countLimit = 96   // ~1 MB each; evicts least-recently-used so editing can't leak VRAM
    }

    func texture(text: String, colorIndex: Int) -> MTLTexture? {
        let key = "\(colorIndex)|\(text)" as NSString
        if let t = cache.object(forKey: key) { return t }
        guard let cg = Self.renderImage(text: text, colorIndex: colorIndex),
              let tex = try? loader.newTexture(cgImage: cg, options: [.SRGB: false]) else { return nil }
        cache.setObject(tex, forKey: key)
        return tex
    }

    // MARK: paint

    private static let dim = 512

    // Internal (not private) so tests can verify the paint is deterministic at the pixel level.
    static func renderImage(text: String, colorIndex: Int) -> CGImage? {
        let S = dim
        let rgb = sprayRGBclamped(colorIndex)
        let display = String(text.uppercased().prefix(5))   // uppercase FIRST (ß→SS) then clip to 5
        guard !display.isEmpty else { return nil }

        // Heavy, slightly slanted graffiti lettering, sized down as the label grows (1→350 … 5→140).
        let fontSize: CGFloat = min(350, 700 / CGFloat(display.count))
        let font = NSFont.systemFont(ofSize: fontSize, weight: .black)
        let slant: CGFloat = -7 * .pi / 180

        // Deterministic PRNG seeded by the tag so the grain is stable across edits/frames.
        var seed: UInt32 = 2166136261
        for b in display.utf8 { seed = (seed ^ UInt32(b)) &* 16777619 }
        seed ^= UInt32(colorIndex &+ 1) &* 2654435761
        if seed == 0 { seed = 0x9E3779B9 }
        func rnd() -> Float {
            seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
            return Float(seed) / Float(UInt32.max)
        }

        // 1) Glyph coverage mask (grayscale) — used to weight the overspray.
        var mask = [UInt8](repeating: 0, count: S * S)
        let gray = CGColorSpaceCreateDeviceGray()
        mask.withUnsafeMutableBytes { raw in
            guard let mctx = CGContext(data: raw.baseAddress, width: S, height: S, bitsPerComponent: 8,
                                       bytesPerRow: S, space: gray,
                                       bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            mctx.setFillColor(gray: 0, alpha: 1); mctx.fill(CGRect(x: 0, y: 0, width: S, height: S))
            drawText(display, into: mctx, color: .white, font: font, slant: slant, S: S)
        }

        // 2) Color context for the painted decal (premultiplied RGBA).
        let rgbSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8,
                                  bytesPerRow: S * 4, space: rgbSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: S, height: S))

        let R = CGFloat(rgb.x), G = CGFloat(rgb.y), B = CGFloat(rgb.z)

        // Overspray: tiny dots, denser/stronger on the letters, with a softer halo just outside
        // them (sampled from a nearby mask point). Collected into a few alpha buckets so we issue
        // ~8 batched fills instead of thousands of setFillColor/fill calls — fast enough for a
        // live edit (a few ms) instead of the tens of ms a per-dot loop cost.
        let dots = 8000
        let buckets = 8
        var rects = [[CGRect]](repeating: [], count: buckets)
        for _ in 0..<dots {
            let x = Int(rnd() * Float(S - 1))
            let y = Int(rnd() * Float(S - 1))
            let m = Float(mask[y * S + x]) / 255.0
            var alpha: Float = 0
            var radius: Float = 0
            if m > 0.5 {
                if rnd() < 0.85 { alpha = 0.12 + rnd() * 0.30; radius = 0.6 + rnd() * 1.7 }
            } else {
                let ox = x + Int((rnd() - 0.5) * 26)
                let oy = y + Int((rnd() - 0.5) * 26)
                if ox >= 0, ox < S, oy >= 0, oy < S, mask[oy * S + ox] > 128, rnd() < 0.5 {
                    alpha = 0.05 + rnd() * 0.16; radius = 0.5 + rnd() * 1.3
                }
            }
            if alpha > 0 {
                let b = min(buckets - 1, Int(alpha * Float(buckets)))
                rects[b].append(CGRect(x: CGFloat(x) - CGFloat(radius), y: CGFloat(y) - CGFloat(radius),
                                       width: CGFloat(radius * 2), height: CGFloat(radius * 2)))
            }
        }
        for b in 0..<buckets where !rects[b].isEmpty {
            ctx.setFillColor(red: R, green: G, blue: B, alpha: CGFloat((Float(b) + 0.5) / Float(buckets)))
            for r in rects[b] { ctx.addEllipse(in: r) }
            ctx.fillPath()
        }

        // Core glyphs: a few jittered low-alpha stamps feather the edges, then one near-solid
        // pass lays down the body — so the letter reads but keeps a sprayed, slightly soft edge.
        let stamps = 6
        for i in 0..<stamps {
            let last = (i == stamps - 1)
            let a: CGFloat = last ? 0.9 : 0.16
            let jx = last ? 0 : CGFloat((rnd() - 0.5) * 7)
            let jy = last ? 0 : CGFloat((rnd() - 0.5) * 7)
            ctx.saveGState()
            ctx.translateBy(x: jx, y: jy)
            drawText(display, into: ctx, color: NSColor(srgbRed: R, green: G, blue: B, alpha: a),
                     font: font, slant: slant, S: S)
            ctx.restoreGState()
        }

        return ctx.makeImage()
    }

    /// Draw `s` centered, with a graffiti slant, into the given context.
    private static func drawText(_ s: String, into ctx: CGContext, color: NSColor,
                                 font: NSFont, slant: CGFloat, S: Int) {
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: para]
        let astr = NSAttributedString(string: s, attributes: attrs)
        let bounds = astr.size()

        ctx.saveGState()
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        // slant about the canvas center
        let c = CGFloat(S) / 2
        ctx.translateBy(x: c, y: c); ctx.rotate(by: slant); ctx.translateBy(x: -c, y: -c)
        let rect = CGRect(x: (CGFloat(S) - bounds.width) / 2, y: (CGFloat(S) - bounds.height) / 2,
                          width: bounds.width, height: bounds.height)
        astr.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }
}
