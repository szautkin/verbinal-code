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
    private var cache: [String: MTLTexture] = [:]

    init(device: MTLDevice) {
        self.device = device
        self.loader = MTKTextureLoader(device: device)
    }

    func texture(text: String, colorIndex: Int) -> MTLTexture? {
        let key = "\(colorIndex)|\(text)"
        if let t = cache[key] { return t }
        guard let cg = Self.renderImage(text: text, colorIndex: colorIndex),
              let tex = try? loader.newTexture(cgImage: cg, options: [.SRGB: false]) else { return nil }
        cache[key] = tex
        return tex
    }

    // MARK: paint

    private static let dim = 512

    private static func renderImage(text: String, colorIndex: Int) -> CGImage? {
        let S = dim
        let rgb = sprayRGBclamped(colorIndex)
        let display = String(text.prefix(3)).uppercased()
        guard !display.isEmpty else { return nil }

        // Heavy, slightly slanted graffiti lettering, sized to the character count.
        let fontSize: CGFloat = display.count >= 3 ? 215 : (display.count == 2 ? 285 : 350)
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

        // Overspray: many tiny dots. On-glyph dots are denser/stronger; a softer halo is thrown
        // just outside the letters by sampling a random nearby mask point.
        let dots = 14000
        for _ in 0..<dots {
            let x = Int(rnd() * Float(S - 1))
            let y = Int(rnd() * Float(S - 1))
            let m = Float(mask[y * S + x]) / 255.0
            var alpha: CGFloat = 0
            var radius: CGFloat = 0
            if m > 0.5 {
                // on the letter — dense speckle that builds up the paint body
                if rnd() < 0.85 { alpha = CGFloat(0.12 + rnd() * 0.30); radius = CGFloat(0.6 + rnd() * 1.7) }
            } else {
                // possible halo — check a nearby point a few px away
                let ox = x + Int((rnd() - 0.5) * 26)
                let oy = y + Int((rnd() - 0.5) * 26)
                if ox >= 0, ox < S, oy >= 0, oy < S, mask[oy * S + ox] > 128, rnd() < 0.5 {
                    alpha = CGFloat(0.05 + rnd() * 0.16); radius = CGFloat(0.5 + rnd() * 1.3)
                }
            }
            if alpha > 0 {
                ctx.setFillColor(red: R, green: G, blue: B, alpha: alpha)
                ctx.fillEllipse(in: CGRect(x: CGFloat(x) - radius, y: CGFloat(y) - radius,
                                           width: radius * 2, height: radius * 2))
            }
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
