import simd

/// User-facing CodeWorld appearance: the BACKGROUND environment (sky gradient + hemispheric ambient + fog)
/// and the MATERIAL finish (how glossy the surfaces are). Both are user-settable (View menu + MCP) and
/// persisted. The renderer reads these into `GPUUniforms` each frame — backgrounds bake into the sky/fog/
/// ambient values, the finish into `appearance.x` (clearcoat sheen).

/// The full set of renderer-bound look settings, pushed to the renderer as ONE value (instead of mirroring
/// each field by hand in `applyScene`). The defaults here are the single source of truth.
struct Appearance: Equatable {
    var background: BackgroundStyle = .studio
    var material: MaterialFinish = .matte
    var lightMode: LightMode = .headlight
    var keyIntensity: Float = 3.4
    var ambientLevel: Float = 1.0
    var glowLevel: Float = 0.5
    var keyAzimuthDeg: Float = 215
    var keyElevationDeg: Float = 42
}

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

/// Where the scene's key light comes from. `headlight` rides the camera (a light over the viewer's
/// shoulder, shining from the screen into the models) so the face you're looking at is ALWAYS lit — the
/// natural model for an inspection tool, and it cures the "the lit side rotated away and now it's dark"
/// problem of a fixed light. `studio` is a fixed, raking world key (dramatic, cinematic). `flat` turns the
/// directional light OFF — pure, even, bright ambient so everything is uniformly visible with no shadows.
enum LightMode: String, CaseIterable, Codable, Sendable {
    case headlight, studio, flat
    var label: String {
        switch self {
        case .headlight: return "Headlight (follows camera)"
        case .studio:    return "Studio (fixed key)"
        case .flat:      return "Flat (no shadows)"
        }
    }
    var short: String {   // segmented-control label (must stay narrow)
        switch self { case .headlight: return "Headlight"; case .studio: return "Studio"; case .flat: return "Flat" }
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
