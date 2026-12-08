import simd

// Unit prism: x,z in [-0.5, 0.5], y in [0, 1] — sits on the ground plane and grows upward.
// CHAMFERED: each edge/corner is cut inward by `chamfer` and given its own flat-shaded bevel facet,
// so edges catch a specular streak (the anti-"plastic" cue). Face centers still reach the full unit
// extent, so the footprint/height convention is unchanged. All passes cull .none, so triangle
// winding is irrelevant here — only outward-pointing normals matter.
enum BoxMesh {
    /// Edge chamfer as a fraction of the unit box (proportional to each instance's scale).
    static let chamfer: Float = 0.06

    static func make() -> (vertices: [GPUVertex], indices: [UInt16]) {
        let c = chamfer
        let xi = 0.5 - c          // inset face half-extent on x/z
        let yt = 1 - c            // top-face bevel y
        let yb = c                // bottom-face bevel y

        var verts: [GPUVertex] = []
        var indices: [UInt16] = []
        func add(_ n: SIMD3<Float>, _ ps: [SIMD3<Float>]) {
            let base = UInt16(verts.count)
            let nn = simd_normalize(n)
            for p in ps { verts.append(GPUVertex(position: p, normal: nn)) }
            if ps.count == 4 { indices += [base, base + 1, base + 2, base, base + 2, base + 3] }
            else { indices += [base, base + 1, base + 2] }
        }

        // 6 inset face quads.
        add(SIMD3(0, 1, 0),  [SIMD3(-xi, 1, -xi), SIMD3(xi, 1, -xi), SIMD3(xi, 1, xi), SIMD3(-xi, 1, xi)])      // top
        add(SIMD3(0, -1, 0), [SIMD3(-xi, 0, -xi), SIMD3(xi, 0, -xi), SIMD3(xi, 0, xi), SIMD3(-xi, 0, xi)])      // bottom
        add(SIMD3(0, 0, 1),  [SIMD3(-xi, yb, 0.5), SIMD3(xi, yb, 0.5), SIMD3(xi, yt, 0.5), SIMD3(-xi, yt, 0.5)]) // +z
        add(SIMD3(0, 0, -1), [SIMD3(-xi, yb, -0.5), SIMD3(xi, yb, -0.5), SIMD3(xi, yt, -0.5), SIMD3(-xi, yt, -0.5)]) // -z
        add(SIMD3(1, 0, 0),  [SIMD3(0.5, yb, -xi), SIMD3(0.5, yb, xi), SIMD3(0.5, yt, xi), SIMD3(0.5, yt, -xi)])  // +x
        add(SIMD3(-1, 0, 0), [SIMD3(-0.5, yb, -xi), SIMD3(-0.5, yb, xi), SIMD3(-0.5, yt, xi), SIMD3(-0.5, yt, -xi)]) // -x

        // 12 edge bevels (normal = sum of the two adjacent face normals).
        add(SIMD3(0, 1, 1),  [SIMD3(-xi, 1, xi), SIMD3(xi, 1, xi), SIMD3(xi, yt, 0.5), SIMD3(-xi, yt, 0.5)])     // top +z
        add(SIMD3(0, 1, -1), [SIMD3(-xi, 1, -xi), SIMD3(xi, 1, -xi), SIMD3(xi, yt, -0.5), SIMD3(-xi, yt, -0.5)]) // top -z
        add(SIMD3(1, 1, 0),  [SIMD3(xi, 1, -xi), SIMD3(xi, 1, xi), SIMD3(0.5, yt, xi), SIMD3(0.5, yt, -xi)])     // top +x
        add(SIMD3(-1, 1, 0), [SIMD3(-xi, 1, -xi), SIMD3(-xi, 1, xi), SIMD3(-0.5, yt, xi), SIMD3(-0.5, yt, -xi)]) // top -x
        add(SIMD3(0, -1, 1), [SIMD3(-xi, 0, xi), SIMD3(xi, 0, xi), SIMD3(xi, yb, 0.5), SIMD3(-xi, yb, 0.5)])     // bot +z
        add(SIMD3(0, -1, -1),[SIMD3(-xi, 0, -xi), SIMD3(xi, 0, -xi), SIMD3(xi, yb, -0.5), SIMD3(-xi, yb, -0.5)]) // bot -z
        add(SIMD3(1, -1, 0), [SIMD3(xi, 0, -xi), SIMD3(xi, 0, xi), SIMD3(0.5, yb, xi), SIMD3(0.5, yb, -xi)])     // bot +x
        add(SIMD3(-1, -1, 0),[SIMD3(-xi, 0, -xi), SIMD3(-xi, 0, xi), SIMD3(-0.5, yb, xi), SIMD3(-0.5, yb, -xi)]) // bot -x
        add(SIMD3(1, 0, 1),  [SIMD3(0.5, yb, xi), SIMD3(0.5, yt, xi), SIMD3(xi, yt, 0.5), SIMD3(xi, yb, 0.5)])   // +x +z
        add(SIMD3(1, 0, -1), [SIMD3(0.5, yb, -xi), SIMD3(0.5, yt, -xi), SIMD3(xi, yt, -0.5), SIMD3(xi, yb, -0.5)]) // +x -z
        add(SIMD3(-1, 0, 1), [SIMD3(-0.5, yb, xi), SIMD3(-0.5, yt, xi), SIMD3(-xi, yt, 0.5), SIMD3(-xi, yb, 0.5)]) // -x +z
        add(SIMD3(-1, 0, -1),[SIMD3(-0.5, yb, -xi), SIMD3(-0.5, yt, -xi), SIMD3(-xi, yt, -0.5), SIMD3(-xi, yb, -0.5)]) // -x -z

        // 8 corner facets (normal = sum of the three meeting faces).
        for sx in [Float(-1), 1] {
            for sz in [Float(-1), 1] {
                for top in [false, true] {
                    let yFace: Float = top ? 1 : 0
                    let yIn: Float = top ? yt : yb
                    let tp = SIMD3<Float>(sx * xi, yFace, sz * xi)
                    let zp = SIMD3<Float>(sx * xi, yIn, sz * 0.5)
                    let xp = SIMD3<Float>(sx * 0.5, yIn, sz * xi)
                    add(SIMD3(sx, top ? 1 : -1, sz), [tp, zp, xp])
                }
            }
        }
        return (verts, indices)
    }

    /// The far level of detail: the same unit box with sharp edges — 12 triangles instead of 44. Past a dozen pixels
    /// on screen the chamfer is under a pixel wide, so a distant building loses nothing and costs a quarter.
    static func makePlain() -> (vertices: [GPUVertex], indices: [UInt16]) {
        var verts: [GPUVertex] = []
        var indices: [UInt16] = []
        // Every face wound counter-clockwise seen from OUTSIDE (its cross product points along its normal), so the
        // far lists can cull back faces: a closed box never needs them, and shading them first only to overdraw them
        // was the far city's biggest waste.
        func quad(_ n: SIMD3<Float>, _ ps: [SIMD3<Float>]) {
            let base = UInt16(verts.count)
            for p in ps { verts.append(GPUVertex(position: p, normal: n)) }
            let outward = simd_dot(simd_cross(ps[1] - ps[0], ps[2] - ps[0]), n) > 0
            indices += outward ? [base, base + 1, base + 2, base, base + 2, base + 3]
                               : [base, base + 2, base + 1, base, base + 3, base + 2]
        }
        let h: Float = 0.5
        quad(SIMD3(0, 1, 0),  [SIMD3(-h, 1, -h), SIMD3(h, 1, -h), SIMD3(h, 1, h), SIMD3(-h, 1, h)])
        quad(SIMD3(0, -1, 0), [SIMD3(-h, 0, -h), SIMD3(h, 0, -h), SIMD3(h, 0, h), SIMD3(-h, 0, h)])
        quad(SIMD3(0, 0, 1),  [SIMD3(-h, 0, h), SIMD3(h, 0, h), SIMD3(h, 1, h), SIMD3(-h, 1, h)])
        quad(SIMD3(0, 0, -1), [SIMD3(-h, 0, -h), SIMD3(h, 0, -h), SIMD3(h, 1, -h), SIMD3(-h, 1, -h)])
        quad(SIMD3(1, 0, 0),  [SIMD3(h, 0, -h), SIMD3(h, 0, h), SIMD3(h, 1, h), SIMD3(h, 1, -h)])
        quad(SIMD3(-1, 0, 0), [SIMD3(-h, 0, -h), SIMD3(-h, 0, h), SIMD3(-h, 1, h), SIMD3(-h, 1, -h)])
        return (verts, indices)
    }
}
