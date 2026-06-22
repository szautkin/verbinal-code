import simd

/// User-facing CodeWorld appearance: the BACKGROUND environment (sky gradient + hemispheric ambient + fog)
/// and the MATERIAL finish (how glossy the surfaces are). Both are user-settable (View menu + MCP) and
/// persisted. The renderer reads these into `GPUUniforms` each frame — backgrounds bake into the sky/fog/
/// ambient values, the finish into `appearance.x` (clearcoat sheen).

/// One coherent lighting environment: what the void looks like + how much sky/ground fill the surfaces get.
struct Environment {
    var zenith: SIMD3<Float>       // background sky gradient — overhead
    var horizon: SIMD3<Float>      // background sky gradient — horizon band
    var ground: SIMD3<Float>       // background sky gradient — lower
    var ambientSky: SIMD3<Float>   // hemispheric fill — up
    var ambientGround: SIMD3<Float>// hemispheric fill — down (bounce)
    var fogMax: Float              // ceiling on the distance/height fog toward the horizon colour
}

/// The backdrop the board floats in. `studio` is the default clean blue; `light` is a bright showroom;
/// `dark` is the old premium-space look; `neutral` is an even grey.
enum BackgroundStyle: String, CaseIterable, Codable, Sendable {
    case studio, light, dark, neutral

    var label: String {
        switch self {
        case .studio: return "Studio Blue"
        case .light:  return "Light"
        case .dark:   return "Dark Space"
        case .neutral:return "Neutral Grey"
        }
    }

    var environment: Environment {
        switch self {
        case .studio:   // clean blue-grey studio (the default)
            return Environment(zenith: SIMD3(0.16, 0.19, 0.26), horizon: SIMD3(0.34, 0.40, 0.50),
                               ground: SIMD3(0.12, 0.14, 0.19),
                               ambientSky: SIMD3(0.40, 0.45, 0.55), ambientGround: SIMD3(0.16, 0.16, 0.18),
                               fogMax: 0.32)
        case .light:    // bright clean showroom — everything plainly lit on a soft white-grey
            return Environment(zenith: SIMD3(0.52, 0.55, 0.62), horizon: SIMD3(0.78, 0.81, 0.86),
                               ground: SIMD3(0.60, 0.63, 0.69),
                               ambientSky: SIMD3(0.66, 0.68, 0.74), ambientGround: SIMD3(0.42, 0.43, 0.46),
                               fogMax: 0.42)
        case .dark:     // premium deep space (the original chiaroscuro)
            return Environment(zenith: SIMD3(0.020, 0.028, 0.045), horizon: SIMD3(0.058, 0.078, 0.120),
                               ground: SIMD3(0.012, 0.015, 0.025),
                               ambientSky: SIMD3(0.17, 0.22, 0.31), ambientGround: SIMD3(0.035, 0.035, 0.045),
                               fogMax: 0.50)
        case .neutral:  // even mid-grey — no colour cast
            return Environment(zenith: SIMD3(0.30, 0.31, 0.34), horizon: SIMD3(0.44, 0.45, 0.48),
                               ground: SIMD3(0.27, 0.28, 0.31),
                               ambientSky: SIMD3(0.46, 0.47, 0.50), ambientGround: SIMD3(0.30, 0.31, 0.33),
                               fogMax: 0.36)
        }
    }
}

/// How glossy the surfaces are — drives the clearcoat sheen lobe (`GPUUniforms.appearance.x`).
enum MaterialFinish: String, CaseIterable, Codable, Sendable {
    case matte, satin, glossy

    var label: String {
        switch self {
        case .matte:  return "Matte"
        case .satin:  return "Satin"
        case .glossy: return "Glossy"
        }
    }
    /// Clearcoat sheen multiplier the scene shader applies (0 = dead flat, ~0.5 = wet product render).
    var sheen: Float {
        switch self {
        case .matte:  return 0.04
        case .satin:  return 0.16
        case .glossy: return 0.45
        }
    }
}
