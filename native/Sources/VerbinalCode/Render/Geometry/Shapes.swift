import simd

/// Procedural mesh generators for instanced shape glyphs.
///
/// All meshes follow the UNIT convention so the renderer can scale per instance:
/// - footprint within x,z ∈ [-0.5, 0.5]
/// - height y ∈ [0, 1] (sits on the ground plane, grows upward)
/// - outward-facing normals (back-face culling is OFF, but normals must be
///   correct for shading)
/// Indices are `UInt16` triangles. Vertex counts here stay well within range.
enum ShapeMesh {

    // MARK: - Builder helpers

    /// Mutable accumulator for vertices + indices with small geometry helpers.
    private struct MeshBuilder {
        var vertices: [GPUVertex] = []
        var indices: [UInt16] = []

        /// Append a single vertex and return its index.
        @discardableResult
        mutating func add(_ position: SIMD3<Float>, _ normal: SIMD3<Float>) -> UInt16 {
            let index = UInt16(vertices.count)
            vertices.append(GPUVertex(position: position, normal: normal))
            return index
        }

        /// Append one triangle by existing vertex indices.
        mutating func triangle(_ a: UInt16, _ b: UInt16, _ c: UInt16) {
            indices.append(a)
            indices.append(b)
            indices.append(c)
        }

        /// Append a quad (a,b,c,d wound consistently) as two triangles.
        mutating func quad(_ a: UInt16, _ b: UInt16, _ c: UInt16, _ d: UInt16) {
            triangle(a, b, c)
            triangle(a, c, d)
        }

        /// Append a ring of `segments + 1` vertices around the y axis at the
        /// given height. The first and last vertices coincide (seam duplicated)
        /// so each gets its own correct radial normal. The provided closure maps
        /// a unit direction (cos, 0, sin) to its outward normal, allowing slanted
        /// sides (e.g. a frustum) to differ from the position direction.
        ///
        /// - Returns: the index of the first vertex in the ring. Vertex `i`
        ///   (0...segments) lives at `firstIndex + i`.
        mutating func addRing(y: Float,
                              radius: Float,
                              segments: Int,
                              normalFor: (_ dir: SIMD3<Float>) -> SIMD3<Float>) -> UInt16 {
            let first = UInt16(vertices.count)
            for i in 0...segments {
                let theta = 2 * Float.pi * Float(i) / Float(segments)
                let dir = SIMD3<Float>(cos(theta), 0, sin(theta))
                let position = SIMD3<Float>(dir.x * radius, y, dir.z * radius)
                add(position, normalFor(dir))
            }
            return first
        }

        /// Stitch two rings of equal segment count into a side wall. `lower` and
        /// `upper` are the first-vertex indices of two rings produced by
        /// `addRing`. Winding is outward-facing (CCW seen from outside).
        mutating func stitchRings(lower: UInt16, upper: UInt16, segments: Int) {
            for i in 0..<segments {
                let l0 = lower + UInt16(i)
                let l1 = lower + UInt16(i + 1)
                let u0 = upper + UInt16(i)
                let u1 = upper + UInt16(i + 1)
                // Outward quad: lower seam -> upper.
                quad(l0, l1, u1, u0)
            }
        }

        /// Build a triangle-fan cap from a center vertex and a previously added
        /// ring. `flip` reverses winding so the visible face matches the cap's
        /// outward normal (top caps face +Y, bottom caps face -Y).
        mutating func addCap(centerY: Float,
                             ringRadius: Float,
                             ringFirst: UInt16,
                             segments: Int,
                             normal: SIMD3<Float>,
                             flip: Bool) {
            let center = add(SIMD3<Float>(0, centerY, 0), normal)
            // A cap needs its own ring vertices carrying the flat cap normal,
            // distinct from the side ring's radial/slanted normals.
            let capFirst = addRing(y: centerY, radius: ringRadius, segments: segments) { _ in normal }
            for i in 0..<segments {
                let a = capFirst + UInt16(i)
                let b = capFirst + UInt16(i + 1)
                if flip {
                    triangle(center, b, a)
                } else {
                    triangle(center, a, b)
                }
            }
        }
    }

    /// Normalize with a safe fallback for degenerate (zero-length) inputs.
    private static func safeNormalize(_ v: SIMD3<Float>) -> SIMD3<Float> {
        let len = simd_length(v)
        return len > 1e-6 ? v / len : SIMD3<Float>(0, 1, 0)
    }

    // MARK: - cappedPrism (event handler glyph)

    /// A square box body (y ∈ [0, 0.78]) topped by a 4-sided pyramidal cap that
    /// rises from the square at y = 0.78 to an apex at (0, 1, 0). Box faces use
    /// per-face normals; the four cap faces get correct outward normals.
    static func cappedPrism() -> (vertices: [GPUVertex], indices: [UInt16]) {
        var b = MeshBuilder()

        let bodyTop: Float = 0.78
        let h: Float = 0.5 // half-extent of the footprint

        // --- Box body: 6 faces, each with 4 unique vertices for flat normals.
        // Corner positions parameterized by sign so faces are easy to read.
        func boxFace(normal: SIMD3<Float>, corners: [SIMD3<Float>]) {
            let i0 = b.add(corners[0], normal)
            let i1 = b.add(corners[1], normal)
            let i2 = b.add(corners[2], normal)
            let i3 = b.add(corners[3], normal)
            b.quad(i0, i1, i2, i3)
        }

        let y0: Float = 0
        let y1: Float = bodyTop

        // +X face
        boxFace(normal: SIMD3<Float>(1, 0, 0), corners: [
            SIMD3<Float>( h, y0,  h), SIMD3<Float>( h, y0, -h),
            SIMD3<Float>( h, y1, -h), SIMD3<Float>( h, y1,  h),
        ])
        // -X face
        boxFace(normal: SIMD3<Float>(-1, 0, 0), corners: [
            SIMD3<Float>(-h, y0, -h), SIMD3<Float>(-h, y0,  h),
            SIMD3<Float>(-h, y1,  h), SIMD3<Float>(-h, y1, -h),
        ])
        // +Z face
        boxFace(normal: SIMD3<Float>(0, 0, 1), corners: [
            SIMD3<Float>(-h, y0,  h), SIMD3<Float>( h, y0,  h),
            SIMD3<Float>( h, y1,  h), SIMD3<Float>(-h, y1,  h),
        ])
        // -Z face
        boxFace(normal: SIMD3<Float>(0, 0, -1), corners: [
            SIMD3<Float>( h, y0, -h), SIMD3<Float>(-h, y0, -h),
            SIMD3<Float>(-h, y1, -h), SIMD3<Float>( h, y1, -h),
        ])
        // -Y face (bottom)
        boxFace(normal: SIMD3<Float>(0, -1, 0), corners: [
            SIMD3<Float>(-h, y0, -h), SIMD3<Float>( h, y0, -h),
            SIMD3<Float>( h, y0,  h), SIMD3<Float>(-h, y0,  h),
        ])
        // +Y face would be hidden under the cap base; the cap covers this
        // opening, so no top quad is emitted for the body.

        // --- Pyramidal cap: 4 triangular faces from the square at y=bodyTop to
        // the apex. Each face gets a flat outward normal computed from its edge
        // and the slope to the apex.
        let apex = SIMD3<Float>(0, 1, 0)
        let base: [SIMD3<Float>] = [
            SIMD3<Float>( h, bodyTop,  h), // 0: +X +Z
            SIMD3<Float>( h, bodyTop, -h), // 1: +X -Z
            SIMD3<Float>(-h, bodyTop, -h), // 2: -X -Z
            SIMD3<Float>(-h, bodyTop,  h), // 3: -X +Z
        ]

        // Each side face uses two adjacent base corners + apex, wound CCW when
        // viewed from outside so the cross product yields an outward normal.
        func capFace(_ p0: SIMD3<Float>, _ p1: SIMD3<Float>) {
            let normal = safeNormalize(simd_cross(p1 - p0, apex - p0))
            let i0 = b.add(p0, normal)
            let i1 = b.add(p1, normal)
            let i2 = b.add(apex, normal)
            b.triangle(i0, i1, i2)
        }

        capFace(base[1], base[0]) // +X face
        capFace(base[0], base[3]) // +Z face
        capFace(base[3], base[2]) // -X face
        capFace(base[2], base[1]) // -Z face

        return (b.vertices, b.indices)
    }

    // MARK: - cylinder

    /// Radius 0.5, y ∈ [0, 1]. Smooth radial side normals plus flat top (+Y) and
    /// bottom (-Y) triangle-fan caps.
    static func cylinder(segments: Int = 24) -> (vertices: [GPUVertex], indices: [UInt16]) {
        var b = MeshBuilder()
        let r: Float = 0.5

        // Side: radial normals = (cos, 0, sin).
        let bottom = b.addRing(y: 0, radius: r, segments: segments) { $0 }
        let top = b.addRing(y: 1, radius: r, segments: segments) { $0 }
        b.stitchRings(lower: bottom, upper: top, segments: segments)

        // Caps with their own flat normals.
        b.addCap(centerY: 1, ringRadius: r, ringFirst: top, segments: segments,
                 normal: SIMD3<Float>(0, 1, 0), flip: false)
        b.addCap(centerY: 0, ringRadius: r, ringFirst: bottom, segments: segments,
                 normal: SIMD3<Float>(0, -1, 0), flip: true)

        return (b.vertices, b.indices)
    }

    // MARK: - frustum

    /// Truncated cone: bottom radius 0.5 at y=0, top radius 0.28 at y=1. Side
    /// normals are perpendicular to the slanted wall (outward and slightly up),
    /// derived from the slope. Flat top (+Y) and bottom (-Y) caps.
    static func frustum(segments: Int = 24) -> (vertices: [GPUVertex], indices: [UInt16]) {
        var b = MeshBuilder()
        let rBottom: Float = 0.5
        let rTop: Float = 0.28
        let height: Float = 1

        // The slanted side's outward normal has a constant upward component.
        // For a profile from (rBottom, 0) to (rTop, height), the surface tangent
        // in the radial-vertical plane is (rTop - rBottom, height); rotating it
        // outward gives a normal with radial component `height` and vertical
        // component `(rBottom - rTop)`. Normalize the 2D slope, then apply the
        // radial part along each direction.
        let slope = simd_normalize(SIMD2<Float>(height, rBottom - rTop))
        let radialN = slope.x      // outward (radial) weight
        let upN = slope.y          // +Y weight

        let sideNormal: (SIMD3<Float>) -> SIMD3<Float> = { dir in
            // dir is unit (cos, 0, sin); combine radial and vertical parts.
            SIMD3<Float>(dir.x * radialN, upN, dir.z * radialN)
        }

        let bottom = b.addRing(y: 0, radius: rBottom, segments: segments, normalFor: sideNormal)
        let top = b.addRing(y: height, radius: rTop, segments: segments, normalFor: sideNormal)
        b.stitchRings(lower: bottom, upper: top, segments: segments)

        // Flat caps.
        b.addCap(centerY: height, ringRadius: rTop, ringFirst: top, segments: segments,
                 normal: SIMD3<Float>(0, 1, 0), flip: false)
        b.addCap(centerY: 0, ringRadius: rBottom, ringFirst: bottom, segments: segments,
                 normal: SIMD3<Float>(0, -1, 0), flip: true)

        return (b.vertices, b.indices)
    }

    // MARK: - capsule (entry-point landmark)

    /// A slender vertical pill spanning exactly y ∈ [0, 1] with radius 0.28:
    /// a bottom hemisphere centered at (0, r, 0), a cylindrical middle for
    /// y ∈ [r, 1-r], and a top hemisphere centered at (0, 1-r, 0). Hemisphere
    /// normals are the normalized vector from the hemisphere center to the point.
    static func capsule(segments: Int = 16) -> (vertices: [GPUVertex], indices: [UInt16]) {
        var b = MeshBuilder()
        let r: Float = 0.28
        let rings = 6 // latitudinal rings per hemisphere

        let bottomCenter = SIMD3<Float>(0, r, 0)
        let topCenter = SIMD3<Float>(0, 1 - r, 0)

        // --- Bottom hemisphere: from south pole (phi = -90°) up to equator (0°).
        // We collect ring-start indices to stitch sequential rings.
        var bottomRingStarts: [UInt16] = []
        for j in 0...rings {
            // phi goes from -pi/2 (pole) to 0 (equator).
            let phi = -Float.pi / 2 + (Float.pi / 2) * Float(j) / Float(rings)
            let ringRadius = r * cos(phi)
            let y = bottomCenter.y + r * sin(phi)
            let start = b.addRing(y: y, radius: ringRadius, segments: segments) { dir in
                // Surface point relative to hemisphere center, normalized.
                let p = SIMD3<Float>(dir.x * ringRadius, y, dir.z * ringRadius)
                return safeNormalize(p - bottomCenter)
            }
            bottomRingStarts.append(start)
        }
        for j in 0..<rings {
            b.stitchRings(lower: bottomRingStarts[j], upper: bottomRingStarts[j + 1], segments: segments)
        }

        // --- Cylindrical middle: y ∈ [r, 1-r] with smooth radial normals.
        let midBottom = b.addRing(y: r, radius: r, segments: segments) { $0 }
        let midTop = b.addRing(y: 1 - r, radius: r, segments: segments) { $0 }
        b.stitchRings(lower: midBottom, upper: midTop, segments: segments)

        // --- Top hemisphere: from equator (0°) up to north pole (+90°).
        var topRingStarts: [UInt16] = []
        for j in 0...rings {
            let phi = (Float.pi / 2) * Float(j) / Float(rings)
            let ringRadius = r * cos(phi)
            let y = topCenter.y + r * sin(phi)
            let start = b.addRing(y: y, radius: ringRadius, segments: segments) { dir in
                let p = SIMD3<Float>(dir.x * ringRadius, y, dir.z * ringRadius)
                return safeNormalize(p - topCenter)
            }
            topRingStarts.append(start)
        }
        for j in 0..<rings {
            b.stitchRings(lower: topRingStarts[j], upper: topRingStarts[j + 1], segments: segments)
        }

        return (b.vertices, b.indices)
    }
}
