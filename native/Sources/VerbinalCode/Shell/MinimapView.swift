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

/// Responsive presentation mode for the RTS minimap (Norman: natural mapping + never squish or clip).
enum MinimapDisplayMode: Equatable {
    case hidden          // < 2 islands: nothing to map
    case iconButton      // narrow viewport (< 860pt) or user-folded: 34×34 button matching Center & Fit + interactive popover
    case compact         // medium viewport (860..<1120pt): 112×112 docked minimap
    case full            // wide viewport (>= 1120pt): 156×156 docked minimap

    var side: CGFloat {
        switch self {
        case .hidden:     return 0
        case .iconButton: return CenterFitButton.size
        case .compact:    return 112
        case .full:       return 156
        }
    }

    /// Horizontal width reserved at bottom-left for the minimap (map/button + outer margin + breathing gap).
    var bottomLeftReserve: CGFloat {
        switch self {
        case .hidden:     return 14
        case .iconButton: return CenterFitButton.size + 26
        case .compact:    return 112 + 28
        case .full:       return 156 + 28
        }
    }
}

/// Pure, unit-testable responsive chrome layout calculator so bottom dock, minimap, and KEY adapt smoothly
/// across every viewport width (from narrow 480pt split panes to wide 2560pt monitors) without ever clipping.
enum BoardChromeLayout {
    static let fullMinimapThreshold: CGFloat = 1120
    static let compactMinimapThreshold: CGFloat = 860
    static let compactKeyThreshold: CGFloat = 860
    static let compactControlsThreshold: CGFloat = 880

    static func minimapMode(boardWidth: CGFloat, islandCount: Int, userCollapsed: Bool) -> MinimapDisplayMode {
        guard islandCount >= 2 else { return .hidden }
        if userCollapsed || boardWidth < compactMinimapThreshold { return .iconButton }
        if boardWidth < fullMinimapThreshold { return .compact }
        return .full
    }

    static func useCompactKey(boardWidth: CGFloat) -> Bool {
        boardWidth < compactKeyThreshold
    }

    static func useCompactDockControls(boardWidth: CGFloat) -> Bool {
        boardWidth < compactControlsThreshold
    }

    /// Maximum horizontal width available to the bottom-centre `ShapeDock` between the minimap and `CenterFitButton`.
    static func maxDockWidth(boardWidth: CGFloat, minimap: MinimapDisplayMode, hasFitButton: Bool) -> CGFloat {
        let leading = minimap.bottomLeftReserve
        let trailing: CGFloat = hasFitButton ? (14 + CenterFitButton.reserve) : 14
        return max(260, boardWidth - leading - trailing)
    }

    /// Width budget left for the scrollable shape ribbon inside `ShapeDock` after reserving room for pinned
    /// right-hand controls (C4 Overview/Detailed, 3-switch Labels group, Blueprint/Both/Code layer, and Compile).
    static func shapeRibbonBudget(maxDockWidth: CGFloat, hasContainers: Bool, compactControls: Bool) -> CGFloat {
        let detailW: CGFloat = hasContainers ? (compactControls ? 86 : DockSegments<Bool>.width(ShapeDock.detailSegmentWidths)) : 0
        let labelsW: CGFloat = compactControls ? 76 : 154
        let layerW: CGFloat = compactControls ? 92 : DockSegments<Bool>.width(ShapeDock.layerSegmentWidths)
        let compileW: CGFloat = compactControls ? 82 : 94
        let dividers: CGFloat = hasContainers ? 42 : 30
        let outerPad: CGFloat = 22
        return max(92, maxDockWidth - (detailW + labelsW + layerW + compileW + dividers + outerPad))
    }
}

/// The RTS minimap (bottom-left overlay): island footprints, the camera's ground frustum + orbit target,
/// and click/drag-to-move (instant, like an RTS). North-up — the map never rotates, the frustum quad does.
/// Adapts across viewport sizes: full (156pt) → compact (112pt) → sleek 34×34 icon button with interactive popover.
struct MinimapView: View {
    var onScrub: () -> Void = {}
    @ObservedObject var model: AppModel
    var mode: MinimapDisplayMode = .full
    var onToggleFold: () -> Void = {}

    @State private var popoverOpen = false
    @State private var hoveringMap = false

    var body: some View {
        switch mode {
        case .hidden:
            EmptyView()
        case .iconButton:
            Button { popoverOpen.toggle() } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "map")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(popoverOpen ? Color.cyan : Color.white.opacity(0.9))
                        .frame(width: CenterFitButton.size, height: CenterFitButton.size)
                        .background(.black.opacity(0.60), in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(popoverOpen ? Color.cyan.opacity(0.55) : Color.white.opacity(0.16)))
                    Circle()
                        .fill(Color(red: 0.3, green: 0.95, blue: 0.8))
                        .frame(width: 5, height: 5)
                        .padding(5)
                }
            }
            .buttonStyle(.plain)
            .help("Minimap — click to open navigation map")
            .accessibilityLabel("Open minimap")
            .popover(isPresented: $popoverOpen, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("Minimap", systemImage: "map")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("Click or drag to pan")
                            .font(.system(size: 10, design: .rounded))
                            .foregroundStyle(.tertiary)
                    }
                    CameraTickHost(clock: model.cameraClock) {   // redrawn when the view moves, not on a 30 Hz timer
                        interactiveMap(side: 176)
                    }
                }
                .padding(10)
            }
            .transition(.opacity)
        case .compact, .full:
            CameraTickHost(clock: model.cameraClock) {   // redrawn when the view moves, not on a 30 Hz timer
                interactiveMap(side: mode.side)
                    .overlay(alignment: .topTrailing) {
                        if hoveringMap {
                            Button(action: onToggleFold) {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .frame(width: 18, height: 18)
                                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                            .padding(5)
                            .help("Collapse minimap to icon")
                            .accessibilityLabel("Collapse minimap")
                            .transition(.opacity)
                        }
                    }
            }
            .onHover { hoveringMap = $0 }
            .transition(.opacity)
        }
    }

    private func interactiveMap(side: CGFloat) -> some View {
        let proj = MinimapProjection.fit(islands: model.minimapIslands.map(\.rect), side: side)
        // Dissected: the stage is the island lit; the rest is folded away on the board, so here only an outline (the map
        // still says where things are — a press there moves the view, and stepping out brings them back).
        let stage = model.dissectedIsland
        let active = stage ?? model.activePlateModule
        let stream = model.streamingSelection
        let accent = Color(red: 0.3, green: 0.95, blue: 0.8)
        return Canvas { g, _ in
            for isle in model.minimapIslands {
                let r = proj.mapRect(isle.rect)
                let path = Path(roundedRect: r, cornerRadius: min(4, r.width * 0.25))
                let isActive = isle.key == active
                let isContainer = BlueprintProjection.containerID(ofKey: isle.key) != nil
                if let stage, isle.key != stage {
                    g.stroke(path, with: .color(.white.opacity(0.16)), lineWidth: 0.8)
                } else if isContainer {
                    g.fill(path, with: .color(isActive ? accent.opacity(0.24) : .white.opacity(0.08)))
                    g.stroke(path, with: .color(isActive ? accent : .white.opacity(0.32)), lineWidth: 1.2)
                } else if let stream {
                    let inZone0 = stream.activeIslands.contains(isle.key)
                    let inZone1 = stream.horizonIslands.contains(isle.key)
                    let fillColor: Color = isActive ? accent.opacity(0.45)
                        : (inZone0 ? accent.opacity(0.22) : (inZone1 ? .white.opacity(0.16) : .white.opacity(0.06)))
                    let strokeColor: Color = isActive ? accent
                        : (inZone0 ? accent.opacity(0.62) : (inZone1 ? .white.opacity(0.34) : .white.opacity(0.18)))
                    g.fill(path, with: .color(fillColor))
                    g.stroke(path, with: .color(strokeColor), lineWidth: inZone0 ? 1.1 : 0.8)
                } else {
                    g.fill(path, with: .color(isActive ? accent.opacity(0.35) : .white.opacity(0.18)))
                    g.stroke(path, with: .color(isActive ? accent : .white.opacity(0.42)), lineWidth: 1)
                }
            }
            if let stream {
                let centerPt = proj.toMap(stream.anchor)
                let edgePt = proj.toMap(stream.anchor + SIMD2<Float>(stream.activeRadius, 0))
                let r = max(8, hypot(edgePt.x - centerPt.x, edgePt.y - centerPt.y))
                let ring = Path(ellipseIn: CGRect(x: centerPt.x - r, y: centerPt.y - r, width: r * 2, height: r * 2))
                g.stroke(ring, with: .color(accent.opacity(0.45)),
                         style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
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
