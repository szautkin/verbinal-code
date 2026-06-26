import SwiftUI

/// "Spacecraft-HUD" glass styling for a floating info card: a subtly **3-D-tilted translucent plane** with a
/// coloured rim glow and four corner brackets — the holographic readout look. Deliberately a single
/// self-contained file so the aesthetic is one place to iterate on; reusable (the function / file / package
/// hover cards can adopt `.holoPanel()` later for a consistent upgrade). First user: `PlateCard`.
///
/// All SwiftUI (no Metal): the tilt is a `rotation3DEffect`, the glass is layered material + gradients. A
/// fully in-world billboard would be heavier (text-to-texture, depth) — a deliberate later step.
struct HoloPanel: ViewModifier {
    var width: CGFloat = 268
    var tint: Color = .holoCyan
    var tiltDegrees: Double = 7

    func body(content: Content) -> some View {
        content
            .padding(13)
            .frame(width: width, alignment: .leading)
            .background(glass)
            .overlay(rim)
            .overlay(brackets)
            .compositingGroup()
            .shadow(color: tint.opacity(0.30), radius: 14, y: 2)    // holographic edge bloom
            .shadow(color: .black.opacity(0.45), radius: 10, y: 6)  // ground it against the scene
            .rotation3DEffect(.degrees(tiltDegrees), axis: (x: 1, y: -0.14, z: 0), perspective: 0.55)
    }

    /// Layered glass: translucent material base + a top-down sheen + a faint inner vignette for depth.
    private var glass: some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay(
                LinearGradient(colors: [.white.opacity(0.18), .clear, tint.opacity(0.07)],
                               startPoint: .top, endPoint: .bottom))
            .overlay(
                RadialGradient(colors: [.clear, .black.opacity(0.20)], center: .center,
                               startRadius: 40, endRadius: 190))
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    /// Cool rim light along the edge — the glowing border of a holo-panel.
    private var rim: some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .strokeBorder(LinearGradient(colors: [tint.opacity(0.75), .white.opacity(0.25), tint.opacity(0.4)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
    }

    /// Four L-shaped corner ticks — the classic spacecraft-readout framing.
    private var brackets: some View {
        GeometryReader { geo in
            let len: CGFloat = 11, i: CGFloat = 3, w = geo.size.width, h = geo.size.height
            Path { p in
                p.move(to: CGPoint(x: i, y: i + len));         p.addLine(to: CGPoint(x: i, y: i));         p.addLine(to: CGPoint(x: i + len, y: i))
                p.move(to: CGPoint(x: w - i - len, y: i));     p.addLine(to: CGPoint(x: w - i, y: i));     p.addLine(to: CGPoint(x: w - i, y: i + len))
                p.move(to: CGPoint(x: i, y: h - i - len));     p.addLine(to: CGPoint(x: i, y: h - i));     p.addLine(to: CGPoint(x: i + len, y: h - i))
                p.move(to: CGPoint(x: w - i - len, y: h - i)); p.addLine(to: CGPoint(x: w - i, y: h - i)); p.addLine(to: CGPoint(x: w - i, y: h - i - len))
            }
            .stroke(tint.opacity(0.8), lineWidth: 1.2)
        }
        .allowsHitTesting(false)
    }
}

extension Color {
    /// Hologram cyan — the default HUD rim/glow tint.
    static let holoCyan = Color(red: 0.45, green: 0.85, blue: 1.0)
    /// Warm amber for a hub island (a God-module "sun").
    static let holoAmber = Color(red: 1.0, green: 0.82, blue: 0.40)
}

extension View {
    /// Spacecraft-HUD glass panel — a tilted translucent plane with a coloured rim glow + corner brackets.
    /// See `HoloPanel`.
    func holoPanel(width: CGFloat = 268, tint: Color = .holoCyan, tiltDegrees: Double = 7) -> some View {
        modifier(HoloPanel(width: width, tint: tint, tiltDegrees: tiltDegrees))
    }
}
