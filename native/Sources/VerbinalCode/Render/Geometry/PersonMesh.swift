import simd

/// The "little developer" minifig — a deliberately stylized, boxy figure holding an open laptop, built
/// from flat-shaded cuboids and tagged per-vertex by body PART (0…7) so the vertex shader can animate
/// it (typing hands, head bob, sway, entrance/exit) with no skeletal rig.
///
/// Canonical convention: feet on the ground at y=0, facing **+Z** (toward the file it visits), head top
/// near y≈1.0. The instance matrix scales it to ~1.7u and rotates it to face the file. Footprint
/// stays within x,z ∈ roughly [-0.18, 0.36] (the laptop reaches forward).
enum PersonMesh {

    // Body-part tags (mirror the comment in ShaderTypes.PersonVertex).
    private enum Part: Float {
        case head = 0, torso = 1, leftHand = 2, rightHand = 3, legs = 4, laptop = 5, screen = 6, glasses = 7
        case pointer = 8, cap = 9, pointerTip = 10   // the architect (Blueprint layer) — appended, the rest keep their tags
    }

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

    /// The ARCHITECT — the Blueprint layer's devnion: the same body, no laptop; a hard-hat cap, the left arm at the side
    /// and the right arm raised forward holding a long pointer stick with a glowing tip (it points at the part it stands
    /// by; the shader taps it). Same conventions: feet at y=0, facing +Z.
    static func makePresenter() -> (vertices: [PersonVertex], indices: [UInt16]) {
        var b = Builder()
        b.box(SIMD3(-0.15, 0.0, -0.07), SIMD3(-0.02, 0.34, 0.07), .legs)
        b.box(SIMD3( 0.02, 0.0, -0.07), SIMD3( 0.15, 0.34, 0.07), .legs)
        b.box(SIMD3(-0.18, 0.34, -0.11), SIMD3(0.18, 0.70, 0.11), .torso)
        b.box(SIMD3(-0.13, 0.70, -0.12), SIMD3(0.13, 0.98, 0.12), .head)
        b.box(SIMD3(-0.105, 0.850, 0.118), SIMD3(0.105, 0.876, 0.142), .glasses)
        // Hard-hat cap: a crown over the head and a brim out front.
        b.box(SIMD3(-0.14, 0.96, -0.13), SIMD3(0.14, 1.06, 0.13), .cap)
        b.box(SIMD3(-0.15, 0.955, -0.02), SIMD3(0.15, 0.985, 0.21), .cap)
        // Left arm hanging at the side.
        b.box(SIMD3(-0.25, 0.40, -0.05), SIMD3(-0.18, 0.67, 0.05), .leftHand)
        // Right arm raised forward from the shoulder, the stick held out further and higher, its tip glowing.
        let shoulder = Self.presenterShoulder
        // Out to the side as well as forward and up, so the stick never crosses the face: it points past the figure.
        func frame(_ dir: SIMD3<Float>) -> (x: SIMD3<Float>, y: SIMD3<Float>, z: SIMD3<Float>) {
            let y = simd_normalize(dir)
            let x = simd_normalize(simd_cross(y, SIMD3<Float>(0, 0, 1)) == .zero ? SIMD3<Float>(1, 0, 0) : simd_cross(y, SIMD3<Float>(0, 0, 1)))
            return (x, y, simd_normalize(simd_cross(x, y)))
        }
        let arm = frame(SIMD3<Float>(0.40, 0.72, 0.55))
        b.box(SIMD3(-0.035, 0, -0.035), SIMD3(0.035, 0.30, 0.035), .rightHand,
              origin: shoulder, bx: arm.x, by: arm.y, bz: arm.z)
        let hand = shoulder + arm.y * 0.30
        let stick = frame(SIMD3<Float>(0.28, 0.78, 0.56))
        b.box(SIMD3(-0.013, 0, -0.013), SIMD3(0.013, 0.56, 0.013), .pointer,
              origin: hand, bx: stick.x, by: stick.y, bz: stick.z)
        b.box(SIMD3(-0.024, 0.56, -0.024), SIMD3(0.024, 0.62, 0.024), .pointerTip,
              origin: hand, bx: stick.x, by: stick.y, bz: stick.z)
        return (b.vertices, b.indices)
    }
    /// The raised arm's pivot (the shader taps the stick about it, and lowers it while walking).
    static let presenterShoulder = SIMD3<Float>(0.21, 0.64, 0.0)
    /// The architect's rest-pose bounds: the stick reaches well ahead of the body, up past the cap.
    static let presenterBounds = (min: SIMD3<Float>(-0.25, 0.0, -0.13), max: SIMD3<Float>(0.62, 1.50, 0.70))
}
