import simd

/// The "little developer" minifig — a deliberately stylized, boxy figure holding an open laptop, built
/// from flat-shaded cuboids and tagged per-vertex by body PART (0…7) so the vertex shader can animate
/// it (typing hands, head bob, sway, entrance/exit) with no skeletal rig.
///
/// Canonical convention: feet on the ground at y=0, facing **+Z** (toward the file it visits), head top
/// near y≈1.0. The instance matrix scales it down (~0.4u) and rotates it to face the file. Footprint
/// stays within x,z ∈ roughly [-0.18, 0.36] (the laptop reaches forward).
enum PersonMesh {

    // Body-part tags (mirror the comment in ShaderTypes.PersonVertex).
    private enum Part: Float { case head = 0, torso = 1, leftHand = 2, rightHand = 3, legs = 4, laptop = 5, screen = 6, glasses = 7 }

    private struct Builder {
        var vertices: [PersonVertex] = []
        var indices: [UInt16] = []

        /// One flat-shaded quad (a,b,c,d CCW from outside); the outward normal is derived from the
        /// winding, so a transformed/tilted box still gets correct world normals.
        mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ part: Part) {
            let n = simd_normalize(simd_cross(b - a, c - a))
            let base = UInt16(vertices.count)
            for p in [a, b, c, d] { vertices.append(PersonVertex(position: p, normal: n, part: part.rawValue)) }
            indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
        }

        /// A cuboid spanning local `mn…mx`, placed by an orthonormal frame (`bx,by,bz` + `origin`).
        /// Default frame = world axes (axis-aligned box). Six faces, each one flat-shaded `part`.
        mutating func box(_ mn: SIMD3<Float>, _ mx: SIMD3<Float>, _ part: Part,
                          origin: SIMD3<Float> = .zero,
                          bx: SIMD3<Float> = SIMD3(1, 0, 0),
                          by: SIMD3<Float> = SIMD3(0, 1, 0),
                          bz: SIMD3<Float> = SIMD3(0, 0, 1)) {
            func w(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { origin + bx * x + by * y + bz * z }
            let c0 = w(mn.x, mn.y, mn.z), c1 = w(mx.x, mn.y, mn.z), c2 = w(mx.x, mn.y, mx.z), c3 = w(mn.x, mn.y, mx.z)
            let c4 = w(mn.x, mx.y, mn.z), c5 = w(mx.x, mx.y, mn.z), c6 = w(mx.x, mx.y, mx.z), c7 = w(mn.x, mx.y, mx.z)
            quad(c0, c1, c2, c3, part)   // −y
            quad(c4, c7, c6, c5, part)   // +y
            quad(c0, c4, c5, c1, part)   // −z
            quad(c3, c2, c6, c7, part)   // +z
            quad(c0, c3, c7, c4, part)   // −x
            quad(c1, c5, c6, c2, part)   // +x
        }
    }

    static func make() -> (vertices: [PersonVertex], indices: [UInt16]) {
        var b = Builder()

        // Legs (two stubby boxes) and a hoodie torso a touch wider at the shoulders.
        b.box(SIMD3(-0.15, 0.0, -0.07), SIMD3(-0.02, 0.34, 0.07), .legs)
        b.box(SIMD3( 0.02, 0.0, -0.07), SIMD3( 0.15, 0.34, 0.07), .legs)
        b.box(SIMD3(-0.18, 0.34, -0.11), SIMD3(0.18, 0.70, 0.11), .torso)

        // Big-ish head (charm) + a slim dark "glasses" band proud of the face (inset, eye height).
        b.box(SIMD3(-0.13, 0.70, -0.12), SIMD3(0.13, 0.98, 0.12), .head)
        b.box(SIMD3(-0.105, 0.850, 0.118), SIMD3(0.105, 0.876, 0.142), .glasses)

        // Forearms/hands reaching forward onto the keyboard (these tap when typing).
        b.box(SIMD3(-0.17, 0.50, 0.12), SIMD3(-0.05, 0.56, 0.30), .leftHand)
        b.box(SIMD3( 0.05, 0.50, 0.12), SIMD3( 0.17, 0.56, 0.30), .rightHand)

        // Laptop: a thin keyboard slab held in front, and a screen tilted up toward the dev's face.
        b.box(SIMD3(-0.16, 0.47, 0.10), SIMD3(0.16, 0.50, 0.34), .laptop)
        // Screen frame: hinged at the base's far edge, leaning back toward the dev (−z). bz points at the
        // dev so the cz=max face (the glowing screen) faces them; the slab sits just behind it.
        let up = simd_normalize(SIMD3<Float>(0, 0.20, -0.05))      // up-the-screen, leaning toward dev
        let front = simd_normalize(SIMD3<Float>(0, -0.05, -0.20))  // toward the dev (⟂ up, ⟂ x)
        b.box(SIMD3(-0.145, 0.0, -0.02), SIMD3(0.145, 0.17, 0.0), .screen,
              origin: SIMD3(0, 0.50, 0.34), bx: SIMD3(1, 0, 0), by: up, bz: front)

        return (b.vertices, b.indices)
    }

    /// Local-space bounds of the rest-pose mesh (for tests / fitting). Feet at y=0; laptop reaches +z.
    static let bounds = (min: SIMD3<Float>(-0.18, 0.0, -0.12), max: SIMD3<Float>(0.18, 0.98, 0.34))
}
