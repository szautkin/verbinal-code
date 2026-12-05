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
struct BoardLabelsOverlay: View {
    @ObservedObject var model: AppModel
    /// An island's pill was clicked: pin its card, as a click on its plate does.
    var onPinIsland: (String) -> Void = { _ in }
    /// The pointer is over an island's pill (nil: it left): show its card, as hovering its plate does.
    var onHoverIsland: (String?) -> Void = { _ in }
    /// A blueprint wire's midpoint pill was clicked: open the inline wire editor.
    var onSelectBlueprintEdge: (String) -> Void = { _ in }

    var body: some View {
        let lit = Self.stepIslands(model)
        let names = model.showBoardNames ? Self.stepFirst(BoardLabels.spotlit(model.boardLabelAnchors, files: model.codeFlow?.spotlight), lit) : []
        let anchors = model.flowLabelAnchors + names   // a flow's hops first
        if !anchors.isEmpty, let camera = model.boardCamera {
            GeometryReader { geo in
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
                    let origin = geo.frame(in: .global).origin
                    let bar = [model.walkThroughBarFrame, model.boardKeyFrame].compactMap { $0 }   // the bar and the key: names keep clear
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
        if a.kind == .island {
            let key = Self.islandKey(a)
            Button { onPinIsland(key) } label: { Self.pill(a) }
                .buttonStyle(.plain)
                .opacity(faded ? 0.45 : 1)   // under a walk-through's spotlight, the islands it isn't about recede
                .onHover { inside in onHoverIsland(inside ? key : nil) }
                .help("\(a.text) — click for its card")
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

    static func blueprintEdgeID(_ a: BoardLabelAnchor) -> String? {
        a.id.hasPrefix("bpwire:") ? String(a.id.dropFirst(7)) : nil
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
    static func chrome(in viewport: CGSize) -> [CGRect] {
        [CGRect(x: viewport.width / 2 - 220, y: 0, width: 440, height: 56),
         CGRect(x: 0, y: viewport.height - 236, width: 248, height: 236)]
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
        return BoardLabels.place(anchors, viewport: viewport, avoid: chrome(in: viewport) + extra, eye: camera.eye, plates: plates,
                                 project: project,
                                 pointsPerUnit: { p in
                                     guard let a = project(p), let b = project(p + right) else { return 0 }
                                     return hypot(b.x - a.x, b.y - a.y)
                                 })
    }

    @ViewBuilder static func pill(_ a: BoardLabelAnchor, interactiveWire: Bool = false) -> some View {
        let unnamedWire = interactiveWire && a.text == "name wire…"
        let wireBg: Color = a.tint.map { Color(red: Double($0.x), green: Double($0.y), blue: Double($0.z)) } ?? .accentColor
        HStack(spacing: 4) {
            switch a.kind {
            case .flow:
                Image(systemName: unnamedWire ? "pencil.circle" : "arrow.right.circle.fill").accessibilityHidden(true)
            case .island:   // the island's own colour, and a red mark when it reaches where a rule forbids
                Circle().fill(a.tint.map { Color(red: Double($0.x), green: Double($0.y), blue: Double($0.z)) } ?? .gray)
                    .frame(width: 8, height: 8)
                    .overlay(alignment: .topTrailing) {
                        if a.alert { Circle().fill(Color.red).frame(width: 5, height: 5).offset(x: 2, y: -2) }
                    }
                    .accessibilityHidden(true)
            case .channel: Image(systemName: "antenna.radiowaves.left.and.right").accessibilityHidden(true)
            case .package: Image(systemName: "shippingbox").accessibilityHidden(true)
            case .file: EmptyView()
            }
            Text(a.kind == .flow && !unnamedWire ? FlowText.styled(a.text) : AttributedString(a.text))
                .italic(unnamedWire)
                .lineLimit(1)   // a hop's `name` as code
            if let d = a.detail {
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
