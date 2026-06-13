import simd

// CPU ray-pick for click selection (hover-at-scale uses GPU color-ID later, per
// native/02-metal-renderer.md §6). Click is rare, so a ray vs AABB sweep is plenty.

func unproject(_ ndc: SIMD3<Float>, _ invViewProj: simd_float4x4) -> SIMD3<Float> {
    let p = invViewProj * SIMD4<Float>(ndc.x, ndc.y, ndc.z, 1)
    return SIMD3<Float>(p.x, p.y, p.z) / p.w
}

// Slab test. Returns the nearest non-negative hit distance, or nil.
func rayAABB(origin o: SIMD3<Float>, dir d: SIMD3<Float>,
            mn: SIMD3<Float>, mx: SIMD3<Float>) -> Float? {
    var t0: Float = -.greatestFiniteMagnitude
    var t1: Float = .greatestFiniteMagnitude
    for i in 0..<3 {
        let di = d[i]
        if abs(di) < 1e-7 {
            if o[i] < mn[i] || o[i] > mx[i] { return nil }   // parallel & outside
        } else {
            let inv = 1 / di
            var ta = (mn[i] - o[i]) * inv
            var tb = (mx[i] - o[i]) * inv
            if ta > tb { swap(&ta, &tb) }
            t0 = max(t0, ta)
            t1 = min(t1, tb)
            if t0 > t1 { return nil }
        }
    }
    return t0 >= 0 ? t0 : (t1 >= 0 ? t1 : nil)
}
