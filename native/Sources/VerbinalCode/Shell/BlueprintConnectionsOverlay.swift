// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import SwiftUI
import simd

/// Direct-manipulation connections for Blueprint Mode:
/// 1. A compact `+` / `→` connector handle beside blueprint shapes — **drag** to any other part for a live
///    rubber-band wire with target snap rings, or **click** for a 1-click menu to connect to an existing part
///    or add & connect the next shape in the chain.
/// 2. Live rubber-band curve + pulsing clickable target rings during `Connect →` click-to-wire mode.
/// 3. Inline `BlueprintEdgePopover` anchored to a wire's midpoint when the person clicks a wire pill.
struct BlueprintConnectionsOverlay: View {
    @ObservedObject var model: AppModel
    let hoveredBase: String?
    let pinnedPlate: String?
    var onDismissCards: () -> Void = {}

    @State private var dragSourceID: String?
    @State private var dragCursor: CGPoint?
    @State private var quickMenuSourceID: String?
    @State private var hoveredHandleNodeID: String?
    @State private var hoveredWireTargetID: String?

    private static let boardSpace = "blueprintBoard"
    static let snapRadius: CGFloat = 48

    var body: some View {
        if let g = model.blueprint, !g.nodes.isEmpty, model.blueprintLayer != .code,
           model.codeFlow == nil, model.livePlateDragCenter == nil, let cam = model.boardCamera {
            GeometryReader { geo in
                CameraTickHost(clock: model.cameraClock) {
                    overlayContent(graph: g, camera: cam, size: geo.size)
                }
            }
            .coordinateSpace(name: Self.boardSpace)
            .onChange(of: model.blueprintWiringFrom) { _, from in
                if from != nil { quickMenuSourceID = nil }
                hoveredWireTargetID = nil
            }
            .onChange(of: model.blueprintEditingEdge) { _, edge in
                if edge != nil { quickMenuSourceID = nil }
            }
            .onChange(of: model.interactionResetTick) { _, _ in
                dragSourceID = nil
                dragCursor = nil
                quickMenuSourceID = nil
                hoveredWireTargetID = nil
                hoveredHandleNodeID = nil
            }
            .onDisappear {
                dragSourceID = nil
                dragCursor = nil
                quickMenuSourceID = nil
                hoveredWireTargetID = nil
            }
        }
    }

    @ViewBuilder
    private func overlayContent(graph g: BlueprintGraph, camera: Camera, size: CGSize) -> some View {
        let positions = Self.projectedNodes(graph: g, model: model, camera: camera, size: size)
        let activeSource = dragSourceID ?? model.blueprintWiringFrom
        let outgoing = Dictionary(grouping: g.edges, by: \.from).mapValues(\.count)
        let incoming = Dictionary(grouping: g.edges, by: \.to).mapValues(\.count)
        let liveCursor: CGPoint? = dragCursor ?? hoveredWireTargetID.flatMap { positions[$0]?.center } ?? model.boardPointerPoint
        let snappedTarget: String? = {
            if let src = dragSourceID, let cursor = dragCursor {
                return Self.nearestTarget(to: cursor, from: src, positions: positions.mapValues(\.center), radius: Self.snapRadius)
            }
            if model.blueprintWiringFrom != nil {
                if let hovered = hoveredWireTargetID, hovered != model.blueprintWiringFrom { return hovered }
                if let src = model.blueprintWiringFrom, let cursor = model.boardPointerPoint {
                    return Self.nearestTarget(to: cursor, from: src, positions: positions.mapValues(\.center), radius: Self.snapRadius)
                }
            }
            return nil
        }()

        ZStack(alignment: .topLeading) {
            // 1. Live rubber-band wire while dragging from a handle OR in click-to-wire mode.
            if let src = activeSource, let fromPt = positions[src]?.center,
               let toPt = snappedTarget.flatMap({ positions[$0]?.center }) ?? liveCursor {
                let roleColor = Color(hex: g.node(src).flatMap { model.shapeCatalog[$0.shapeID]?.color } ?? "")
                BlueprintRubberBandWire(from: fromPt, to: toPt,
                                        color: snappedTarget != nil ? Color(red: 0.30, green: 0.88, blue: 0.58) : roleColor,
                                        snapped: snappedTarget != nil)
                    .allowsHitTesting(false)
            }

            // 2. Target snap rings while wiring (drag or click-to-wire).
            if let src = activeSource {
                let clickWiring = (dragSourceID == nil && model.blueprintWiringFrom != nil)
                ForEach(g.nodes.filter { $0.id != src }, id: \.id) { target in
                    if let pos = positions[target.id] {
                        let isSnapped = (snappedTarget == target.id)
                        let tint = Color(hex: model.shapeCatalog[target.shapeID]?.color ?? "")
                        targetRing(node: target, tint: tint, snapped: isSnapped, interactive: clickWiring)
                            .position(pos.center)
                    }
                }
            }

            // 3. Quick-connect `+` / `→` handles: kept mounted for `dragSourceID` while its DragGesture is active
            //    so SwiftUI never destroys the gesture host mid-drag (which prevented `onEnded` and left the arrow stuck!).
            ForEach(g.nodes, id: \.id) { node in
                let slabID = BlueprintProjection.slabID(node.id)
                let isActiveDragHost = (dragSourceID == node.id)
                let visibleNormally = (activeSource == nil) && Self.shouldShowHandle(
                    for: node.id, slabID: slabID, hoveredBase: hoveredBase,
                    pinnedPlate: pinnedPlate, activePlate: model.activePlateModule,
                    quickMenuSourceID: quickMenuSourceID,
                    outgoingCount: outgoing[node.id] ?? 0,
                    incomingCount: incoming[node.id] ?? 0,
                    totalNodes: g.nodes.count)
                if let pos = positions[node.id], isActiveDragHost || visibleNormally {
                    let roleColor = Color(hex: model.shapeCatalog[node.shapeID]?.color ?? "")
                    connectorHandle(node: node, tint: roleColor, positions: positions.mapValues(\.center))
                        .opacity(isActiveDragHost ? 0.01 : 1.0)
                        .position(pos.handle)
                }
            }

            // 4. Inline wire editor popover anchored near the selected wire's midpoint.
            if let edgeID = model.blueprintEditingEdge, let edge = g.edge(edgeID) {
                let mid = Self.wireMidpoint(edge: edge, model: model, camera: camera, size: size, fallback: positions)
                let clamped = Self.clampPopover(mid, card: CGSize(width: 296, height: 220), in: size)
                BlueprintEdgePopover(model: model, edgeID: edgeID, close: { model.blueprintEditingEdge = nil })
                    .position(clamped)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .uiPresented("Wire Editor", .popover, isPresented: Binding(
            get: { model.blueprintEditingEdge != nil },
            set: { if !$0 { model.blueprintEditingEdge = nil } }
        ))
    }

    @ViewBuilder
    private func connectorHandle(node: BlueprintNode, tint: Color, positions: [String: CGPoint]) -> some View {
        let hovered = (hoveredHandleNodeID == node.id) || (quickMenuSourceID == node.id)
        let menuOpen = Binding<Bool>(
            get: { quickMenuSourceID == node.id },
            set: { if !$0 && quickMenuSourceID == node.id { quickMenuSourceID = nil } }
        )
        ZStack {
            Circle()
                .fill(hovered ? tint.opacity(0.92) : Color.black.opacity(0.72))
                .frame(width: hovered ? 24 : 20, height: hovered ? 24 : 20)
                .overlay(Circle().strokeBorder(hovered ? Color.white.opacity(0.9) : tint.opacity(0.85), lineWidth: 1.5))
                .shadow(color: tint.opacity(hovered ? 0.55 : 0.2), radius: hovered ? 6 : 2)
            Image(systemName: hovered ? "arrow.right" : "plus")
                .font(.system(size: hovered ? 10.5 : 10, weight: .bold))
                .foregroundStyle(hovered ? Color.black : Color.white)
        }
        .contentShape(Circle().inset(by: -6))
        .animation(.easeOut(duration: 0.12), value: hovered)
        .onHover { inside in hoveredHandleNodeID = inside ? node.id : (hoveredHandleNodeID == node.id ? nil : hoveredHandleNodeID) }
        .onTapGesture {
            onDismissCards()
            model.blueprintEditingEdge = nil
            quickMenuSourceID = (quickMenuSourceID == node.id) ? nil : node.id
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.boardSpace))
                .onChanged { value in
                    if dragSourceID == nil {
                        onDismissCards()
                        quickMenuSourceID = nil
                        model.blueprintEditingEdge = nil
                        dragSourceID = node.id
                    }
                    dragCursor = value.location
                }
                .onEnded { value in
                    let src = dragSourceID ?? node.id
                    dragSourceID = nil
                    dragCursor = nil
                    if let target = Self.nearestTarget(to: value.location, from: src, positions: positions, radius: Self.snapRadius) {
                        _ = model.connectBlueprintPart(from: src, to: target)
                    }
                }
        )
        .popover(isPresented: menuOpen, arrowEdge: .trailing) {
            BlueprintQuickConnectPopover(model: model, sourceID: node.id, close: { quickMenuSourceID = nil })
        }
        .help("Drag to another part to connect — or click to connect or add next part")
        .accessibilityLabel("Connect from \(node.name)")
        .pointable("blueprint.handle.\(node.id)")
    }

    @ViewBuilder
    private func targetRing(node: BlueprintNode, tint: Color, snapped: Bool, interactive: Bool) -> some View {
        let ringColor = snapped ? Color(red: 0.30, green: 0.88, blue: 0.58) : tint
        let bodyView = ZStack {
            Circle()
                .fill(ringColor.opacity(snapped ? 0.16 : 0.04))
                .frame(width: snapped ? 66 : 52, height: snapped ? 66 : 52)
            Circle()
                .strokeBorder(ringColor.opacity(snapped ? 0.95 : 0.7),
                              style: StrokeStyle(lineWidth: snapped ? 2.5 : 1.5, dash: snapped ? [] : [5, 4]))
                .frame(width: snapped ? 66 : 52, height: snapped ? 66 : 52)
            if snapped {
                Text("→ Connect to \(node.name)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(ringColor, in: Capsule())
                    .offset(y: -44)
                    .fixedSize()
            }
        }
        .animation(.easeOut(duration: 0.12), value: snapped)

        if interactive {
            Button { _ = model.finishWiring(onSlab: BlueprintProjection.slabID(node.id)) } label: { bodyView }
                .buttonStyle(.plain)
                .onHover { inside in hoveredWireTargetID = inside ? node.id : (hoveredWireTargetID == node.id ? nil : hoveredWireTargetID) }
                .help("Connect wire to \(node.name)")
                .pointable("blueprint.target.\(node.id)")
        } else {
            bodyView.allowsHitTesting(false)
        }
    }

    // MARK: - pure geometry & visibility helpers (unit-tested)

    struct NodeScreenPos: Equatable {
        let center: CGPoint
        let handle: CGPoint
    }

    /// Screen positions of visible blueprint nodes and their right-side connector handles.
    @MainActor
    static func projectedNodes(graph g: BlueprintGraph, model: AppModel, camera: Camera, size: CGSize) -> [String: NodeScreenPos] {
        guard size.width > 1, size.height > 1 else { return [:] }
        let vp = camera.viewProjection(aspect: Float(size.width / size.height))
        let fwd = simd_normalize(camera.target - camera.eye)
        let right = simd_normalize(simd_cross(fwd, SIMD3<Float>(0, 1, 0)))
        let hidden = model.hiddenIslandsForBuild
        let geo = model.islandGeometry()
        var out: [String: NodeScreenPos] = [:]
        for n in g.nodes {
            let slab = BlueprintProjection.slabID(n.id)
            guard !hidden.contains(slab) else { continue }
            let world = model.boardRenderProxy?.focusPoint(forID: slab)
                ?? geo[slab].map { SIMD3($0.center.x, $0.center.y + 3, $0.center.z) }
            guard let world, let center = projectWorldToScreen(world, viewProjection: vp, screenSize: size) else { continue }
            guard center.x > -40, center.x < size.width + 40, center.y > -40, center.y < size.height + 40 else { continue }
            let halfW = geo[slab].map { max(($0.maxX - $0.minX) * 0.36, 4.5) } ?? 4.8
            let rim = projectWorldToScreen(world + right * (halfW + 2.4), viewProjection: vp, screenSize: size)
            out[n.id] = NodeScreenPos(center: center, handle: handlePosition(center: center, rightEdge: rim, viewportWidth: size.width))
        }
        return out
    }

    /// Places the connector handle neatly outside the upper-right shoulder of a shape at any zoom, clamped only to
    /// the viewport so it never collides with component pills tucked beneath the silhouette.
    static func handlePosition(center: CGPoint, rightEdge: CGPoint?, viewportWidth: CGFloat? = nil) -> CGPoint {
        let rawDx = rightEdge.map { $0.x - center.x } ?? 40
        let dx = max(rawDx, 34)
        var x = center.x + dx
        if let vw = viewportWidth { x = min(max(x, 20), max(vw - 20, 20)) }
        return CGPoint(x: x, y: center.y - 6)
    }

    /// Nearest blueprint part (`!= sourceID`) within `radius` screen points of `point`, or nil.
    static func nearestTarget(to point: CGPoint, from sourceID: String, positions: [String: CGPoint], radius: CGFloat = snapRadius) -> String? {
        var best: (id: String, dist: CGFloat)?
        for (id, pos) in positions where id != sourceID {
            let d = hypot(pos.x - point.x, pos.y - point.y)
            guard d <= radius else { continue }
            if best == nil || d < best!.dist { best = (id, d) }
        }
        return best?.id
    }

    /// Show the `+` / `→` handle on hovered, selected, active, or truly unwired orphan parts (never stamping `+`
    /// permanently onto connected terminal Stores/Externals where it would clutter or collide with labels), hiding it
    /// while the part's own `BlueprintCard` is pinned so it never bleeds through the card.
    static func shouldShowHandle(for nodeID: String, slabID: String, hoveredBase: String?, pinnedPlate: String?,
                                 activePlate: String?, quickMenuSourceID: String?, outgoingCount: Int,
                                 incomingCount: Int = 0, totalNodes: Int) -> Bool {
        if quickMenuSourceID == nodeID { return true }
        if pinnedPlate == slabID { return false }
        if hoveredBase == slabID || activePlate == slabID { return true }
        return outgoingCount == 0 && incomingCount == 0 && totalNodes <= 16
    }

    @MainActor
    private static func wireMidpoint(edge: BlueprintEdge, model: AppModel, camera: Camera, size: CGSize,
                                     fallback: [String: NodeScreenPos]) -> CGPoint {
        let vp = camera.viewProjection(aspect: Float(size.width / size.height))
        if let r = model.boardRenderProxy,
           let a = r.focusPoint(forID: BlueprintProjection.slabID(edge.from)),
           let b = r.focusPoint(forID: BlueprintProjection.slabID(edge.to)),
           let top = FlowPaths.arc(from: a, to: b).max(by: { $0.y < $1.y }),
           let pt = projectWorldToScreen(top, viewProjection: vp, screenSize: size) {
            return pt
        }
        if let a = fallback[edge.from]?.center, let b = fallback[edge.to]?.center {
            return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 - 20)
        }
        return CGPoint(x: size.width / 2, y: size.height / 2)
    }

    private static func clampPopover(_ point: CGPoint, card: CGSize, in size: CGSize) -> CGPoint {
        let pad: CGFloat = 14
        let hw = card.width / 2, hh = card.height / 2
        let x = min(max(point.x, pad + hw), max(size.width - pad - hw, pad + hw))
        let y = min(max(point.y, 64 + hh), max(size.height - 96 - hh, 64 + hh))
        return CGPoint(x: x, y: y)
    }
}

// MARK: - live rubber-band curve

private struct BlueprintRubberBandWire: View {
    let from: CGPoint
    let to: CGPoint
    let color: Color
    let snapped: Bool

    var body: some View {
        Canvas { ctx, _ in
            let dx = max(44, abs(to.x - from.x) * 0.45)
            let c1 = CGPoint(x: from.x + dx, y: from.y)
            let c2 = CGPoint(x: to.x - dx, y: to.y)
            var path = Path()
            path.move(to: from)
            path.addCurve(to: to, control1: c1, control2: c2)

            // Soft outer glow + crisp inner wire.
            ctx.stroke(path, with: .color(color.opacity(snapped ? 0.35 : 0.22)),
                       style: StrokeStyle(lineWidth: snapped ? 7 : 5, lineCap: .round))
            ctx.stroke(path, with: .color(color.opacity(0.95)),
                       style: StrokeStyle(lineWidth: snapped ? 2.6 : 2.0, lineCap: .round, dash: snapped ? [] : [7, 5]))

            // Directional arrowhead aligned with the curve's end tangent.
            let tx = to.x - c2.x, ty = to.y - c2.y
            let angle = atan2(ty == 0 && tx == 0 ? to.y - from.y : ty, ty == 0 && tx == 0 ? to.x - from.x : tx)
            let len: CGFloat = 10
            var head = Path()
            head.move(to: to)
            head.addLine(to: CGPoint(x: to.x - len * cos(angle - 0.45), y: to.y - len * sin(angle - 0.45)))
            head.addLine(to: CGPoint(x: to.x - len * cos(angle + 0.45), y: to.y - len * sin(angle + 0.45)))
            head.closeSubpath()
            ctx.fill(head, with: .color(color))
        }
    }
}

// MARK: - 1-click quick-connect & chain-builder popover

/// Opened by clicking a shape's `+` handle: connect to any existing part in 1 click, OR add & wire the next role in 1 click.
struct BlueprintQuickConnectPopover: View {
    @ObservedObject var model: AppModel
    let sourceID: String
    let close: () -> Void

    var body: some View {
        if let g = model.blueprint, let src = g.node(sourceID) {
            let alreadyWired = Set(g.edges.filter { $0.from == sourceID }.map(\.to))
            let existingTargets = g.nodes.filter { $0.id != sourceID && !alreadyWired.contains($0.id) }
            let srcRole = model.shapeCatalog[src.shapeID]

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text(srcRole?.glyph2D ?? "◆").foregroundStyle(Color(hex: srcRole?.color ?? ""))
                    Text("Connect from \(src.name)").font(.headline)
                }

                if !existingTargets.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Connect to existing part").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(existingTargets, id: \.id) { target in
                            let role = model.shapeCatalog[target.shapeID]
                            Button {
                                close()
                                _ = model.connectBlueprintPart(from: sourceID, to: target.id)
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(.secondary)
                                    Text(role?.glyph2D ?? "◆").foregroundStyle(Color(hex: role?.color ?? ""))
                                    Text(target.name).lineLimit(1)
                                    Spacer()
                                    Text(role?.displayName ?? target.shapeID).font(.caption2).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 7).padding(.vertical, 5)
                                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Divider()
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Add & connect next part").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                        ForEach(model.shapeCatalog.ordered, id: \.id) { role in
                            Button {
                                close()
                                _ = model.addAndConnectBlueprintPart(from: sourceID, shapeID: role.id)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(role.glyph2D).font(.system(size: 14)).foregroundStyle(Color(hex: role.color))
                                    Text(role.displayName).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 6)
                                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(hex: role.color).opacity(0.35)))
                            }
                            .buttonStyle(.plain)
                            .help("Add \(role.displayName) and wire \(src.name) → \(role.displayName)")
                        }
                    }
                }
            }
            .padding(12)
            .frame(width: 268)
        }
    }
}

// MARK: - inline wire editor popover (click any wire pill on the board)

struct BlueprintEdgePopover: View {
    @ObservedObject var model: AppModel
    let edgeID: String
    let close: () -> Void

    @State private var label = ""
    @State private var branch = ""
    @State private var errorPolicy = ""
    @State private var kind: BlueprintEdge.Kind = .call
    @State private var loadedEdgeID: String?

    var body: some View {
        if let g = model.blueprint, let e = g.edge(edgeID) {
            let fromNode = g.node(e.from), toNode = g.node(e.to)
            let fromRole = fromNode.flatMap { model.shapeCatalog[$0.shapeID] }
            let toRole = toNode.flatMap { model.shapeCatalog[$0.shapeID] }
            let tint = Color(hex: fromRole?.color ?? "")
            let showBranch = (fromNode?.shapeID == "decision") || !(e.fromPort ?? "").isEmpty

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 5) {
                    Text(fromRole?.glyph2D ?? "◆").foregroundStyle(tint)
                    Text(fromNode?.name ?? e.from).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(.secondary)
                    Text(toRole?.glyph2D ?? "◆").foregroundStyle(Color(hex: toRole?.color ?? ""))
                    Text(toNode?.name ?? e.to).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Button(action: close) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.white.opacity(0.65))
                    }
                    .buttonStyle(.plain).help("Close")
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("What travels").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    TextField("e.g. SignupRequest", text: $label)
                        .textFieldStyle(.roundedBorder).controlSize(.small)
                        .onSubmit { saveAll() }
                        .pointable("blueprintEdge.label")
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Wire kind").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    Picker("", selection: $kind) {
                        Text("Call").tag(BlueprintEdge.Kind.call)
                        Text("Flow").tag(BlueprintEdge.Kind.flow)
                        Text("Feedback").tag(BlueprintEdge.Kind.feedback)
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .onChange(of: kind) { _, newKind in
                        guard loadedEdgeID == edgeID else { return }
                        let current = model.shapeCatalog.kind(of: e, in: g)
                        guard newKind != current else { return }
                        let r = model.blueprintActions.updateBlueprintEdge(["id": edgeID, "kind": newKind.rawValue])
                        if ToolOutcome.isFailure(r) {
                            model.flashInfo(String(r.dropFirst(ToolOutcome.failureMark.count)))
                            kind = current
                        }
                    }
                    .pointable("blueprintEdge.kind")
                }

                if showBranch {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(fromNode?.shapeID == "decision" ? "Branch" : "Output port")
                            .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        TextField(fromNode?.shapeID == "decision" ? "e.g. granted" : "e.g. payload", text: $branch)
                            .textFieldStyle(.roundedBorder).controlSize(.small)
                            .onSubmit { saveAll() }
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("On error").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    TextField("e.g. Show inline error", text: $errorPolicy)
                        .textFieldStyle(.roundedBorder).controlSize(.small)
                        .onSubmit { saveAll() }
                }

                HStack(spacing: 8) {
                    Button("Save") { saveAll(); close() }
                        .keyboardShortcut(.defaultAction).controlSize(.small)
                    Spacer()
                    Button(role: .destructive) {
                        let r = model.blueprintActions.removeBlueprintEdge(["id": edgeID])
                        if ToolOutcome.isFailure(r) { model.flashInfo(String(r.dropFirst(ToolOutcome.failureMark.count))) }
                        close()
                    } label: {
                        Label("Disconnect", systemImage: "scissors")
                    }
                    .controlSize(.small)
                    .pointable("blueprintEdge.disconnect")
                }
            }
            .padding(12)
            .frame(width: 292)
            .background(.black.opacity(0.94), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(0.70)))
            .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
            .onAppear { load(edge: e, in: g) }
            .onChange(of: edgeID) { _, _ in
                if let g2 = model.blueprint, let e2 = g2.edge(edgeID) { load(edge: e2, in: g2) }
            }
        }
    }

    private func load(edge e: BlueprintEdge, in g: BlueprintGraph) {
        loadedEdgeID = nil
        label = e.label
        branch = e.fromPort ?? ""
        errorPolicy = e.errorPolicy ?? ""
        kind = model.shapeCatalog.kind(of: e, in: g)
        loadedEdgeID = e.id
    }

    private func saveAll() {
        guard let e = model.blueprint?.edge(edgeID) else { return }
        var patch: [String: Any] = ["id": edgeID]
        let l = label.trimmingCharacters(in: .whitespaces)
        if l != e.label { patch["label"] = l }
        let b = branch.trimmingCharacters(in: .whitespaces)
        if b != (e.fromPort ?? "") { patch["fromPort"] = b }
        let err = errorPolicy.trimmingCharacters(in: .whitespaces)
        if err != (e.errorPolicy ?? "") { patch["errorPolicy"] = err }
        guard patch.count > 1 else { return }
        let r = model.blueprintActions.updateBlueprintEdge(patch)
        if ToolOutcome.isFailure(r) { model.flashInfo(String(r.dropFirst(ToolOutcome.failureMark.count))) }
    }
}
