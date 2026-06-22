import simd

/// CAD glossary mapping each `FunctionKind` to a redundant *shape + hue* pair.
///
/// Per the visual spec (arc-dec/visual-spec-react-express/07), encoding a
/// function's kind in both its silhouette and its color makes the diagram
/// legible even for color-blind viewers and at distances where hue washes out.
/// `glyphStyle(for:)` is the single source of truth; SwiftUI surfaces that need
/// the same hue as plain `Double`s should call `kindColorRGB(_:)`.

/// The family of extruded CAD primitives used to render a function shape.
enum ShapeClass: Int, CaseIterable, Hashable, Codable {
    // The original six. NEW cases are APPENDED (never reordered) so a persisted legend's Int raw values
    // stay valid across versions.
    case prism, panel, cappedPrism, cylinder, frustum, capsule
    // Shape-grammar lexicon (arc-dec/repo-to-3d-shape-grammar.md): construct shapes the classifier maps to.
    case sphere, octahedron, icosahedron, cone, pyramid, torus, strata, spikedSphere, shard
    // Plate base option (an 8-sided prism).
    case octagon

    var label: String {
        switch self {
        case .prism: return "Box"; case .panel: return "Panel"; case .cappedPrism: return "Capped"
        case .cylinder: return "Cylinder"; case .frustum: return "Frustum"; case .capsule: return "Capsule"
        case .sphere: return "Sphere"; case .octahedron: return "Octahedron"; case .icosahedron: return "Crystal"
        case .cone: return "Cone"; case .pyramid: return "Pyramid"; case .torus: return "Ring"
        case .strata: return "Strata"; case .spikedSphere: return "Spiked"; case .shard: return "Shard"
        case .octagon: return "Octagon"
        }
    }
}

/// The base shape of a plate's foundation slab.
enum PlateShape: String, Codable, CaseIterable, Sendable {
    case rect, circle, octagon
    /// The mesh used to render the plate slab. Round/octagon plates disc-pack their files (BoardScene
    /// `discPack`) and size the slab to that disc, so the shape hugs the cluster instead of ringing it.
    var shapeClass: ShapeClass {
        switch self { case .rect: return .prism; case .circle: return .cylinder; case .octagon: return .octagon }
    }
}

/// A shape + color pairing for a single function kind.
struct GlyphStyle {
    let shape: ShapeClass
    let color: SIMD3<Float>
}

/// Resolve the canonical shape and semantic color for a function `kind`.
func glyphStyle(for kind: FunctionKind) -> GlyphStyle {
    switch kind {
    case .pure:      return GlyphStyle(shape: .prism,       color: SIMD3(0.40, 0.74, 0.52)) // green
    case .impure:    return GlyphStyle(shape: .prism,       color: SIMD3(0.30, 0.52, 0.82)) // blue (default)
    case .event:     return GlyphStyle(shape: .cappedPrism, color: SIMD3(0.86, 0.34, 0.34)) // red
    case .component: return GlyphStyle(shape: .panel,       color: SIMD3(0.64, 0.42, 0.82)) // purple-magenta
    case .generator: return GlyphStyle(shape: .cylinder,    color: SIMD3(0.28, 0.70, 0.68)) // teal
    case .factory:   return GlyphStyle(shape: .frustum,     color: SIMD3(0.88, 0.62, 0.30)) // amber
    case .entry:     return GlyphStyle(shape: .capsule,     color: SIMD3(0.80, 0.82, 0.86)) // steel
    }
}

/// Module-level grey for a file slab that contains no functions.
let fileSlabColor = SIMD3<Float>(0.40, 0.42, 0.46)

/// The same semantic color as `glyphStyle(for:)`, as `Double`s for SwiftUI.
func kindColorRGB(_ kind: FunctionKind) -> (Double, Double, Double) {
    let c = glyphStyle(for: kind).color
    return (Double(c.x), Double(c.y), Double(c.z))
}
