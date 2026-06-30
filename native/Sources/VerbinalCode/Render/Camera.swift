import simd

// Orbit camera. Orthographic by default (the CAD "drafting table" framing),
// perspective on toggle. Shared by reference between the input view and the renderer.
final class Camera {
    var target = SIMD3<Float>(0, 0.6, 0)
    var distance: Float = 9
    var targetDistance: Float = 9   // eased zoom: `distance` chases this each frame. Sync after any DIRECT distance set (framing/goHome).
    var azimuth: Float = 0.7        // radians, around +Y
    var elevation: Float = 0.5      // radians, above the ground plane
    var fov: Float = 60 * .pi / 180
    var isOrthographic = true

    var eye: SIMD3<Float> {
        let ce = cos(elevation), se = sin(elevation)
        let ca = cos(azimuth), sa = sin(azimuth)
        return target + distance * SIMD3<Float>(ce * sa, se, ce * ca)
    }

    func view() -> simd_float4x4 {
        lookAtRH(eye: eye, center: target, up: SIMD3<Float>(0, 1, 0))
    }

    var sceneRadius: Float = 60   // set by the renderer per scene — sizes the clip range (below)

    func projection(aspect: Float) -> simd_float4x4 {
        // Near/far track the eye distance AND the scene extent, so geometry off to the side never crosses a
        // clip plane as the camera orbits (a fixed range clipped wide-spread plates — "edges vanish on
        // rotation"). depthHalf ≥ sceneRadius guarantees every point within sceneRadius of the orbit target
        // stays in [near, far] at any angle. (Ortho allows a negative near, which fixes the cut-off there.)
        let depthHalf: Float = max(60, sceneRadius + 25)
        let far = distance + depthHalf
        if isOrthographic {
            let h = distance * 0.5          // tie ortho size to distance for parity on toggle
            let w = h * max(aspect, 0.0001)
            return orthographicRH(left: -w, right: w, bottom: -h, top: h, near: distance - depthHalf, far: far)
        } else {
            return perspectiveRH(fovyRadians: fov, aspect: max(aspect, 0.0001),
                                 near: max(0.05, distance - depthHalf), far: far)
        }
    }

    func viewProjection(aspect: Float) -> simd_float4x4 {
        projection(aspect: aspect) * view()
    }

    // MARK: input

    // MARK: target glide — a short eased re-centre of the orbit on plate select (the AAA "snap to unit"
    // feel). Cancelled by any manual camera input so the user is never fought.
    private var glideTo: SIMD3<Float>?
    private var glideFrom = SIMD3<Float>(repeating: 0)
    private var glideStart: Double = 0
    private let glideDuration: Double = 0.40

    /// Begin an eased glide of the orbit target to `goal` (a no-op if already there).
    func glideTarget(to goal: SIMD3<Float>, now: Double) {
        guard simd_distance(target, goal) > 0.01 else { return }
        glideFrom = target; glideTo = goal; glideStart = now
    }
    /// Advance an in-progress target glide; call once per rendered frame. Returns true while animating.
    @discardableResult func advanceAnimations(now: Double) -> Bool {
        var busy = false
        if let goal = glideTo {                                  // eased orbit-target glide (plate focus / frame)
            let t = Float(min(1, max(0, (now - glideStart) / glideDuration)))
            let e = t * t * (3 - 2 * t)            // smoothstep
            target = glideFrom + (goal - glideFrom) * e
            if t >= 1 { glideTo = nil }
            busy = true
        }
        if abs(targetDistance - distance) > 1e-3 {               // eased zoom — smooths discrete wheel notches
            distance += (targetDistance - distance) * 0.25
            busy = true
        }
        return busy
    }
    private func cancelGlide() { glideTo = nil }

    func orbit(dx: Float, dy: Float) {
        cancelGlide()
        azimuth -= dx * 0.01
        elevation += dy * 0.01
        let lim: Float = .pi / 2 - 0.05
        elevation = min(max(elevation, -lim), lim)
    }

    /// Orbit by explicit radians — the programmatic (MCP `camera_orbit`) path, decoupled from the
    /// pixel-drag scaling in `orbit(dx:dy:)`. Positive `daz` turns the view one way; `del` tilts up.
    func orbitRadians(daz: Float, del: Float) {
        cancelGlide()
        azimuth += daz
        let lim: Float = .pi / 2 - 0.05
        elevation = min(max(elevation + del, -lim), lim)
    }

    /// Zoom by a wheel/pinch delta. Eased (sets `targetDistance`; `advanceAnimations` chases it → smooth wheel
    /// notches). If a ground point under the cursor is supplied, the orbit target slides toward it as you zoom
    /// in so that world point stays under the cursor — zoom-TOWARD-cursor (the RTS / Cities-Skylines feel),
    /// XZ-only so the target height is kept.
    func zoom(_ delta: Float, towardCursor c: SIMD3<Float>? = nil) {
        let cur = targetDistance
        let next = min(max(cur * (1 - delta * 0.01), 1.5), Camera.maxDistance)
        if let c {
            cancelGlide()        // only zoom-TOWARD-cursor shifts the target → cancel a glide so it doesn't fight; a plain zoom leaves it
            let k = max(-1, min(1, 1 - next / max(cur, 0.001))) * 0.5
            target.x += (c.x - target.x) * k
            target.z += (c.z - target.z) * k
        }
        targetDistance = next
    }

    func pan(dx: Float, dy: Float) {
        cancelGlide()
        let v = view()
        let right = SIMD3<Float>(v.columns.0.x, v.columns.1.x, v.columns.2.x)
        let up = SIMD3<Float>(v.columns.0.y, v.columns.1.y, v.columns.2.y)
        let s = distance * 0.0015
        target -= right * (dx * s)
        target += up * (dy * s)
    }

    // MARK: home framing (the F key snaps back to this; set by the viewport on load)

    private var homeTarget = SIMD3<Float>(0, 1.5, 0)
    private var homeDistance: Float = 46
    private var homeAzimuth: Float = 0.7
    private var homeElevation: Float = 0.5

    func saveHome() {
        homeTarget = target; homeDistance = distance
        homeAzimuth = azimuth; homeElevation = elevation
    }

    func goHome() {
        cancelGlide()
        target = homeTarget; distance = homeDistance; targetDistance = homeDistance
        azimuth = homeAzimuth; elevation = homeElevation
    }

    /// Orbit distance that frames a board whose content reaches `extent` units from the origin in X/Z, so the
    /// WHOLE repo sits in the viewport on first load — a small repo isn't lost in empty space and a big one
    /// isn't cut off. Floored so the sky/underground strata still show; capped so a huge repo stays sane.
    /// (Tuned for the default orbit angle + roughly-landscape aspect; the user can zoom from here.)
    static func frameDistance(forExtent extent: Float) -> Float {
        min(maxDistance, max(18, extent * 2.6))
    }

    static let maxDistance: Float = 400   // also the zoom-out clamp — a big galaxy layout must be reachable
}
