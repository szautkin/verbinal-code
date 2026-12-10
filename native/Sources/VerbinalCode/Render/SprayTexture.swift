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
/// Thread-safe: `NSCache` and `MTKTextureLoader` are, and each paint draws into its own context — so the build queue
/// warms a board's labels (`warm`) and the main actor only looks them up.
final class SprayTextureCache: @unchecked Sendable {
    private let device: MTLDevice
    private let loader: MTKTextureLoader
    private let cache = NSCache<NSString, MTLTexture>()   // bounded by bytes, LRU-evicting

    init(device: MTLDevice) {
        self.device = device
        self.loader = MTKTextureLoader(device: device)
        // Bounded by what the textures weigh, not how many there are: a 96-entry cap thrashed on Chromium's 151 package
        // names + island captions, re-painting most of them on the main actor at every rebuild (420–535 ms a toggle).
        cache.countLimit = 0
        cache.totalCostLimit = Self.byteBudget
    }
    /// What the labels may hold in video memory (a package name ~1 MB, a caption ~2.8 MB with its mips).
    static let byteBudget = 384 << 20

    func texture(text: String, colorIndex: Int) -> MTLTexture? {
        let key = "\(colorIndex)|\(text)" as NSString
        if let t = cache.object(forKey: key) { return t }
        guard let cg = Self.renderImage(text: text, colorIndex: colorIndex),
              let tex = try? loader.newTexture(cgImage: cg, options: [.SRGB: false]) else { return nil }
        cache.setObject(tex, forKey: key, cost: Self.dim * Self.dim * 4)
        return tex
    }

    /// Paint, now, every texture `labels` will ask for — called on the build queue with the board, so applying it on
    /// the main actor only finds them (the same keys `BoardViewport.packageDecals` uses).
    func warm(_ labels: [PackageLabel]) {
        for l in labels {
            if l.faceUp { _ = captionTexture(text: l.text, muted: l.muted) } else { _ = texture(text: l.text, colorIndex: Self.packageColorIndex) }
        }
    }
    /// The ink a package's name is painted in.
    static let packageColorIndex = 6

    /// An island NAME painted on the floor — clean etched map lettering, NOT the rattle-can spray
    /// (graffiti stays a *user tag on a box*; a map label has to read like part of the terrain).
    /// `muted` = the auto-base default name (fainter ink); bright = a user-authored name.
    func captionTexture(text: String, muted: Bool) -> MTLTexture? {
        let key = "cap|\(muted ? "m" : "b")|\(text)" as NSString
        if let t = cache.object(forKey: key) { return t }
        // Mipmapped (QA3-06): a name seen small or at a grazing angle samples a smaller copy instead of aliasing into
        // jagged lines; the decal pass samples with mip and anisotropic filtering.
        guard let cg = Self.renderCaptionImage(text: text, muted: muted),
              let tex = try? loader.newTexture(cgImage: cg, options: [.SRGB: false, .allocateMipmaps: true,
                                                                       .generateMipmaps: true]) else { return nil }
        cache.setObject(tex, forKey: key, cost: Self.captionCanvas.width * Self.captionCanvas.height * 4 * 4 / 3)
        return tex
    }

    /// A caption's canvas: as wide as a line of lettering is (2:1), not a square whose top and bottom stayed empty.
    static let captionCanvas = (width: 1024, height: 512)
    /// The decal quad's depth for its width — the canvas's shape, so the lettering isn't stretched.
    static var captionAspect: Float { Float(captionCanvas.height) / Float(captionCanvas.width) }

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
        seed ^= UInt32(truncatingIfNeeded: colorIndex &+ 1) &* 2654435761   // total: a committable marks.json colorIndex is unclamped Codable Int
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

    /// Paint an island-name caption: heavy tracked uppercase, dark ink over a faint light halo so it
    /// stays legible on ANY plate tint (light auto-islands and vivid user slabs alike). Longer names fit
    /// (16 chars vs the spray's 5) by measuring and scaling to the canvas. Deterministic — same text in,
    /// same pixels out (tests hash it). Internal (not private) so tests can verify at the pixel level.
    static func renderCaptionImage(text: String, muted: Bool) -> CGImage? {
        let W = captionCanvas.width, H = captionCanvas.height
        let display = String(text.uppercased().prefix(16)).trimmingCharacters(in: .whitespaces)
        guard !display.isEmpty else { return nil }

        let rgbSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8,
                                  bytesPerRow: W * 4, space: rgbSpace,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: W, height: H))

        // The line fills the canvas width less a margin, capped so 1–2 character names don't balloon. Tracking spreads
        // the letters into a surveyed, stenciled-on-the-ground look — as a share of the size (0.14 em), so the line
        // keeps its proportions at any size. (QA3-06: a fixed 14 pt, measured at 100 pt and drawn smaller, made the
        // line wider than the canvas — "HUMAN UI SHELL" lost 27 px a side, its H and L.)
        let font = captionFont(display, width: CGFloat(W) - 2 * captionMargin, cap: CGFloat(H) * 0.74)
        let kern = font.pointSize * captionTracking
        // Two ink schemes for two homes: BRIGHT (a user-authored name, painted ON its light plate) is
        // dark ink + light halo; MUTED (an auto-base atlas label, printed on the sea BESIDE the island)
        // is light ink + dark halo so it reads over the void in every backdrop (studio and deep space).
        let ink: NSColor = muted ? NSColor(srgbRed: 0.86, green: 0.90, blue: 0.96, alpha: 0.78)
                                 : NSColor(srgbRed: 0.10, green: 0.12, blue: 0.16, alpha: 0.88)
        let halo: NSColor = muted ? NSColor(srgbRed: 0.05, green: 0.07, blue: 0.11, alpha: 0.35)
                                  : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.32)
        // Halo first (4 cardinal offsets), then the ink — a poor-man's outline that survives both a
        // near-white auto plate and a saturated user slab without a per-pixel blur pass.
        for (dx, dy) in [(3, 0), (-3, 0), (0, 3), (0, -3)] {
            drawCaption(display, into: ctx, color: halo, font: font, kern: kern, size: CGSize(width: W, height: H),
                        offset: CGSize(width: dx, height: dy))
        }
        drawCaption(display, into: ctx, color: ink, font: font, kern: kern, size: CGSize(width: W, height: H), offset: .zero)
        return ctx.makeImage()
    }

    static let captionTracking: CGFloat = 0.14   // letter spacing, as a share of the font size
    static let captionMargin: CGFloat = 40       // each side, room for the 3 px halo and the last letter's overhang

    /// The heavy system font at the size that sets `text` (with its tracking) at most `width` wide and `cap` tall.
    static func captionFont(_ text: String, width: CGFloat, cap: CGFloat) -> NSFont {
        func drawnWidth(_ size: CGFloat) -> CGFloat {
            NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .heavy),
                                                          .kern: size * captionTracking]).size().width
        }
        let ref: CGFloat = 100
        var size = min(cap, ref * width / max(drawnWidth(ref), 1))   // the width is linear in the size (tracking is too)
        while size > 4, drawnWidth(size) > width { size -= 1 }        // …but glyph metrics round: never trust it to the pixel
        return NSFont.systemFont(ofSize: size, weight: .heavy)
    }

    private static func drawCaption(_ s: String, into ctx: CGContext, color: NSColor,
                                    font: NSFont, kern: CGFloat, size: CGSize, offset: CGSize) {
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let astr = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color,
                                                              .kern: kern, .paragraphStyle: para])
        let bounds = astr.size()
        ctx.saveGState()
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        let rect = CGRect(x: (size.width - bounds.width) / 2 + offset.width,
                          y: (size.height - bounds.height) / 2 + offset.height,
                          width: bounds.width, height: bounds.height)
        astr.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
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
