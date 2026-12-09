import simd
import CoreGraphics

/// Project a world-space point through a view-projection matrix to a SwiftUI screen point (top-left origin,
/// y-down), or nil if it's behind the camera. `screenSize` is the view's size in POINTS (Metal's drawable
/// maps pixels→points internally, so there's no backing-scale factor here). This is the single shared copy
/// of the projection formula previously inlined in `ScenePicker` (idsInScreenRect / hoverInfo); used to glue
/// a pinned plate card over its island as the camera orbits.
func projectWorldToScreen(_ world: SIMD3<Float>, viewProjection vp: simd_float4x4, screenSize: CGSize) -> CGPoint? {
    let clip = vp * SIMD4<Float>(world, 1)
    guard clip.w > 0 else { return nil }
    let x = (CGFloat(clip.x / clip.w) * 0.5 + 0.5) * screenSize.width
    let y = (1 - (CGFloat(clip.y / clip.w) * 0.5 + 0.5)) * screenSize.height
    return CGPoint(x: x, y: y)
}

/// A rectangle on the ground (x, z). While an island is dissected it is the stage's footprint: what devnions walk on and
/// what every overlay clips to, so nothing is drawn over the world that folded away.
struct GroundRect: Equatable, Sendable {
    var min: SIMD2<Float>
    var max: SIMD2<Float>
    func contains(_ p: SIMD2<Float>, slack: Float = 0) -> Bool {
        p.x >= min.x - slack && p.x <= max.x + slack && p.y >= min.y - slack && p.y <= max.y + slack
    }
    func contains(_ p: SIMD3<Float>, slack: Float = 0) -> Bool { contains(SIMD2(p.x, p.z), slack: slack) }
    /// Where the rect is after `xf` moves (and turns) it: the box round its four corners, carried.
    func carried(by xf: simd_float4x4) -> GroundRect {
        var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for c in [min, max, SIMD2(min.x, max.y), SIMD2(max.x, min.y)] {
            let p = xf * SIMD4<Float>(c.x, 0, c.y, 1)
            lo = simd_min(lo, SIMD2(p.x, p.z)); hi = simd_max(hi, SIMD2(p.x, p.z))
        }
        return GroundRect(min: lo, max: hi)
    }
}

// Right-handed matrix helpers with Metal's clip space (depth 0...1, y up).

func translationMatrix(_ t: SIMD3<Float>) -> simd_float4x4 {
    var m = matrix_identity_float4x4
    m.columns.3 = SIMD4<Float>(t.x, t.y, t.z, 1)
    return m
}

func scaleMatrix(_ s: SIMD3<Float>) -> simd_float4x4 {
    simd_float4x4(diagonal: SIMD4<Float>(s.x, s.y, s.z, 1))
}

// MARK: plate rotation — full 3-axis tumble (quaternion)

extension simd_quatf {
    /// Persisted / wire form: `(imag.x, imag.y, imag.z, real)` (simd's own `.vector` order). Identity = (0,0,0,1).
    var stored: SIMD4<Float> { vector }
    /// Rebuild from `stored`; an all-zero vector (absent / legacy default) reads back as identity, and the
    /// result is renormalized so accumulated drift never denormalizes the rotation.
    init(stored v: SIMD4<Float>) {
        self = simd_length(v) < 1e-6 ? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) : simd_normalize(simd_quatf(vector: v))
    }
    static let identityRotation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    /// True for a non-trivial rotation — lets the build skip identity plates (the imag part is 0 at identity).
    var isMeaningfulRotation: Bool { simd_length(imag) > 1e-6 }
}

/// Column-major rotation matrix from a unit quaternion — the ONE rotation SSOT. The build's plate-rotation
/// pass and the live-drag preview share it, and `R(a)·R(b) == R(a·b)` is exactly what lets a live tumble
/// commit into the persisted quaternion (`delta · old`) with no visible pop, on any axis.
func rotationMatrix(_ q: simd_quatf) -> simd_float4x4 {
    simd_float4x4(q)
}

/// The live plate transform: rotate by quaternion `q` about `center` (the plate's true 3-D centre, so a
/// tilt tips it in place rather than swinging it), then translate by (dx,0,dz). Shared by the live-drag
/// instance/link preview so a move + a 3-axis tumble compose into one matrix.
func plateTransform(dx: Float, dz: Float, rotation q: simd_quatf, center: SIMD3<Float>) -> simd_float4x4 {
    plateTransform(delta: SIMD3<Float>(dx, 0, dz), rotation: q, center: center)
}
/// A plate's (or a structure's) live transform: a turn about `center`, then a move in 3-D (C6: height too).
func plateTransform(delta: SIMD3<Float>, rotation q: simd_quatf, center: SIMD3<Float>) -> simd_float4x4 {
    translationMatrix(delta) * translationMatrix(center) * rotationMatrix(q) * translationMatrix(-center)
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
