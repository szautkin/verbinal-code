import SwiftUI
import simd
import QuartzCore

/// One island on the minimap: its key (base/slab id) + world-XZ footprint. Published by the viewport on
/// every applied build, so the map is always the CURRENT geography.
struct MinimapIsland: Equatable {
    let key: String
    let rect: Rect
}

/// World-XZ ↔ minimap-point mapping + the camera ground-frustum footprint — pure value math, kept out of
/// the view so it's unit-testable without SwiftUI.
struct MinimapProjection: Equatable {
    let scale: CGFloat
    let offX: CGFloat
    let offY: CGFloat

    /// Fit the union of the island footprints into a `side`×`side` square (north-up, aspect-preserving,
    /// centred), leaving `margin` points of breathing room.
    static func fit(islands: [Rect], side: CGFloat, margin: CGFloat = 10) -> MinimapProjection {
        var mnX = Float.greatestFiniteMagnitude, mxX = -Float.greatestFiniteMagnitude
        var mnZ = Float.greatestFiniteMagnitude, mxZ = -Float.greatestFiniteMagnitude
        for r in islands {
            mnX = min(mnX, r.x); mxX = max(mxX, r.x + r.w)
            mnZ = min(mnZ, r.z); mxZ = max(mxZ, r.z + r.d)
        }
        if islands.isEmpty { mnX = -1; mxX = 1; mnZ = -1; mxZ = 1 }
        let s = (side - 2 * margin) / CGFloat(max(mxX - mnX, mxZ - mnZ, 0.001))
        let cx = CGFloat(mnX + mxX) / 2, cz = CGFloat(mnZ + mxZ) / 2
        return MinimapProjection(scale: s, offX: side / 2 - cx * s, offY: side / 2 - cz * s)
    }

    func toMap(_ p: SIMD2<Float>) -> CGPoint {
        CGPoint(x: CGFloat(p.x) * scale + offX, y: CGFloat(p.y) * scale + offY)
    }
    func toWorld(_ p: CGPoint) -> SIMD2<Float> {
        SIMD2<Float>(Float((p.x - offX) / scale), Float((p.y - offY) / scale))
    }
    func mapRect(_ r: Rect) -> CGRect {
        let o = toMap(SIMD2<Float>(r.x, r.z))
        return CGRect(x: o.x, y: o.y, width: CGFloat(r.w) * scale, height: CGFloat(r.d) * scale)
    }

    /// The camera's visible ground region as a world-XZ quad (corners in draw order). Ortho half-height is
    /// `distance/2`; the depth axis stretches by 1/sin(elevation) as the view flattens (clamped so a near-
    /// horizontal camera doesn't blow the quad up); heading = azimuth (north-up map, the QUAD rotates).
    static func frustumQuad(targetX: Float, targetZ: Float, distance: Float,
                            azimuth: Float, elevation: Float, aspect: Float) -> [SIMD2<Float>] {
        let h = distance * 0.5
        let halfW = h * aspect
        let halfD = h / max(sin(abs(elevation)), 0.35)
        let sa = sin(azimuth), ca = cos(azimuth)
        let right = SIMD2<Float>(ca, -sa)   // the view's right axis on the ground (matches Camera.eye's spherical convention)
        let fwd = SIMD2<Float>(-sa, -ca)    // ground-projected look direction
        let c = SIMD2<Float>(targetX, targetZ)
        return [c + right * halfW + fwd * halfD, c - right * halfW + fwd * halfD,
                c - right * halfW - fwd * halfD, c + right * halfW - fwd * halfD]
    }
}

/// The RTS minimap (bottom-left overlay): island footprints, the camera's ground frustum + orbit target,
/// and click/drag-to-move (instant, like an RTS). North-up — the map never rotates, the frustum quad does.
/// Shown only when there's an archipelago to navigate (≥2 islands). Redraws on a 30 Hz timeline so the
/// frustum tracks live camera motion without touching the render loop.
struct MinimapView: View {
    var onScrub: () -> Void = {}
    @ObservedObject var model: AppModel
    var side: CGFloat = 168

    var body: some View {
        if model.minimapIslands.count >= 2 {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { _ in
                map
            }
            .transition(.opacity)
        }
    }

    private var map: some View {
        let proj = MinimapProjection.fit(islands: model.minimapIslands.map(\.rect), side: side)
        let active = model.activePlateModule
        let accent = Color(red: 0.3, green: 0.95, blue: 0.8)
        return Canvas { g, _ in
            for isle in model.minimapIslands {
                let r = proj.mapRect(isle.rect)
                let path = Path(roundedRect: r, cornerRadius: min(4, r.width * 0.25))
                let isActive = isle.key == active
                g.fill(path, with: .color(isActive ? accent.opacity(0.35) : .white.opacity(0.16)))
                g.stroke(path, with: .color(isActive ? accent : .white.opacity(0.4)), lineWidth: 1)
            }
            if let cam = model.boardCamera {
                let quad = MinimapProjection.frustumQuad(targetX: cam.target.x, targetZ: cam.target.z,
                                                         distance: cam.distance, azimuth: cam.azimuth,
                                                         elevation: cam.elevation, aspect: 1.6)
                var p = Path()
                p.move(to: proj.toMap(quad[0]))
                for q in quad.dropFirst() { p.addLine(to: proj.toMap(q)) }
                p.closeSubpath()
                g.stroke(p, with: .color(.white.opacity(0.85)), lineWidth: 1.2)
                let c = proj.toMap(SIMD2<Float>(cam.target.x, cam.target.z))
                g.fill(Path(ellipseIn: CGRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4)), with: .color(.white))
            }
        }
        .frame(width: side, height: side)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.14)))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in   // press = jump, drag = scrub (the RTS-instant minimap command)
                    let w = proj.toWorld(v.location)
                    model.boardCamera?.setTargetXZ(x: w.x, z: w.y)
                    onScrub()   // moving the view must clear pinned/hover cards, like a viewport drag
                }
        )
        .help("Minimap — click or drag to move the view")
    }
}
