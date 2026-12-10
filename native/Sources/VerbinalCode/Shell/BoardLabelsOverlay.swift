// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import SwiftUI
import simd

/// The board's names, drawn over it (QA-06): each sky channel, package and well-connected file shows its name once
/// it is big enough on screen to be worth one — no hover needed, never two names on top of each other, and the
/// board's own chrome (the status column, the minimap) kept clear. Real text, so it is crisp at any zoom and an
/// assistant reads it through the accessibility tree like the person reads it on screen. Read-only: it never takes
/// a click meant for the board.
/// Shared lightweight host observing ONLY `AppModel.CameraOverlayClock` so camera-projected overlays re-layout at
/// ~30 Hz during active orbit/zoom/flight and drop to 0 Hz (0% CPU) when the camera rests.
struct CameraTickHost<Content: View>: View {
    @ObservedObject var clock: AppModel.CameraOverlayClock
    @ViewBuilder let content: () -> Content

    var body: some View {
        let _ = clock.tick
        content()
    }
}

struct BoardLabelsOverlay: View {
    @ObservedObject var model: AppModel
    var hoveredBase: String? = nil
    var pinnedPlate: String? = nil
    /// An island's pill was clicked: pin its card, as a click on its plate does.
    var onPinIsland: (String) -> Void = { _ in }
    /// The pointer is over an island's pill (nil: it left): show its card, as hovering its plate does.
    var onHoverIsland: (String?) -> Void = { _ in }
    /// A blueprint wire's midpoint pill was clicked: open the inline wire editor.
    var onSelectBlueprintEdge: (String) -> Void = { _ in }
    /// A container district header badge was clicked: toggle C4 Level 1 (collapsed) ↔ Level 2 (expanded).
    var onToggleContainer: (String) -> Void = { _ in }

    var body: some View {
        let lit = Self.stepIslands(model)
        let focusedSlab = hoveredBase ?? pinnedPlate ?? model.activePlateModule
        let staged = BoardLabels.onStage(model.boardLabelAnchors, island: model.dissectedIsland, footprint: model.stageFootprint,
                                         district: model.focusedDistrict, stageDistrict: model.stageDistrict)
        let rawNames = model.showBoardNames ? Self.stepFirst(BoardLabels.spotlit(staged, files: model.codeFlow?.spotlight), lit) : []
        let names = Self.visibleNameAnchors(rawNames,
                                            isBlueprintActive: model.isBlueprintVisible,
                                            isCodeFlow: model.codeFlow != nil,
                                            showContainers: model.showBlueprintContainerLabels,
                                            showComponents: model.showBlueprintComponentLabels,
                                            focusedSlab: focusedSlab)
        let flow = Self.visibleFlowAnchors(model.flowLabelAnchors, graph: model.blueprint,
                                           isCodeFlow: model.codeFlow != nil,
                                           showAllWireLabels: model.showBlueprintWireLabels,
                                           focusedSlab: focusedSlab,
                                           editingEdgeID: model.blueprintEditingEdge)
        let anchors = Self.orderedAnchors(flow: flow, names: names, isCodeFlow: model.codeFlow != nil)
        if !anchors.isEmpty, let camera = model.boardCamera {
            GeometryReader { geo in
                CameraTickHost(clock: model.cameraClock) {
                    let origin = geo.frame(in: .global).origin
                    // The bar, the key, the status column (its stack of pills reaches ~200 pt down on a huge repo — names slid
                    // under the agent's snackbar and the scale banner) and the viewport panel: names keep clear of them all.
                    let bar = [model.walkThroughBarFrame, model.boardKeyFrame, model.statusColumnFrame, model.fitButtonFrame,
                               model.focusBreadcrumbFrame].compactMap { $0 }
                        .map { $0.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -8, dy: -8) }
                    let placed = Self.placed(anchors, plates: model.boardLabelPlates, camera: camera, viewport: geo.size, avoid: bar)
                    ZStack(alignment: .topLeading) {
                        ForEach(placed, id: \.anchor.id) { p in
                            label(p.anchor, faded: lit.map { !$0.contains(Self.islandKey(p.anchor)) } ?? false)
                                .position(x: p.rect.midX, y: p.rect.midY)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                }
            }
        }
    }

    /// A name: read-only, never taking a click meant for the board — except an island's pill (opens its card) and a
    /// blueprint wire's pill (opens the inline wire editor to rename, change kind, or disconnect).
    @ViewBuilder private func label(_ a: BoardLabelAnchor, faded: Bool) -> some View {
        if a.kind == .container, let cid = BlueprintProjection.containerID(ofKey: a.id) {
            Button { onToggleContainer(cid) } label: { Self.containerBadge(a) }
                .buttonStyle(.plain)
                .contextMenu { containerContextMenu(cid) }
                .help(a.alert
                      ? "Expand \(a.text) to inspect its internal architecture (right-click for Foundation options)"
                      : "Collapse \(a.text) to high-level system overview (right-click for Foundation options)")
                .pointable("blueprint.container.\(cid)")
        } else if a.kind == .island {
            let key = Self.islandKey(a)
            Button { onPinIsland(key) } label: { Self.pill(a) }
                .buttonStyle(.plain)
                .opacity(faded ? 0.45 : 1)   // under a walk-through's spotlight, the islands it isn't about recede
                .onHover { inside in onHoverIsland(inside ? key : nil) }
                .contextMenu {
                    if let nid = BlueprintProjection.nodeID(ofSlab: key) {
                        blueprintNodeContextMenu(nid, slabKey: key)
                    }
                }
                .help("\(a.text) — click for its card · right-click for Foundation & Style")
                .pointable("island.\(key)", opens: "Island Card")   // open_ui pins its card, as the click does (QA4 phase 0)
        } else if a.kind == .flow, let edgeID = Self.blueprintEdgeID(a) {
            if model.blueprintEditingEdge != edgeID {
                Button { onSelectBlueprintEdge(edgeID) } label: { Self.pill(a, interactiveWire: true) }
                    .buttonStyle(.plain)
                    .help("Edit wire — rename what travels, change kind, or disconnect")
                    .pointable("blueprint.wire.\(edgeID)", opens: "Wire Editor")
            }
        } else {
            Self.pill(a).allowsHitTesting(false)
        }
    }

    @ViewBuilder private func containerContextMenu(_ cid: String) -> some View {
        if let c = model.blueprint?.container(cid) {
            Button(c.collapsed ? "Expand “\(c.name)” (Detailed)" : "Collapse “\(c.name)” (Overview)") {
                model.toggleBlueprintContainer(cid)
            }
            Button("Customize Foundation…") {
                model.blueprintCustomizeTarget = .container(cid)
            }
            Menu("Add Piece Here") {
                ForEach(model.shapeCatalog.ordered, id: \.id) { r in
                    Button("\(r.glyph2D) \(r.displayName)") {
                        _ = model.addBlueprintPart(r.id, intoContainer: cid)
                    }
                }
            }
            Divider()
            Button("Focus “\(c.name)”") {
                model.focusPlate(BlueprintProjection.containerKey(cid), fit: true)
            }
            Divider()
            Button("Remove Foundation (Keep Pieces)", role: .destructive) {
                model.removeBlueprintContainer(cid)
            }
        }
    }

    @ViewBuilder private func blueprintNodeContextMenu(_ nid: String, slabKey: String) -> some View {
        if let n = model.blueprint?.node(nid) {
            let containers = (model.blueprint?.containers ?? []).sorted { ($0.order, $0.id) < ($1.order, $1.id) }
            Menu("Foundation Group") {
                ForEach(containers, id: \.id) { c in
                    Button {
                        model.assignBlueprintNode(nid, toContainer: c.id)
                    } label: {
                        Label(c.name, systemImage: n.container == c.id ? "checkmark" : "square.stack.3d.up")
                    }
                }
                if !containers.isEmpty { Divider() }
                Button {
                    model.assignBlueprintNode(nid, toContainer: nil)
                } label: {
                    Label("Free-floating (No Foundation)", systemImage: n.container == nil ? "checkmark" : "circle.dashed")
                }
                Button {
                    _ = model.createBlueprintContainer(aroundNode: nid)
                } label: {
                    Label("New Foundation Around Piece…", systemImage: "plus.rectangle.on.rectangle")
                }
            }
            Button("Customize Piece…") {
                model.blueprintCustomizeTarget = .node(nid)
            }
            Button("Inspect Card") {
                model.blueprintPinRequest = slabKey
            }
            Button("Wire from “\(n.name)”…") {
                model.blueprintWiringFrom = nid
            }
            Divider()
            Button("Focus “\(n.name)”") {
                model.focusPlate(slabKey, fit: true)
            }
        }
    }

    static func blueprintEdgeID(_ a: BoardLabelAnchor) -> String? {
        a.id.hasPrefix("bpwire:") ? String(a.id.dropFirst(7)) : nil
    }

    /// Filters board name anchors (C4 container headers & blueprint component pills) strictly by the user's independent
    /// High-Level (`showContainers`) and Components (`showComponents`) switches — OFF always means OFF.
    static func visibleNameAnchors(_ names: [BoardLabelAnchor], isBlueprintActive: Bool, isCodeFlow: Bool,
                                   showContainers: Bool, showComponents: Bool, focusedSlab: String? = nil) -> [BoardLabelAnchor] {
        _ = focusedSlab
        guard isBlueprintActive, !isCodeFlow else { return names }
        return names.filter { a in
            if a.kind == .container { return showContainers }
            if a.kind == .island {
                let key = islandKey(a)
                if BlueprintProjection.nodeID(ofSlab: key) != nil {
                    return showComponents
                }
            }
            return true
        }
    }

    /// Filters blueprint wire pills strictly by the Connections (`showAllWireLabels`) switch — OFF always means OFF
    /// (except while actively editing a specific wire's inline editor, or during a CodeFlow walkthrough).
    static func visibleFlowAnchors(_ flow: [BoardLabelAnchor], graph: BlueprintGraph?, isCodeFlow: Bool,
                                   showAllWireLabels: Bool, focusedSlab: String? = nil, editingEdgeID: String?) -> [BoardLabelAnchor] {
        _ = graph; _ = focusedSlab
        if isCodeFlow || showAllWireLabels { return flow }
        return flow.filter { a in
            if a.id.hasPrefix("bpcontainerwire:") { return false }
            guard let edgeID = blueprintEdgeID(a) else { return true }
            return edgeID == editingEdgeID
        }
    }

    /// Precedence order for board labels: container headers ALWAYS lead; during a CodeFlow walkthrough, hop labels
    /// follow; in Blueprint overview, component names (nouns) outrank wire labels (verbs).
    static func orderedAnchors(flow: [BoardLabelAnchor], names: [BoardLabelAnchor], isCodeFlow: Bool) -> [BoardLabelAnchor] {
        let containers = names.filter { $0.kind == .container }
        let rest = names.filter { $0.kind != .container }
        if isCodeFlow { return containers + flow + rest }
        let islands = rest.filter { $0.kind == .island }
        let other = rest.filter { $0.kind != .island }
        return containers + islands + flow + other
    }

    /// Under a walk-through's spotlight, the step's own islands are named before the others (they win a contested spot).
    static func stepFirst(_ anchors: [BoardLabelAnchor], _ lit: Set<String>?) -> [BoardLabelAnchor] {
        guard let lit else { return anchors }
        let mine = anchors.filter { $0.kind == .island && lit.contains(islandKey($0)) }
        return mine + anchors.filter { !($0.kind == .island && lit.contains(islandKey($0))) }
    }

    static func islandKey(_ a: BoardLabelAnchor) -> String { a.id.hasPrefix("island:") ? String(a.id.dropFirst(7)) : a.id }

    /// The islands a walk-through step is about (nil: no spotlight) — their pills stay at full strength.
    static func stepIslands(_ model: AppModel) -> Set<String>? {
        guard let files = model.codeFlow?.spotlight else { return nil }
        let byFile = model.basesMode ? model.effectivePartition.keyByFile : [:]
        return Set(files.compactMap { model.basesMode ? byFile[$0] : ParadigmClassifier.module(of: $0) })
    }

    /// The board's chrome a name must not cover: the status column at the top and the minimap at the bottom left.
    static func chrome(in viewport: CGSize, minimapSide: CGFloat? = nil) -> [CGRect] {
        let mapBox = minimapSide.map { $0 > 0 ? $0 + 28 : 0 }
            ?? (viewport.width < BoardChromeLayout.compactMinimapThreshold ? 60 : (viewport.width < BoardChromeLayout.fullMinimapThreshold ? 140 : 184))
        var rects = [CGRect(x: viewport.width / 2 - 220, y: 0, width: 440, height: 56)]
        if mapBox > 0 {
            rects.append(CGRect(x: 0, y: viewport.height - mapBox - 16, width: mapBox, height: mapBox + 16))
        }
        return rects
    }

    static func placed(_ anchors: [BoardLabelAnchor], plates: [BoardLabels.Plate], camera: Camera,
                       viewport: CGSize, avoid extra: [CGRect] = []) -> [BoardLabels.Placed] {
        guard viewport.width > 1, viewport.height > 1 else { return [] }
        let vp = camera.viewProjection(aspect: Float(viewport.width / viewport.height))
        let fwd = simd_normalize(camera.target - camera.eye)
        let right = simd_normalize(simd_cross(fwd, SIMD3<Float>(0, 1, 0)))
        func project(_ p: SIMD3<Float>) -> CGPoint? {
            let c = vp * SIMD4<Float>(p.x, p.y, p.z, 1)
            guard c.w > 0.01 else { return nil }
            return CGPoint(x: CGFloat(c.x / c.w * 0.5 + 0.5) * viewport.width, y: CGFloat(0.5 - c.y / c.w * 0.5) * viewport.height)
        }
        // Fast camera-frustum pre-filter: drop off-screen anchors before collision sorting (cuts SwiftUI work on large worlds).
        let inView: [BoardLabelAnchor] = anchors.count <= 24 ? anchors : anchors.filter { a in
            let c = vp * SIMD4<Float>(a.point.x, a.point.y, a.point.z, 1)
            guard c.w > 0.01 else { return false }
            let nx = c.x / c.w, ny = c.y / c.w
            return nx >= -1.25 && nx <= 1.25 && ny >= -1.25 && ny <= 1.25
        }
        return BoardLabels.place(inView, viewport: viewport, avoid: chrome(in: viewport) + extra, eye: camera.eye, plates: plates,
                                 project: project,
                                 pointsPerUnit: { p in
                                     guard let a = project(p), let b = project(p + right) else { return 0 }
                                     return hypot(b.x - a.x, b.y - a.y)
                                 })
    }

    /// Architectural district header badge for a `BlueprintContainer` (e.g. `FRONTEND · React + TypeScript SPA`).
    /// Includes a subtle move-grip signifier + clear collapse/expand affordance chevron.
    @ViewBuilder static func containerBadge(_ a: BoardLabelAnchor) -> some View {
        let accent: Color = a.tint.map { Color(red: Double($0.x), green: Double($0.y), blue: Double($0.z)) } ?? .accentColor
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.36))
                .accessibilityHidden(true)
            Capsule().fill(accent).frame(width: 3, height: 12).accessibilityHidden(true)
            Text(a.text)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .tracking(0.8)
                .foregroundStyle(.white)
                .lineLimit(1)
            if let d = a.detail, !d.isEmpty {
                Text("· " + d)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
            }
            Image(systemName: a.alert ? "chevron.down.circle.fill" : "chevron.up.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(accent.opacity(0.95))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10).frame(height: 24)
        .background(Color(red: 0.08, green: 0.10, blue: 0.14).opacity(0.90), in: Capsule())
        .overlay(Capsule().strokeBorder(accent.opacity(0.65), lineWidth: 1))
        .shadow(color: .black.opacity(0.34), radius: 5, y: 2)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spoken(a))
    }

    @ViewBuilder static func pill(_ a: BoardLabelAnchor, interactiveWire: Bool = false) -> some View {
        let unnamedWire = interactiveWire && a.text == "name wire…"
        let wireBg: Color = a.tint.map { Color(red: Double($0.x), green: Double($0.y), blue: Double($0.z)) } ?? .accentColor
        HStack(spacing: 4) {
            switch a.kind {
            case .container: EmptyView()
            case .flow:
                Image(systemName: unnamedWire ? "pencil.circle" : "arrow.right.circle.fill").accessibilityHidden(true)
            case .island:   // the island's own colour, and a red mark when it reaches where a rule forbids
                Circle().fill(a.tint.map { Color(red: Double($0.x), green: Double($0.y), blue: Double($0.z)) } ?? .gray)
                    .frame(width: 8, height: 8)
                    .overlay(alignment: .topTrailing) {
                        if a.alert { Circle().fill(Color.red).frame(width: 5, height: 5).offset(x: 2, y: -2) }
                    }
                    .accessibilityHidden(true)
            case .district: Image(systemName: "folder").accessibilityHidden(true)
            case .channel: Image(systemName: "antenna.radiowaves.left.and.right").accessibilityHidden(true)
            case .package: Image(systemName: "shippingbox").accessibilityHidden(true)
            case .file: EmptyView()
            }
            Text(a.kind == .flow && !unnamedWire ? FlowText.styled(a.text) : AttributedString(a.text))
                .italic(unnamedWire)
                .lineLimit(1)   // a hop's `name` as code
            if let d = a.detail, !d.isEmpty {
                Text("· " + d).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
            }
        }
        .font(.system(size: 11, weight: .semibold, design: .rounded))
        .foregroundStyle(unnamedWire ? Color.white.opacity(0.75) : (a.kind == .file ? Color.white : Color.white.opacity(0.92)))
        .padding(.horizontal, 7).frame(height: 19)
        .background(
            interactiveWire
                ? AnyShapeStyle(unnamedWire ? Color.black.opacity(0.55) : wireBg.opacity(0.84))
                : (a.kind == .flow ? AnyShapeStyle(Color.accentColor.opacity(0.85)) : AnyShapeStyle(.black.opacity(a.kind == .file ? 0.5 : 0.62))),
            in: Capsule()
        )
        .overlay {
            if interactiveWire {
                Capsule().strokeBorder(unnamedWire ? wireBg.opacity(0.65) : Color.white.opacity(0.28),
                                       style: StrokeStyle(lineWidth: 1, dash: unnamedWire ? [3, 2] : []))
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spoken(a))
    }

    /// What a pill says aloud — an island's numbers and its rule break too (its dots are colour alone).
    static func spoken(_ a: BoardLabelAnchor) -> String {
        switch a.kind {
        case .container:
            var t = "\(a.text) container"
            if let d = a.detail { t += ", " + d }
            t += a.alert ? ", collapsed" : ", expanded"
            return t
        case .district: return "\(a.text) folder" + (a.detail.map { ", " + $0 } ?? "")
        case .channel: return "\(a.text) channel"
        case .package: return "\(a.text) package"
        case .flow:
            if blueprintEdgeID(a) != nil {
                return a.text == "name wire…" ? "Unnamed wire — click to edit" : "\(FlowText.plain(a.text)) wire — click to edit"
            }
            return "\(FlowText.plain(a.text)) travels here"
        case .file: return a.text
        case .island:
            var t = a.text
            if let d = a.detail { t += ", " + d }
            if a.alert { t += ", breaks a dependency rule" }
            return t
        }
    }
}
