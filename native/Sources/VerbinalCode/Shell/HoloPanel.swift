import SwiftUI

/// "Spacecraft-HUD" glass styling for a floating info card: a **crisp, cool-tinted dark-glass plane**,
/// tilted in 3-D (and subtly yawed by the camera so it reads as standing IN the scene), with a bright thin
/// cyan rim, corner brackets, and faint scanlines — the holographic-readout look. Deliberately one
/// self-contained file so the aesthetic is one place to iterate on; reusable via `.holoPanel()`.
///
/// Sharpness note: it does NOT use `.ultraThinMaterial` — blurring the busy 3-D board behind the card reads
/// muddy. A near-opaque dark gradient keeps the text razor-sharp and the panel crisp against the scene.
struct HoloPanel: ViewModifier {
    var width: CGFloat = 256
    var tint: Color = .holoCyan
    var tiltDegrees: Double = 11      // forward lean (top away) — the card is a plane, not a sticker
    var yawDegrees: Double? = nil     // camera-driven turn; nil: the `holoYawDegrees` the card's host sets

    @SwiftUI.Environment(\.flatCards) private var flat: Bool
    /// The camera's turn, set by the card's host on each camera tick. Read HERE only — so a camera move re-renders the
    /// panel's lean, never the card's content.
    @SwiftUI.Environment(\.holoYawDegrees) private var hostYaw: Double

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 13).padding(.vertical, 11)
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
            .rotation3DEffect(.degrees(flat ? 0 : tiltDegrees), axis: (x: 1, y: 0, z: 0), perspective: 0.42)
            .rotation3DEffect(.degrees(flat ? 0 : (yawDegrees ?? hostYaw)),  axis: (x: 0, y: 1, z: 0), perspective: 0.42)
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
    /// Spacecraft-HUD glass panel — a crisp tilted dark-glass plane with a cyan rim glow, corner brackets,
    /// and scanlines. `yawDegrees` is driven by the camera so the card turns with the scene. See `HoloPanel`.
    func holoPanel(width: CGFloat = 256, tint: Color = .holoCyan,
                   tiltDegrees: Double = 11, yawDegrees: Double? = nil) -> some View {
        modifier(HoloPanel(width: width, tint: tint, tiltDegrees: tiltDegrees, yawDegrees: yawDegrees))
    }
}

/// The camera's turn for a floating card's panel (`HoloPanel`), set by the card's host on camera ticks.
private struct HoloYawKey: EnvironmentKey { static let defaultValue: Double = 0 }
extension EnvironmentValues {
    var holoYawDegrees: Double {
        get { self[HoloYawKey.self] }
        set { self[HoloYawKey.self] = newValue }
    }
}

/// Floating cards lie flat (no 3-D lean) — while the window is captured (X-1).
private struct FlatCardsKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var flatCards: Bool {
        get { self[FlatCardsKey.self] }
        set { self[FlatCardsKey.self] = newValue }
    }
}
