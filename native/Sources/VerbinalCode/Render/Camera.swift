import simd
import CoreGraphics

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

    var sceneRadius: Float = 60   // set by the renderer per scene — sizes the clip range and dynamic zoom-out bound

    /// Scene-aware upper zoom-out distance: always scales cleanly beyond `sceneRadius` so wide multi-container
    /// blueprints and large archipelagos can be zoomed out past their full extent with comfortable breathing room.
    var effectiveMaxDistance: Float {
        max(Self.maxDistance, sceneRadius * 4.0)
    }

    func projection(aspect: Float) -> simd_float4x4 {
        // Near/far track the eye distance AND the scene extent, so geometry off to the side never crosses a
        // clip plane as the camera orbits or pans across a wide blueprint.
        let depthHalf: Float = max(60, sceneRadius * 1.5 + 40)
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

    // MARK: fly-to — ONE eased camera flight that can animate any subset of {target, distance, azimuth,
    // elevation}. Plate focus glides just the target (the user's zoom is theirs); the F key adds a fitted
    // distance; goHome(now:) flies the whole pose. Cancelled by manual orbit/pan (never fight the user);
    // a plain wheel-zoom only takes over the DISTANCE component, so you can zoom while a focus-glide lands.
    private struct Flight {
        var fromTarget = SIMD3<Float>(repeating: 0); var toTarget: SIMD3<Float>?
        var fromDistance: Float = 0;                 var toDistance: Float?
        var fromAzimuth: Float = 0;                  var toAzimuth: Float?
        var fromElevation: Float = 0;                var toElevation: Float?
        var start: Double = 0
        var duration: Double = 0.40
        var isEmpty: Bool { toTarget == nil && toDistance == nil && toAzimuth == nil && toElevation == nil }
    }
    private var flight: Flight?

    // MARK: navigation history — every programmatic FLIGHT (island focus, F-frame, minimap jump, home,
    // MCP camera_frame, a double-click redirect) pushes the pose it left, so B always brings you back to
    // where you were working. Manual orbit/pan/zoom never push (that's you navigating, not being taken).
    struct Pose: Equatable {
        var target: SIMD3<Float>; var distance: Float; var azimuth: Float; var elevation: Float
    }
    private(set) var backStack: [Pose] = []
    private var flyingBack = false
    var currentPose: Pose { Pose(target: target, distance: distance, azimuth: azimuth, elevation: elevation) }
    /// Fly to a remembered pose (stepping out of a focus flies back to where you entered it).
    func flyTo(_ pose: Pose, now: Double, duration: Double = 0.45) {
        flyTo(target: pose.target, distance: pose.distance, azimuth: pose.azimuth, elevation: pose.elevation,
              duration: duration, now: now)
    }
    private func pushHistory() {
        guard !flyingBack else { return }
        if backStack.last != currentPose {
            backStack.append(currentPose)
            if backStack.count > 50 { backStack.removeFirst() }
        }
    }
    /// Fly back to the pose before the last programmatic jump. false = no history yet.
    @discardableResult
    func goBack(now: Double) -> Bool {
        guard let pose = backStack.popLast() else { return false }
        flyingBack = true
        flyTo(target: pose.target, distance: pose.distance, azimuth: pose.azimuth, elevation: pose.elevation,
              duration: 0.45, now: now)
        flyingBack = false
        return true
    }

    /// Begin an eased flight to any subset of a camera pose (each nil component is left alone; each
    /// already-there component is skipped). Azimuth flies the SHORT way around.
    func flyTo(target goalTarget: SIMD3<Float>? = nil, distance goalDistance: Float? = nil,
               azimuth goalAzimuth: Float? = nil, elevation goalElevation: Float? = nil,
               duration: Double = 0.40, now: Double) {
        cancelCoast()
        var f = Flight(start: now, duration: duration)
        if let g = goalTarget, simd_distance(target, g) > 0.01 { f.fromTarget = target; f.toTarget = g }
        if let g = goalDistance, abs(distance - g) > 0.01 {
            f.fromDistance = distance; f.toDistance = g
            targetDistance = g   // park the eased-zoom goal on the flight's, so the wheel chase never fights it
        }
        if let g = goalAzimuth {
            let d = Self.wrappedAngleDelta(from: azimuth, to: g)
            if abs(d) > 0.001 { f.fromAzimuth = azimuth; f.toAzimuth = azimuth + d }
        }
        if let g = goalElevation, abs(elevation - g) > 0.001 { f.fromElevation = elevation; f.toElevation = g }
        if !f.isEmpty { pushHistory() }   // only a REAL flight records where it took the user from —
        flight = f.isEmpty ? nil : f      // a no-op (already there) would make Back need two presses
    }

    /// Begin an eased glide of the orbit target to `goal` (a no-op if already there).
    func glideTarget(to goal: SIMD3<Float>, now: Double) { flyTo(target: goal, now: now) }

    // MARK: flick inertia — release a moving orbit/pan drag and the camera coasts, exponentially damped
    // (the "world has mass" feel). A slow deliberate drag doesn't coast (min-speed gate); any manual camera
    // input or a new flight kills the coast instantly so the user is never fought.
    private var orbitCoastVel = SIMD2<Float>.zero   // drag-points/second (same units the drag handlers see)
    private var panCoastVel = SIMD2<Float>.zero
    private static let coastDamping: Float = 5.0    // 1/s exponential decay — half-life ≈ 0.14 s
    private static let coastMinSpeed: Float = 60    // pts/s: below this a release doesn't coast…
    private static let coastStopSpeed: Float = 20   // …and a running coast stops (no endless sub-pixel crawl)

    func flickOrbit(_ pointsPerSec: SIMD2<Float>) {
        orbitCoastVel = simd_length(pointsPerSec) >= Self.coastMinSpeed ? pointsPerSec : .zero
    }
    func flickPan(_ pointsPerSec: SIMD2<Float>) {
        panCoastVel = simd_length(pointsPerSec) >= Self.coastMinSpeed ? pointsPerSec : .zero
    }
    func cancelCoast() { orbitCoastVel = .zero; panCoastVel = .zero; zoomAnchor = nil }
    var isCoasting: Bool { orbitCoastVel != .zero || panCoastVel != .zero }

    // MARK: per-frame animation clock
    private var lastAnimTime: Double?

    /// Advance all camera animations (flight, eased zoom, coast); call once per rendered frame. Returns
    /// true while animating. Framerate-INDEPENDENT: eases use a per-frame dt (clamped so a hitch or a
    /// backgrounded window can't teleport them); a same-timestamp re-advance (offscreen/test harnesses)
    /// steps a nominal 60 fps frame.
    @discardableResult func advanceAnimations(now: Double) -> Bool {
        let dtRaw = lastAnimTime.map { now - $0 } ?? 0
        lastAnimTime = now
        let dt = Float(dtRaw > 0 ? min(dtRaw, 0.1) : 1.0 / 60.0)
        var busy = false
        if let f = flight {                                      // eased camera flight (plate focus / frame / home)
            let t = Float(min(1, max(0, (now - f.start) / f.duration)))
            let e = t * t * (3 - 2 * t)            // smoothstep
            if let g = f.toTarget { target = f.fromTarget + (g - f.fromTarget) * e }
            if let g = f.toDistance { distance = f.fromDistance + (g - f.fromDistance) * e }
            if let g = f.toAzimuth { azimuth = f.fromAzimuth + (g - f.fromAzimuth) * e }
            if let g = f.toElevation { elevation = f.fromElevation + (g - f.fromElevation) * e }
            if t >= 1 { flight = nil }
            busy = true
        }
        if abs(targetDistance - distance) > 1e-3, flight?.toDistance == nil {   // eased zoom — smooths wheel notches
            let old = distance
            distance += (targetDistance - distance) * (1 - exp(-17 * dt))       // ≈0.25/frame at 60 fps
            // Cursor-lock: keeping a world point c under a fixed screen point requires the target-to-c
            // offset to SCALE with the view size (∝ distance): target' = c + (target − c)·(d'/d). XZ-only
            // (the target keeps its height). Exact in ortho; ground-plane-exact in perspective.
            if let c = zoomAnchor, old > 0.001 {
                let f = distance / old
                target.x = c.x + (target.x - c.x) * f
                target.z = c.z + (target.z - c.z) * f
            }
            busy = true
        } else if zoomAnchor != nil {
            zoomAnchor = nil   // settled (or a flight owns the distance) → the anchor's job is done
        }
        let decay = exp(-Self.coastDamping * dt)
        if orbitCoastVel != .zero {                              // flick coast (velocities are pts/s → dx = v·dt)
            applyOrbit(dx: orbitCoastVel.x * dt, dy: orbitCoastVel.y * dt)
            orbitCoastVel *= decay
            if simd_length(orbitCoastVel) < Self.coastStopSpeed { orbitCoastVel = .zero }
            busy = true
        }
        if panCoastVel != .zero {
            applyPan(dx: panCoastVel.x * dt, dy: panCoastVel.y * dt)
            panCoastVel *= decay
            if simd_length(panCoastVel) < Self.coastStopSpeed { panCoastVel = .zero }
            busy = true
        }
        return busy
    }
    private func cancelGlide() { flight = nil }

    /// Shortest signed way around the circle from `a` to `b`, in (−π, π].
    static func wrappedAngleDelta(from a: Float, to b: Float) -> Float {
        var d = (b - a).truncatingRemainder(dividingBy: 2 * .pi)
        if d > .pi { d -= 2 * .pi }
        if d < -.pi { d += 2 * .pi }
        return d
    }

    // MARK: pivot orbit — rotate around what the user GRABBED, not the screen centre. Zoom-toward-cursor
    // parks the thing you dove into under the CURSOR (often off-centre), so a classic target-orbit spins
    // about empty sea and sweeps it off screen. An orbit drag therefore pivots on the ground point under
    // the cursor at drag START (held through the flick coast): both rotations below are RIGID rotations of
    // the whole camera rig about axes THROUGH the pivot, so the grabbed spot provably keeps its exact
    // screen position (ortho and perspective alike — the projection params don't change).
    private var orbitPivot: SIMD3<Float>?

    /// Arm the next orbit drag with its pivot (nil / self-target ⇒ the classic screen-centre orbit).
    /// A shallow ray can hit the ground absurdly far away — pivoting there whips the camera, so anything
    /// beyond the frameable neighbourhood falls back to the classic orbit. `force` skips that guard for
    /// an EXPLICIT pivot (⌃-drag "inspect this island": the island's centre is the point, however far).
    func beginOrbit(pivot: SIMD3<Float>?, force: Bool = false) {
        guard let p = pivot else { orbitPivot = nil; return }
        if force { orbitPivot = p; return }
        let dxz = simd_length(SIMD2<Float>(p.x - target.x, p.z - target.z))
        orbitPivot = dxz <= max(distance * 1.5, 8) ? p : nil
    }

    func orbit(dx: Float, dy: Float) {
        cancelGlide(); cancelCoast()
        applyOrbit(dx: dx, dy: dy)
    }
    private func applyOrbit(dx: Float, dy: Float) {
        let daz = -dx * 0.01
        let lim: Float = .pi / 2 - 0.05
        let newEl = min(max(elevation + dy * 0.01, -lim), lim)
        if let p = orbitPivot, simd_distance(p, target) > 0.001 {
            // Yaw: rotate the rig about the VERTICAL axis through the pivot (azimuth += daz exactly).
            var v = target - p
            let ca = cos(daz), sa = sin(daz)
            v = SIMD3<Float>(v.x * ca + v.z * sa, v.y, -v.x * sa + v.z * ca)
            azimuth += daz
            // Pitch: rotate the rig about the horizontal RIGHT axis through the pivot (elevation += del).
            // Axis for the post-yaw azimuth; Rodrigues since it's an arbitrary horizontal axis.
            let del = newEl - elevation
            let axis = SIMD3<Float>(-cos(azimuth), 0, sin(azimuth))
            let c = cos(del), s = sin(del)
            v = v * c + simd_cross(axis, v) * s + axis * simd_dot(axis, v) * (1 - c)
            target = p + v
        } else {
            azimuth += daz
        }
        elevation = newEl
    }

    /// Orbit by explicit radians — the programmatic (MCP `camera_orbit`) path, decoupled from the
    /// pixel-drag scaling in `orbit(dx:dy:)`. Positive `daz` turns the view one way; `del` tilts up.
    func orbitRadians(daz: Float, del: Float) {
        cancelGlide(); cancelCoast()
        azimuth += daz
        let lim: Float = .pi / 2 - 0.05
        elevation = min(max(elevation + del, -lim), lim)
    }

    /// Zoom by a wheel/pinch delta. Eased (sets `targetDistance`; `advanceAnimations` chases it → smooth wheel
    /// notches). If a ground point under the cursor is supplied it becomes the ZOOM ANCHOR: the target is
    /// re-aimed each eased frame so that world point stays EXACTLY under the cursor — true zoom-TO-cursor.
    /// (The old version nudged the target a damped half-step per notch, so a distant island drifted away
    /// from the cursor as you dove and the zoom could bottom out before ever reaching it.)
    func zoom(_ delta: Float, towardCursor c: SIMD3<Float>? = nil) {
        let cur = targetDistance
        let next = min(max(cur * (1 - delta * 0.01), 1.5), effectiveMaxDistance)
        if let c {
            cancelGlide()        // only zoom-TOWARD-cursor shifts the target → cancel a glide so it doesn't fight
            panCoastVel = .zero  // …and a pan coast (both write `target`)
            zoomAnchor = c       // the eased chase in advanceAnimations keeps c pinned under the cursor
        } else if flight?.toDistance != nil {
            flight?.toDistance = nil         // the wheel takes the distance over; a target glide keeps easing
            if flight?.isEmpty == true { flight = nil }
        }
        targetDistance = next
    }
    /// The world point the current eased zoom keeps under the cursor (nil = plain centre zoom). Cleared by
    /// any other manual camera input (cancelCoast) and when the eased distance settles.
    private var zoomAnchor: SIMD3<Float>?

    func pan(dx: Float, dy: Float) {
        cancelGlide(); cancelCoast()
        applyPan(dx: dx, dy: dy)
    }

    /// Snap the orbit target to a world XZ point (the minimap click/scrub — RTS-instant). Height, zoom
    /// and angles are kept; a flight or coast is cancelled like any other manual re-aim. A JUMP (≥ a few
    /// units) records history — B returns from a minimap teleport; a scrub's tiny steps don't spam it.
    func setTargetXZ(x: Float, z: Float) {
        cancelGlide(); cancelCoast()
        if simd_length(SIMD2<Float>(x - target.x, z - target.z)) > 4 { pushHistory() }
        target.x = x; target.z = z
    }
    private func applyPan(dx: Float, dy: Float) {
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

    /// Return to the saved home framing: an instant snap when `now` is nil (tests, hard resets), an eased
    /// flight of the WHOLE pose (target + distance + angles, short way around) when a frame clock is given.
    func goHome(now: Double? = nil) {
        cancelGlide(); cancelCoast()
        if let now {
            flyTo(target: homeTarget, distance: homeDistance,
                  azimuth: homeAzimuth, elevation: homeElevation, duration: 0.5, now: now)
        } else {
            target = homeTarget; distance = homeDistance; targetDistance = homeDistance
            azimuth = homeAzimuth; elevation = homeElevation
        }
    }

    /// Orbit distance that frames a board whose content reaches `extent` units from the origin in X/Z, so the
    /// WHOLE repo sits in the viewport on first load — a small repo isn't lost in empty space and a big one
    /// isn't cut off. AFFINE, not proportional: the +12 covers the sky/underground strata, whose height does
    /// NOT grow with extent — a pure ×2.6 slope (the old curve) over-framed a wide archipelago into a speck.
    /// Floored so the strata still show on tiny repos; capped so a huge repo stays sane.
    /// (A rough placement helper for tests/benchmarks; the LOAD framing uses the exact `fitDistance(box:…)`.)
    static func frameDistance(forExtent extent: Float) -> Float {
        min(maxDistance, max(18, extent * 1.7 + 12))
    }

    /// The EXACT orbit distance that puts every corner of a world AABB inside the view frustum from orbit
    /// target `t` at THIS camera's azimuth/elevation/fov/projection — a real fit, not a slope heuristic
    /// (the affine curve was tuned for "roughly-landscape" and cropped the near island of a spread
    /// archipelago on first load). `margin` < 1 keeps a breathing border (0.90 ≈ a 5% frame inset per side).
    /// Pure math on the pose (doesn't move the camera); floored/capped like every other framing.
    /// `floor` = the closest the fit will park (18 keeps the strata visible for the whole-repo load
    /// framing; a single-element frame passes lower to actually fly in close).
    func fitDistance(boxMin: SIMD3<Float>, boxMax: SIMD3<Float>, target t: SIMD3<Float>,
                     aspect: Float, margin: Float = 0.90, floor: Float = 18) -> Float {
        // View basis from the pose (matches `eye`/`view()`): forward looks from eye toward the target.
        let ce = cos(elevation), se = sin(elevation)
        let ca = cos(azimuth), sa = sin(azimuth)
        let back = SIMD3<Float>(ce * sa, se, ce * ca)              // target → eye
        let fwd = -back
        let right = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), back))
        let up = simd_cross(back, right)
        let a = max(aspect, 0.0001)
        var d: Float = 0
        for cx in [boxMin.x, boxMax.x] {
            for cy in [boxMin.y, boxMax.y] {
                for cz in [boxMin.z, boxMax.z] {
                    let v = SIMD3<Float>(cx, cy, cz) - t
                    let qx = simd_dot(v, right), qy = simd_dot(v, up), qz = simd_dot(v, fwd)
                    if isOrthographic {
                        // projection(): half-height = distance/2, half-width = half-height × aspect.
                        d = max(d, 2 * abs(qy) / margin)
                        d = max(d, 2 * abs(qx) / (margin * a))
                    } else {
                        // Corner depth from the eye is (distance + qz); it must subtend ≤ the half-angles.
                        let ty = tan(fov / 2) * margin, tx = ty * a
                        d = max(d, abs(qx) / tx - qz)
                        d = max(d, abs(qy) / ty - qz)
                    }
                }
            }
        }
        return min(effectiveMaxDistance, max(floor, d))
    }

    /// The full framing POSE: the corner-exact distance PLUS an orbit target shifted along camera-up so
    /// the content's projected verticals BALANCE. The raw fit orbits the AABB's midpoint — but at a low
    /// camera elevation the near edge subtends more screen than the far edge, so the content sat low with
    /// a band of empty sky above it. Balancing solves for the up-shift where the topmost and bottommost
    /// projected corners land symmetrically, then re-fits the distance once (the freed vertical slack can
    /// buy a tighter frame). Same floors/caps/margin as `fitDistance`.
    func fitPose(boxMin: SIMD3<Float>, boxMax: SIMD3<Float>, around t: SIMD3<Float>,
                 aspect: Float, margin: Float = 0.90, floor: Float = 18) -> (target: SIMD3<Float>, distance: Float) {
        let ce = cos(elevation), se = sin(elevation)
        let ca = cos(azimuth), sa = sin(azimuth)
        let back = SIMD3<Float>(ce * sa, se, ce * ca)
        let fwd = -back
        let right = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), back))
        let up = simd_cross(back, right)
        let corners: [SIMD3<Float>] = [boxMin.x, boxMax.x].flatMap { x in
            [boxMin.y, boxMax.y].flatMap { y in [boxMin.z, boxMax.z].map { SIMD3<Float>(x, y, $0) } }
        }
        /// Signed NDC-y extremes of the corners for a pose (target shifted by `delta` along up, distance d).
        func yExtremes(_ delta: Float, _ d: Float) -> (lo: Float, hi: Float) {
            var lo = Float.greatestFiniteMagnitude, hi = -Float.greatestFiniteMagnitude
            for c in corners {
                let v = c - t
                let qy = simd_dot(v, up) - delta
                let w = isOrthographic ? d * 0.5 : (d + simd_dot(v, fwd)) * tan(fov / 2)
                let n = qy / max(w, 0.001)
                lo = min(lo, n); hi = max(hi, n)
            }
            return (lo, hi)
        }
        var target = t
        var d = fitDistance(boxMin: boxMin, boxMax: boxMax, target: t, aspect: aspect, margin: margin, floor: floor)
        for _ in 0..<2 {   // balance → re-fit; twice is visually converged
            // Bisection on the up-shift: hi+lo is monotonically decreasing in delta.
            var a = -(boxMax.y - boxMin.y) - max(boxMax.x - boxMin.x, boxMax.z - boxMin.z)
            var b = -a
            for _ in 0..<24 {
                let mid = (a + b) / 2
                let e = yExtremes(mid, d)
                if e.hi + e.lo > 0 { a = mid } else { b = mid }
            }
            let delta = (a + b) / 2
            target = t + delta * up
            d = fitDistance(boxMin: boxMin, boxMax: boxMax, target: target, aspect: aspect, margin: margin, floor: floor)
        }
        return anchored(target: target, distance: d, onPlaneY: (boxMin.y + boxMax.y) / 2, azimuth: azimuth, elevation: elevation)
    }

    /// The SAME view — same eye, same direction — with its orbit point slid along the line of sight onto the plane
    /// `y` (the framed content's middle). Balancing a fit shifts the target along camera-up; for a wide flat island
    /// that put it 14 units under the ground (46 for the whole of Chromium), and every zoom after dove at that point —
    /// through the island into the empty underside. Orthographic keeps its distance (it is the view's scale).
    func anchored(target t: SIMD3<Float>, distance d: Float, onPlaneY y: Float,
                  azimuth az: Float, elevation el: Float) -> (target: SIMD3<Float>, distance: Float) {
        let back = SIMD3<Float>(cos(el) * sin(az), sin(el), cos(el) * cos(az))
        let fwd = -back
        guard abs(fwd.y) > 0.05 else { return (t, d) }   // looking along the ground: no plane to land on
        if isOrthographic {
            return (t + fwd * ((y - t.y) / fwd.y), d)
        }
        let eye = t + back * d
        let s = (y - eye.y) / fwd.y                      // how far along the line of sight the plane is
        guard s > 0.5 else { return (t, d) }             // the plane is behind (or at) the eye: keep the fit as it is
        return (eye + fwd * s, s)
    }

    /// How much of the view ONE element fills when it is framed (`reveal_node`, `camera_frame`): its projected box spans
    /// at most this share of the view, centred — so a 3,000-line file is seen whole, with room around it and a clear
    /// band at the top for the board's status column (QA-07: fitted to 90 %, as a whole island is, it filled the
    /// window and ran under the top HUD).
    static let elementFill: Float = 0.60

    /// The direction the board opens with (its home angle) — where "Center & Fit" looks from (QA4-05, decision 1).
    var homeDirection: (azimuth: Float, elevation: Float) { (homeAzimuth, homeElevation) }

    /// The pose that fits a box into `safe` — the part of a `viewport`-sized view the board's chrome leaves free — centred
    /// THERE, not in the middle of the view, looking from `azimuth`/`elevation` (QA4-05: the fit filled the whole view,
    /// under the status pills, the key, the minimap and the walk-through bar).
    func fitPose(boxMin: SIMD3<Float>, boxMax: SIMD3<Float>, inside safe: CGRect, viewport: CGSize,
                 azimuth: Float, elevation: Float, margin: Float = 0.9) -> (target: SIMD3<Float>, distance: Float) {
        let sw = Float(max(safe.width, 1)), sh = Float(max(safe.height, 1))
        let vw = Float(max(viewport.width, 1)), vh = Float(max(viewport.height, 1))
        let fit = looking(azimuth: azimuth, elevation: elevation)
            .fitPose(boxMin: boxMin, boxMax: boxMax, around: (boxMin + boxMax) * 0.5, aspect: sw / sh, margin: margin, floor: 6)
        let d = min(fit.distance * vh / sh, effectiveMaxDistance)   // the box fills the safe part's height, not the view's
        let perPoint = (isOrthographic ? d : 2 * d * tan(fov / 2)) / vh   // world units per point at the target
        let back = StepView.back(.init(azimuth: azimuth, elevation: elevation))
        let right = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), back)), up = simd_cross(back, right)
        // Move the view so the box's centre lands on the safe part's centre (points, y down).
        let dx = Float(safe.midX) - vw / 2, dy = Float(safe.midY) - vh / 2
        let shifted = fit.target - right * (dx * perPoint) + up * (dy * perPoint)
        return anchored(target: shifted, distance: d, onPlaneY: (boxMin.y + boxMax.y) / 2, azimuth: azimuth, elevation: elevation)
    }

    /// A camera like this one looking from another direction — to fit a pose for a view the camera isn't in yet
    /// (a walk-through step's own direction, C1) with the same fit this camera uses.
    func looking(azimuth: Float, elevation: Float) -> Camera {
        let c = Camera()
        c.azimuth = azimuth; c.elevation = elevation
        c.isOrthographic = isOrthographic; c.fov = fov; c.sceneRadius = sceneRadius
        c.target = target; c.distance = distance
        return c
    }

    /// The pose that frames one element's box: `elementFill` of the view, a pad that grows with the element (a
    /// fixed 0.6 vanished around a big file), flying in close for small ones (floor 6).
    func elementFramePose(boxMin: SIMD3<Float>, boxMax: SIMD3<Float>, aspect: Float) -> (target: SIMD3<Float>, distance: Float) {
        let pad = SIMD3<Float>(repeating: max(0.6, simd_length(boxMax - boxMin) * 0.04))
        return fitPose(boxMin: boxMin - pad, boxMax: boxMax + pad, around: (boxMin + boxMax) * 0.5,
                       aspect: aspect, margin: Self.elementFill, floor: 6)
    }

    /// Orbit distance that FRAMES a selection whose bounding box has `halfExtent` (largest half-dimension) —
    /// the F-key fly-to fit. Same slope family as `frameDistance`, but floored LOW (6) so framing a single
    /// file actually flies in close instead of stopping at the whole-repo floor.
    static func fitDistance(forHalfExtent e: Float) -> Float {
        min(maxDistance, max(6, e * 3.0))
    }

    static let maxDistance: Float = 400   // also the zoom-out clamp — a big galaxy layout must be reachable
}
