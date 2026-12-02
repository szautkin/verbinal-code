import SwiftUI
import AppKit

/// Verbinal's robot glyph — the Regular weight of `robot.symbolset` (Packaging/Assets.xcassets, copied from Verbinal,
/// where it matches the Windows client's Robot glyph), as vector paths: antenna, rounded head, two eyes, mouth bar.
/// GENERATED from the symbol's SVG so it is the same drawing wherever the asset catalog is not there (a `swift run`
/// binary, previews, tests). Aspect 62.00 : 70.00.
struct RobotGlyph: Shape {
    static let aspect: CGFloat = 0.88571   // width / height

    func path(in rect: CGRect) -> Path {
        // Fit the glyph's box into `rect`, centred, keeping its aspect.
        let height = min(rect.height, rect.width / Self.aspect), width = height * Self.aspect
        let origin = CGPoint(x: rect.midX - width / 2, y: rect.midY - height / 2)
        func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + x * width, y: origin.y + y * height) }
        var p = Path()
        p.move(to: q(0.14516, 0.28571))
        p.addLine(to: q(0.85484, 0.28571))
        p.addCurve(to: q(1.00000, 0.41429), control1: q(0.93502, 0.28571), control2: q(1.00000, 0.34327))
        p.addLine(to: q(1.00000, 0.87143))
        p.addCurve(to: q(0.85484, 1.00000), control1: q(1.00000, 0.94244), control2: q(0.93502, 1.00000))
        p.addLine(to: q(0.14516, 1.00000))
        p.addCurve(to: q(0.00000, 0.87143), control1: q(0.06498, 1.00000), control2: q(0.00000, 0.94244))
        p.addLine(to: q(0.00000, 0.41429))
        p.addCurve(to: q(0.14516, 0.28571), control1: q(0.00000, 0.34327), control2: q(0.06498, 0.28571))
        p.closeSubpath()
        p.move(to: q(0.16935, 0.35714))
        p.addCurve(to: q(0.08065, 0.43571), control1: q(0.12035, 0.35714), control2: q(0.08065, 0.39231))
        p.addLine(to: q(0.08065, 0.85000))
        p.addCurve(to: q(0.16935, 0.92857), control1: q(0.08065, 0.89340), control2: q(0.12035, 0.92857))
        p.addLine(to: q(0.83065, 0.92857))
        p.addCurve(to: q(0.91935, 0.85000), control1: q(0.87965, 0.92857), control2: q(0.91935, 0.89340))
        p.addLine(to: q(0.91935, 0.43571))
        p.addCurve(to: q(0.83065, 0.35714), control1: q(0.91935, 0.39231), control2: q(0.87965, 0.35714))
        p.closeSubpath()
        p.move(to: q(0.20000, 0.58571))
        p.addCurve(to: q(0.29032, 0.50571), control1: q(0.20000, 0.54153), control2: q(0.24044, 0.50571))
        p.addCurve(to: q(0.38065, 0.58571), control1: q(0.34021, 0.50571), control2: q(0.38065, 0.54153))
        p.addCurve(to: q(0.29032, 0.66571), control1: q(0.38065, 0.62990), control2: q(0.34021, 0.66571))
        p.addCurve(to: q(0.20000, 0.58571), control1: q(0.24044, 0.66571), control2: q(0.20000, 0.62990))
        p.closeSubpath()
        p.move(to: q(0.61935, 0.58571))
        p.addCurve(to: q(0.70968, 0.50571), control1: q(0.61935, 0.54153), control2: q(0.65979, 0.50571))
        p.addCurve(to: q(0.80000, 0.58571), control1: q(0.75956, 0.50571), control2: q(0.80000, 0.54153))
        p.addCurve(to: q(0.70968, 0.66571), control1: q(0.80000, 0.62990), control2: q(0.75956, 0.66571))
        p.addCurve(to: q(0.61935, 0.58571), control1: q(0.65979, 0.66571), control2: q(0.61935, 0.62990))
        p.closeSubpath()
        p.move(to: q(0.36290, 0.79286))
        p.addLine(to: q(0.63710, 0.79286))
        p.addCurve(to: q(0.67742, 0.82857), control1: q(0.65937, 0.79286), control2: q(0.67742, 0.80884))
        p.addLine(to: q(0.67742, 0.82857))
        p.addCurve(to: q(0.63710, 0.86429), control1: q(0.67742, 0.84830), control2: q(0.65937, 0.86429))
        p.addLine(to: q(0.36290, 0.86429))
        p.addCurve(to: q(0.32258, 0.82857), control1: q(0.34063, 0.86429), control2: q(0.32258, 0.84830))
        p.addLine(to: q(0.32258, 0.82857))
        p.addCurve(to: q(0.36290, 0.79286), control1: q(0.32258, 0.80884), control2: q(0.34063, 0.79286))
        p.closeSubpath()
        p.move(to: q(0.40323, 0.08571))
        p.addCurve(to: q(0.50000, 0.00000), control1: q(0.40323, 0.03837), control2: q(0.44655, 0.00000))
        p.addCurve(to: q(0.59677, 0.08571), control1: q(0.55345, 0.00000), control2: q(0.59677, 0.03837))
        p.addCurve(to: q(0.50000, 0.17143), control1: q(0.59677, 0.13306), control2: q(0.55345, 0.17143))
        p.addCurve(to: q(0.40323, 0.08571), control1: q(0.44655, 0.17143), control2: q(0.40323, 0.13306))
        p.closeSubpath()
        p.move(to: q(0.47258, 0.15714))
        p.addLine(to: q(0.52742, 0.15714))
        p.addLine(to: q(0.52742, 0.30000))
        p.addLine(to: q(0.47258, 0.30000))
        p.closeSubpath()
        return p
    }
}
