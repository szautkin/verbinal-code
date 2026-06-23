import Foundation
import simd

/// The single source of truth for the plate rubber-band invariant: a plate's padded footprint (the
/// membership test) + the SSOT `margin`. Build-time rotation, the live-drag instance preview, and the
/// live-drag overlay preview all derive membership from THIS, so the `margin=3` literal exists once.
struct PlateFootprint {
    /// SSOT for the footprint pad — the slab gap + the channel anchors that fan out past the packed boxes.
    /// Previously duplicated at BoardScene's rotation pass + Renderer.beginPlatePreview, and locked by
    /// RenderSnapshotTests.testPlateDragFootprintMatchesBuild.
    static let margin: Float = 3
    let minX, maxX, minZ, maxZ: Float

    /// The build's plate `Rect` (from `plateBounds`) expanded by `margin` on every side.
    init(rect r: Rect, margin: Float = PlateFootprint.margin) {
        minX = r.x - margin; maxX = r.x + r.w + margin
        minZ = r.z - margin; maxZ = r.z + r.d + margin
    }
    init(minX: Float, maxX: Float, minZ: Float, maxZ: Float) {
        self.minX = minX; self.maxX = maxX; self.minZ = minZ; self.maxZ = maxZ
    }
    /// Membership by ORIGINAL XZ (matches the build: a glyph belongs to AT MOST one plate, decided once).
    func contains(_ x: Float, _ z: Float) -> Bool { x >= minX && x <= maxX && z >= minZ && z <= maxZ }
    /// The renderer's `previewBounds` tuple shape — keep the exact 4-field tuple the existing API exposes.
    var bounds: (minX: Float, maxX: Float, minZ: Float, maxZ: Float) { (minX, maxX, minZ, maxZ) }
}

/// Transform a world point by `m` (drops to SIMD3). The one definition (was BoardScene's private `xform`
/// + the inline closures in Renderer/BoardViewport).
@inline(__always) func plateRidePoint(_ m: simd_float4x4, _ p: SIMD3<Float>) -> SIMD3<Float> {
    let v = m * SIMD4<Float>(p, 1); return SIMD3<Float>(v.x, v.y, v.z)
}

/// Map ANY rideable collection through a footprint + transform. A point inside the footprint is moved;
/// one outside is left untouched (the build's "at most one plate" rule). New overlays add a call here, so
/// the invariant is STRUCTURAL: a fresh overlay rides plates by construction, not by remembering to copy
/// a membership test for a third time.
enum PlateRide {
    /// A line segment rides if EITHER endpoint is inside (matches the build's link pass + the live overlay).
    /// Single matrix for both endpoints — correct for the live drag (one active plate) and for the build's
    /// per-plate pass (plates are spatially separated, so a segment's two endpoints share one plate).
    static func segment(_ s: LineSeg, in foot: PlateFootprint, by m: simd_float4x4) -> LineSeg {
        let a = foot.contains(s.a.x, s.a.z) ? plateRidePoint(m, s.a) : s.a
        let b = foot.contains(s.b.x, s.b.z) ? plateRidePoint(m, s.b) : s.b
        return LineSeg(a: a, b: b, color: s.color)
    }
    /// A flat ground disc (glow) rides POSITION ONLY (the radius `w` is preserved).
    static func glow(_ g: PlateGlow, in foot: PlateFootprint, by m: simd_float4x4) -> PlateGlow {
        guard foot.contains(g.posRadius.x, g.posRadius.z) else { return g }
        let p = plateRidePoint(m, SIMD3<Float>(g.posRadius.x, g.posRadius.y, g.posRadius.z))
        return PlateGlow(posRadius: SIMD4<Float>(p.x, p.y, p.z, g.posRadius.w), color: g.color)
    }
    /// An instance model matrix rides RIGIDLY: `m * model`. The footprint test is on the model's
    /// translation column (the build/live both decide membership by the instance's world XZ).
    static func instanceModel(_ model: simd_float4x4, in foot: PlateFootprint, by m: simd_float4x4) -> simd_float4x4 {
        let t = model.columns.3
        return foot.contains(t.x, t.z) ? m * model : model
    }
}
