import SwiftUI

// Shared Shell-chrome tokens: the dark panel background, the monospaced "CAD" type ramp, and the
// translucent callout-card modifier. Factored out of the cards/panels that copy-pasted them so the
// look is defined once. Each token reproduces the exact value its call sites already used, so adopting
// them is behaviour-preserving.

extension Color {
    /// The flat dark panel background used by the Legend + MCP settings panes.
    static let panelBackground = Color(red: 0.11, green: 0.12, blue: 0.14)
    /// Faint white hairline the callout cards draw between sections (divider overlays + flag pills).
    static let cardHairline = Color.white.opacity(0.08)
    /// Slightly stronger white the callout cards + popovers use for their 1px rounded border.
    static let cardBorder = Color.white.opacity(0.12)
}

// Shared `NodeKind` presentation: the SF Symbol + tint each kind shows in chrome (the Selection list,
// and any future kind-keyed list). Lives here, next to the Theme tokens, so the kind→glyph/tint
// vocabulary is defined once instead of re-spelled inline per panel. `NodeKind` itself stays a pure Core
// type (no SwiftUI), so this presentation layer is the natural single home. Reproduces the exact glyph
// names + semantic colours SelectionPanel used, so adopting it is behaviour-preserving.
extension NodeKind {
    /// SF Symbol name representing this kind (folder / file / function / module / channel).
    var glyphName: String {
        switch self {
        case .folder:   return "folder"
        case .file:     return "doc"
        case .function: return "function"
        case .module:   return "shippingbox"
        case .channel:  return "antenna.radiowaves.left.and.right"
        }
    }
    /// Tint colour for this kind in chrome. Functions/files/modules carry a hue; the rest read secondary.
    var tintColor: Color {
        switch self {
        case .function: return .blue
        case .file:     return .orange
        case .module:   return .purple
        default:        return .secondary
        }
    }
}

extension Font {
    // Monospaced "CAD callout" ramp (FunctionCard / ScreenCard / InfoCard / Legend rows).
    static let cadTitle    = Font.system(size: 13, weight: .semibold, design: .monospaced)
    static let cadHeading  = Font.system(size: 12, weight: .semibold, design: .monospaced)
    static let cadFile     = Font.system(size: 11, weight: .semibold, design: .monospaced)
    static let cadBody     = Font.system(size: 11, design: .monospaced)
    static let cadLabel    = Font.system(size: 10, weight: .medium, design: .monospaced)
    static let cadCaption  = Font.system(size: 10, design: .monospaced)
    // Proportional panel ramp (headings, list rows, captions, fine print).
    static let panelRowTitle     = Font.system(size: 13, weight: .medium)
    static let panelSectionTitle = Font.system(size: 12, weight: .semibold)
    static let panelRowSubtitle  = Font.system(size: 12, weight: .medium)
    static let panelMeta         = Font.system(size: 12)
    static let panelControlLabel = Font.system(size: 11, weight: .medium)
    static let panelBody         = Font.system(size: 11)
    static let panelCaption      = Font.system(size: 10)
    static let panelFootnote     = Font.system(size: 9)
}

/// The dark, translucent "CAD callout" chrome the hover cards share: fixed-width, hairline border,
/// soft shadow. Reproduces the exact padding/frame/background/overlay/shadow chain the cards emitted.
struct CalloutCard: ViewModifier {
    let width: CGFloat
    func body(content: Content) -> some View {
        content.padding(10).frame(width: width, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.cardBorder, lineWidth: 1))
            .shadow(radius: 8, y: 4)
    }
}

extension View {
    func cadCallout(width: CGFloat) -> some View { modifier(CalloutCard(width: width)) }
}

// SIMD3<Float> <-> SwiftUI Color bridge for the legend colour wells (was in LegendPanel; same module, so
// every existing caller still resolves).
extension SIMD3 where Scalar == Float {
    var swiftColor: Color { Color(.sRGB, red: Double(x), green: Double(y), blue: Double(z)) }
}
extension Color {
    var simd3: SIMD3<Float> {
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? NSColor.gray
        return SIMD3(Float(ns.redComponent), Float(ns.greenComponent), Float(ns.blueComponent))
    }
}
