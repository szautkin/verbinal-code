import AppKit

// Verbinal Code app icon generator — the family chassis shared with Verbinal (big V) and
// VerbinalThought (big T + small V badge): royal-blue outer ring with a teal accent dot, dotted teal
// inner circle on a white disc, dark-navy rounded letterform. Verbinal Code = big C + the V badge.
//
// Colors are the exact family values (sampled from the shipped Verbinal 1024 icon, sRGB).
// Run:  swift native/Packaging/make-app-icon.swift <out-1024.png>
// then downscale with sips into AppIcon.appiconset and `iconutil -c icns` for the .icns
// (see the sibling files in this folder — they were produced by exactly that).

let ringBlue = NSColor(srgbRed: 0.1442, green: 0.4058, blue: 0.8776, alpha: 1)
let accentTeal = NSColor(srgbRed: 0.0, green: 0.7611, blue: 0.8643, alpha: 1)
let navy = NSColor(srgbRed: 0.0698, green: 0.1224, blue: 0.2180, alpha: 1)

func main() {
    let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "app-icon-1024.png"
    // Draw into an explicit 1024×1024-PIXEL bitmap. `NSImage.lockFocus` renders at the screen's backing scale, so
    // on a Retina Mac its "1024" came out 2048 px — iconutil then silently dropped it from the .icns (no ic10, the
    // App Store's required 512@2x image).
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8,
                                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                        bytesPerRow: 0, bitsPerPixel: 0),
          let gctx = NSGraphicsContext(bitmapImageRep: bitmap) else { print("no bitmap"); return }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = gctx
    let ctx = gctx.cgContext
    let c = CGPoint(x: 512, y: 512)   // AppKit coords: y up

    // white interior disc — the family's inside-the-ring is WHITE (transparent only outside)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillEllipse(in: CGRect(x: c.x - 460, y: c.y - 460, width: 920, height: 920))

    // outer ring (outer r≈460, width≈92 — measured from the shipped Verbinal icon)
    ctx.setStrokeColor(ringBlue.cgColor)
    ctx.setLineWidth(92)
    ctx.strokeEllipse(in: CGRect(x: c.x - 414, y: c.y - 414, width: 828, height: 828))

    // teal accent disc on the ring, NE (~45°)
    let aPos = CGPoint(x: c.x + cos(CGFloat.pi / 4) * 414, y: c.y + sin(CGFloat.pi / 4) * 414)
    ctx.setFillColor(accentTeal.cgColor)
    ctx.fillEllipse(in: CGRect(x: aPos.x - 58, y: aPos.y - 58, width: 116, height: 116))

    // dotted inner circle (40 dots, r≈268, dot r≈9.5)
    for i in 0..<40 {
        let t = CGFloat(i) / 40 * 2 * .pi
        let p = CGPoint(x: c.x + cos(t) * 268, y: c.y + sin(t) * 268)
        ctx.fillEllipse(in: CGRect(x: p.x - 9.5, y: p.y - 9.5, width: 19, height: 19))
    }

    // the big C: an open arc in the family's rounded-stroke language, opening RIGHT
    ctx.setStrokeColor(navy.cgColor)
    ctx.setLineWidth(96)
    ctx.setLineCap(.round)
    let arc = CGMutablePath()
    arc.addArc(center: CGPoint(x: 512, y: 448), radius: 158, startAngle: 0.62, endAngle: -0.62, clockwise: false)
    ctx.addPath(arc)
    ctx.strokePath()

    // the small V badge on top, in its teal open ring (VerbinalThought's motif)
    let vCenter = CGPoint(x: 512, y: 712)
    ctx.setStrokeColor(accentTeal.cgColor)
    ctx.setLineWidth(30)
    let ring = CGMutablePath()
    ring.addArc(center: vCenter, radius: 84, startAngle: 2.05, endAngle: 1.1, clockwise: false)
    ctx.addPath(ring)
    ctx.strokePath()
    ctx.setStrokeColor(navy.cgColor)
    ctx.setLineWidth(34)
    ctx.setLineCap(.round)
    let v = CGMutablePath()
    v.move(to: CGPoint(x: vCenter.x - 46, y: vCenter.y + 62))
    v.addLine(to: CGPoint(x: vCenter.x, y: vCenter.y - 40))
    v.addLine(to: CGPoint(x: vCenter.x + 46, y: vCenter.y + 62))
    ctx.addPath(v)
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()

    guard let png = bitmap.representation(using: .png, properties: [:]) else { print("encode fail"); return }
    try? png.write(to: URL(fileURLWithPath: out))
    print("wrote \(out)")
}

main()
