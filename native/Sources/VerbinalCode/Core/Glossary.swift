import simd

// Single source of truth for the look-defining constants the board renders from — the
// numbers that decision #14 (04-risks-and-spec-sharing.md §3) says must not be scattered
// across renderer/scene code. Backing this with `glossary/*.json` (so the future web
// renderer reads the same values) is the next step; centralizing here makes that mechanical.
// (Function-kind shape/hue mapping lives in FunctionGlyph.swift; APWA/MSL colors that live
// inside shader strings are not yet hoisted — tracked.)
enum Glossary {
    // Board + strata
    static let boardSize: Float = 24
    static let undergroundDepth: Float = 6      // y of the import-marker plane
    static let skyHeight: Float = 9             // y of the sky channel anchors

    // Function glyphs (surface)
    static let heightPerLOC: Float = 0.02
    static let minFuncHeight: Float = 0.2
    static let maxFuncHeight: Float = 5.0
    static let funcGap: Float = 0.16

    // File slabs (files with no functions)
    static let slabGap: Float = 0.12
    static let slabHeight: Float = 0.22

    // Underground imports
    static let importMarkerHeight: Float = 0.6
    static let importExternalColor = SIMD3<Float>(0.85, 0.50, 0.20)   // APWA orange
    static let importInternalColor = SIMD3<Float>(0.45, 0.52, 0.60)

    // Surface call-flow arcs
    static let flowColor = SIMD3<Float>(0.35, 0.75, 1.0)

    // Sky channels
    static func channelColor(_ ch: ExternalChannel) -> SIMD3<Float> {
        switch ch {
        case .userEvent: return SIMD3<Float>(0.86, 0.34, 0.34)
        case .network:   return SIMD3<Float>(0.30, 0.52, 0.82)
        case .storage:   return SIMD3<Float>(0.88, 0.62, 0.30)
        case .console:   return SIMD3<Float>(0.40, 0.74, 0.52)
        case .timer:     return SIMD3<Float>(0.64, 0.42, 0.82)
        }
    }

    static func skyAnchorPosition(_ ch: ExternalChannel) -> SIMD3<Float> {
        switch ch {
        case .userEvent: return SIMD3<Float>(-9, skyHeight, -3)
        case .network:   return SIMD3<Float>(-3, skyHeight, -9)
        case .storage:   return SIMD3<Float>(3, skyHeight, -9)
        case .console:   return SIMD3<Float>(9, skyHeight, -3)
        case .timer:     return SIMD3<Float>(8, skyHeight, 6)
        }
    }
}
