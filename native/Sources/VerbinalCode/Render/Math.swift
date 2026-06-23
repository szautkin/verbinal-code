import simd

// Right-handed matrix helpers with Metal's clip space (depth 0...1, y up).

func translationMatrix(_ t: SIMD3<Float>) -> simd_float4x4 {
    var m = matrix_identity_float4x4
    m.columns.3 = SIMD4<Float>(t.x, t.y, t.z, 1)
    return m
}

func scaleMatrix(_ s: SIMD3<Float>) -> simd_float4x4 {
    simd_float4x4(diagonal: SIMD4<Float>(s.x, s.y, s.z, 1))
}

/// Column-major rotation about the vertical (Y) axis. One SSOT — the build's plate-rotation pass and the
/// live-drag preview MUST agree, so they share this rather than hand-copying the same matrix.
func rotationYMatrix(_ theta: Float) -> simd_float4x4 {
    let c = cos(theta), s = sin(theta)
    return simd_float4x4(SIMD4<Float>(c, 0, -s, 0), SIMD4<Float>(0, 1, 0, 0),
                         SIMD4<Float>(s, 0,  c, 0), SIMD4<Float>(0, 0, 0, 1))
}

/// The live plate transform: rotate by `theta` about the vertical axis through `center`, then translate by
/// (dx,0,dz). Shared by the live-drag instance/link preview so move + spin compose into one matrix.
func plateTransform(dx: Float, dz: Float, theta: Float, center: SIMD3<Float>) -> simd_float4x4 {
    return translationMatrix(SIMD3<Float>(dx, 0, dz)) * translationMatrix(center) * rotationYMatrix(theta) * translationMatrix(-center)
}

func lookAtRH(eye: SIMD3<Float>, center: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
    let z = simd_normalize(eye - center)        // forward points from center to eye
    let x = simd_normalize(simd_cross(up, z))
    let y = simd_cross(z, x)
    return simd_float4x4(columns: (
        SIMD4<Float>(x.x, y.x, z.x, 0),
        SIMD4<Float>(x.y, y.y, z.y, 0),
        SIMD4<Float>(x.z, y.z, z.z, 0),
        SIMD4<Float>(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)
    ))
}

func perspectiveRH(fovyRadians fovy: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
    let ys = 1 / tan(fovy * 0.5)
    let xs = ys / aspect
    let zs = far / (near - far)
    return simd_float4x4(columns: (
        SIMD4<Float>(xs, 0, 0, 0),
        SIMD4<Float>(0, ys, 0, 0),
        SIMD4<Float>(0, 0, zs, -1),
        SIMD4<Float>(0, 0, zs * near, 0)
    ))
}

func orthographicRH(left l: Float, right r: Float, bottom b: Float, top t: Float, near n: Float, far f: Float) -> simd_float4x4 {
    simd_float4x4(columns: (
        SIMD4<Float>(2 / (r - l), 0, 0, 0),
        SIMD4<Float>(0, 2 / (t - b), 0, 0),
        SIMD4<Float>(0, 0, 1 / (n - f), 0),
        SIMD4<Float>(-(r + l) / (r - l), -(t + b) / (t - b), n / (n - f), 1)
    ))
}
