import simd

/// User-editable mapping from code primitive → 3D shape + appearance. Persisted per repo (like spray
/// tags). The board's hard-coded shape/color choices become the *built-in defaults* the resolver falls
/// back to; the legend (per category) and per-instance overrides layer on top.
///
/// Resolution order, highest first: per-instance override → category style → built-in.

enum PrimitiveCategory: String, Codable, CaseIterable, Hashable {
    case function, file, module, package

    var label: String {
        switch self {
        case .function: return "Functions"; case .file: return "Files"
        case .module: return "Modules"; case .package: return "Packages"
        }
    }
}

/// A partial appearance patch — every field nil means "inherit". Used both for a category's style and
/// for a single instance's override.
struct PrimitiveStyle: Codable, Equatable {
    var shape: ShapeClass? = nil       // nil → built-in (functions keep their per-kind shape)
    var color: SIMD3<Float>? = nil     // nil → built-in (per-kind / district / band color)
    var roughness: Float? = nil
    var metalness: Float? = nil
    var heightScale: Float? = nil      // multiplies the built-in height

    /// All fields inherit → the entry carries no override and can be dropped from the legend dictionaries.
    var isEmpty: Bool { shape == nil && color == nil && roughness == nil && metalness == nil && heightScale == nil }
}

/// The fully-resolved appearance handed to the scene builder.
struct ResolvedStyle {
    var shape: ShapeClass
    var color: SIMD3<Float>
    var roughness: Float
    var metalness: Float
    var heightScale: Float
    var chosenColor = false   // the colour came from the legend (a person's or an assistant's choice), not the built-in
}

struct BoardLegend: Codable, Equatable {
    var categories: [PrimitiveCategory: PrimitiveStyle] = [:]
    var promotedDirs: Set<String> = []              // directories shown as a 3D module container
    var instanceOverrides: [String: PrimitiveStyle] = [:]   // keyed by function id / file path / "pkg:…" / dir path
    /// Per FUNCTION-TYPE styles — a tier between the single `.function` category and per-instance overrides:
    /// by the function's KIND (pure/impure/event/…) and by its recovered CONSTRUCT role (handler/reducer/…).
    var functionKindStyles: [FunctionKind: PrimitiveStyle] = [:]
    var constructStyles: [Construct: PrimitiveStyle] = [:]

    static let `default` = BoardLegend()

    init() {}
    // Tolerant decode: a persisted legend missing the newer per-type maps loads with the rest intact (rather
    // than failing the decode and resetting the user's whole legend). Mirrors SceneOverlay.
    enum CodingKeys: String, CodingKey { case categories, promotedDirs, instanceOverrides, functionKindStyles, constructStyles }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        categories = try c.decodeIfPresent([PrimitiveCategory: PrimitiveStyle].self, forKey: .categories) ?? [:]
        promotedDirs = try c.decodeIfPresent(Set<String>.self, forKey: .promotedDirs) ?? []
        instanceOverrides = try c.decodeIfPresent([String: PrimitiveStyle].self, forKey: .instanceOverrides) ?? [:]
        functionKindStyles = try c.decodeIfPresent([FunctionKind: PrimitiveStyle].self, forKey: .functionKindStyles) ?? [:]
        constructStyles = try c.decodeIfPresent([Construct: PrimitiveStyle].self, forKey: .constructStyles) ?? [:]
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(categories, forKey: .categories)
        try c.encode(promotedDirs, forKey: .promotedDirs)
        try c.encode(instanceOverrides, forKey: .instanceOverrides)
        try c.encode(functionKindStyles, forKey: .functionKindStyles)
        try c.encode(constructStyles, forKey: .constructStyles)
    }

    /// Built-in material fallback per category (so an un-customized repo still gets nice materials).
    static func builtinMaterial(_ category: PrimitiveCategory) -> (roughness: Float, metalness: Float) {
        switch category {
        case .function: return (0.38, 0.0)   // lacquered (was 0.55 matte) — catches a crisp key highlight
        case .file:     return (0.45, 0.0)   // semi-gloss painted resin (was 0.72 clay)
        case .module:   return (0.60, 0.0)   // plates a touch softer than the boxes
        case .package:  return (0.5, 0.28)   // resistors read as slightly metallic
        }
    }

    func resolve(_ category: PrimitiveCategory, id: String?,
                 builtinShape: ShapeClass, builtinColor: SIMD3<Float>) -> ResolvedStyle {
        let cat = categories[category]
        let ov = id.flatMap { instanceOverrides[$0] }
        let mat = Self.builtinMaterial(category)
        let chosen = ov?.color ?? cat?.color
        return ResolvedStyle(
            shape: ov?.shape ?? cat?.shape ?? builtinShape,
            color: chosen ?? builtinColor,
            roughness: ov?.roughness ?? cat?.roughness ?? mat.roughness,
            metalness: ov?.metalness ?? cat?.metalness ?? mat.metalness,
            heightScale: ov?.heightScale ?? cat?.heightScale ?? 1.0,
            chosenColor: chosen != nil)
    }

    // MARK: legend-editor seed values + helpers (lifted out of the SwiftUI @ViewBuilder closures so
    // they're documented in one place and unit-testable; the panels just call these).

    static let categorySeedColor    = SIMD3<Float>(0.55, 0.6, 0.7)   // LegendPanel category Color toggle
    static let instanceSeedColor    = SIMD3<Float>(0.6, 0.6, 0.72)   // ShapeEditPopover Color toggle
    static let subRowSeedColor      = SIMD3<Float>(0.6, 0.62, 0.7)   // subStyleRow "assign a colour" fallback
    static let subRowSwatchFallback = SIMD3<Float>(0.5, 0.5, 0.55)   // greyed swatch when there's no built-in hue

    /// The style a freshly-enabled category gets: the built-in material + neutral height (shape/colour inherit).
    static func enabledCategoryStyle(_ c: PrimitiveCategory) -> PrimitiveStyle {
        let m = builtinMaterial(c)
        return PrimitiveStyle(roughness: m.roughness, metalness: m.metalness, heightScale: 1)
    }

    /// Functions resolve through FOUR tiers, most-specific first: per-instance override → CONSTRUCT-role
    /// style (only when the function is classified, i.e. construct ≠ .plain) → KIND style → `.function`
    /// category → the built-in shape/colour the scene computed. So broad "all events are spheres" (kind) can
    /// be refined by "handlers are cones" (construct), and a single pinned element still wins over both.
    func resolveFunction(id: String?, kind: FunctionKind, construct: Construct?,
                         builtinShape: ShapeClass, builtinColor: SIMD3<Float>) -> ResolvedStyle {
        let ov = id.flatMap { instanceOverrides[$0] }
        let cs = construct.flatMap { $0 != .plain ? constructStyles[$0] : nil }
        let ks = functionKindStyles[kind]
        let cat = categories[.function]
        let mat = Self.builtinMaterial(.function)
        let chosen = ov?.color ?? cs?.color ?? ks?.color ?? cat?.color
        return ResolvedStyle(
            shape: ov?.shape ?? cs?.shape ?? ks?.shape ?? cat?.shape ?? builtinShape,
            color: chosen ?? builtinColor,
            roughness: ov?.roughness ?? cs?.roughness ?? ks?.roughness ?? cat?.roughness ?? mat.roughness,
            metalness: ov?.metalness ?? cs?.metalness ?? ks?.metalness ?? cat?.metalness ?? mat.metalness,
            heightScale: ov?.heightScale ?? cs?.heightScale ?? ks?.heightScale ?? cat?.heightScale ?? 1.0,
            chosenColor: chosen != nil)
    }
}
