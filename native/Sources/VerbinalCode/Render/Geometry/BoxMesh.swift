import simd

// Unit prism: x,z in [-0.5, 0.5], y in [0, 1] — sits on the ground plane and grows
// upward, so per-instance Y-scale = height (height = LOC at N2). Per-face normals.
enum BoxMesh {
    static func make() -> (vertices: [GPUVertex], indices: [UInt16]) {
        func face(_ n: SIMD3<Float>,
                  _ a: SIMD3<Float>, _ b: SIMD3<Float>,
                  _ c: SIMD3<Float>, _ d: SIMD3<Float>) -> [GPUVertex] {
            [GPUVertex(position: a, normal: n),
             GPUVertex(position: b, normal: n),
             GPUVertex(position: c, normal: n),
             GPUVertex(position: d, normal: n)]
        }
        let h: Float = 0.5
        let p000 = SIMD3<Float>(-h, 0, -h), p100 = SIMD3<Float>( h, 0, -h)
        let p101 = SIMD3<Float>( h, 0,  h), p001 = SIMD3<Float>(-h, 0,  h)
        let p010 = SIMD3<Float>(-h, 1, -h), p110 = SIMD3<Float>( h, 1, -h)
        let p111 = SIMD3<Float>( h, 1,  h), p011 = SIMD3<Float>(-h, 1,  h)

        var verts: [GPUVertex] = []
        verts += face(SIMD3(0, 1, 0),  p011, p111, p110, p010)  // top
        verts += face(SIMD3(0, -1, 0), p000, p100, p101, p001)  // bottom
        verts += face(SIMD3(0, 0, 1),  p001, p101, p111, p011)  // +Z
        verts += face(SIMD3(0, 0, -1), p100, p000, p010, p110)  // -Z
        verts += face(SIMD3(1, 0, 0),  p101, p100, p110, p111)  // +X
        verts += face(SIMD3(-1, 0, 0), p000, p001, p011, p010)  // -X

        var indices: [UInt16] = []
        for f in 0..<6 {
            let o = UInt16(f * 4)
            indices += [o, o + 1, o + 2, o, o + 2, o + 3]
        }
        return (verts, indices)
    }
}
