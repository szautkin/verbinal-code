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
}

/// The fully-resolved appearance handed to the scene builder.
struct ResolvedStyle {
    var shape: ShapeClass
    var color: SIMD3<Float>
    var roughness: Float
    var metalness: Float
    var heightScale: Float
}

struct BoardLegend: Codable, Equatable {
    var categories: [PrimitiveCategory: PrimitiveStyle] = [:]
    var promotedDirs: Set<String> = []              // directories shown as a 3D module container
    var instanceOverrides: [String: PrimitiveStyle] = [:]   // keyed by function id / file path / "pkg:…" / dir path

    static let `default` = BoardLegend()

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
        return ResolvedStyle(
            shape: ov?.shape ?? cat?.shape ?? builtinShape,
            color: ov?.color ?? cat?.color ?? builtinColor,
            roughness: ov?.roughness ?? cat?.roughness ?? mat.roughness,
            metalness: ov?.metalness ?? cat?.metalness ?? mat.metalness,
            heightScale: ov?.heightScale ?? cat?.heightScale ?? 1.0)
    }
}
