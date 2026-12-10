import SwiftUI

/// "Spacecraft-HUD" glass styling for a floating info card: a **crisp, cool-tinted dark-glass plane** with a bright
/// thin cyan rim, corner brackets, and faint scanlines — the holographic-readout look. Deliberately one
/// self-contained file so the aesthetic is one place to iterate on; reusable via `.holoPanel()`.
///
/// Sharpness: the card is ALWAYS straight, facing the person (the user, 2026-12-09). It used to lean in 3-D and turn
/// with the camera; a `rotation3DEffect` draws the card flat into an image and resamples that image onto the tilted
/// plane, so every glyph came out about half a pixel soft. Straight, text is drawn on the pixel grid — sharp. It does
/// NOT use `.ultraThinMaterial` either: blurring the busy board behind it reads muddy; a near-opaque gradient doesn't.
struct HoloPanel: ViewModifier {
    var width: CGFloat = 256
    var tint: Color = .holoCyan
    /// The panel's side padding.
    static let sidePadding: CGFloat = 13
    /// How far a scrolling part reaches into that padding, so its indicator runs there — never over the text, which
    /// keeps the card's one right edge (the island card's numbers sat under the scroll bar).
    static let scrollGutter: CGFloat = sidePadding - 3
    static let verticalPadding: CGFloat = 11

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Self.sidePadding).padding(.vertical, Self.verticalPadding)
            .frame(width: width, alignment: .leading)
            .background(glass)
            .overlay(scanlines)
            .overlay(topHighlight, alignment: .top)
            .overlay(rim)
            .overlay(brackets)
            .compositingGroup()
            .shadow(color: tint.opacity(0.55), radius: 7)        // crisp cyan edge glow (not a soft drop shadow)
            .shadow(color: tint.opacity(0.30), radius: 1.5)      // tight inner sharpening halo
            .shadow(color: .black.opacity(0.55), radius: 3, y: 3)
    }

    private static let radius: CGFloat = 11
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Self.radius, style: .continuous) }

    /// Near-opaque cool dark glass with a vertical gradient + a faint top cyan wash — sharp, not muddy.
    private var glass: some View {
        shape.fill(
            LinearGradient(colors: [Color(red: 0.05, green: 0.09, blue: 0.13).opacity(0.93),
                                    Color(red: 0.02, green: 0.04, blue: 0.07).opacity(0.90)],
                           startPoint: .top, endPoint: .bottom))
        .overlay(shape.fill(LinearGradient(colors: [tint.opacity(0.10), .clear],
                                           startPoint: .top, endPoint: .center)))
    }

    /// Faint horizontal scanlines — the holo-CRT texture. Very low opacity so text stays legible.
    private var scanlines: some View {
        GeometryReader { geo in
            Path { p in
                var y: CGFloat = 2
                while y < geo.size.height { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: geo.size.width, y: y)); y += 3 }
            }
            .stroke(Color.white.opacity(0.035), lineWidth: 0.5)
        }
        .clipShape(shape)
        .allowsHitTesting(false)
    }

    /// A bright 1px highlight just inside the top edge — the lit leading edge of the glass.
    private var topHighlight: some View {
        LinearGradient(colors: [.white.opacity(0.55), tint.opacity(0.2), .clear], startPoint: .leading, endPoint: .trailing)
            .frame(height: 1).padding(.horizontal, Self.radius * 0.7).padding(.top, 1)
            .allowsHitTesting(false)
    }

    /// Crisp cool rim along the edge.
    private var rim: some View {
        shape.strokeBorder(
            LinearGradient(colors: [tint.opacity(0.95), .white.opacity(0.35), tint.opacity(0.55)],
                           startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2)
    }

    /// Four bright L-shaped corner ticks — the spacecraft-readout framing.
    private var brackets: some View {
        GeometryReader { geo in
            let len: CGFloat = 13, i: CGFloat = 2.5, w = geo.size.width, h = geo.size.height
            Path { p in
                p.move(to: CGPoint(x: i, y: i + len));         p.addLine(to: CGPoint(x: i, y: i));         p.addLine(to: CGPoint(x: i + len, y: i))
                p.move(to: CGPoint(x: w - i - len, y: i));     p.addLine(to: CGPoint(x: w - i, y: i));     p.addLine(to: CGPoint(x: w - i, y: i + len))
                p.move(to: CGPoint(x: i, y: h - i - len));     p.addLine(to: CGPoint(x: i, y: h - i));     p.addLine(to: CGPoint(x: i + len, y: h - i))
                p.move(to: CGPoint(x: w - i - len, y: h - i)); p.addLine(to: CGPoint(x: w - i, y: h - i)); p.addLine(to: CGPoint(x: w - i, y: h - i - len))
            }
            .stroke(tint.opacity(0.95), lineWidth: 1.5)
            .shadow(color: tint.opacity(0.7), radius: 2)
        }
        .allowsHitTesting(false)
    }
}

extension Color {
    /// Hologram cyan — the default HUD rim/glow tint.
    static let holoCyan = Color(red: 0.40, green: 0.86, blue: 1.0)
    /// Warm amber for a hub island (a God-module "sun").
    static let holoAmber = Color(red: 1.0, green: 0.80, blue: 0.38)
}

extension View {
    /// Spacecraft-HUD glass panel — a crisp, straight dark-glass plane with a cyan rim glow, corner brackets, and
    /// scanlines. See `HoloPanel`.
    func holoPanel(width: CGFloat = 256, tint: Color = .holoCyan) -> some View {
        modifier(HoloPanel(width: width, tint: tint))
    }
}
