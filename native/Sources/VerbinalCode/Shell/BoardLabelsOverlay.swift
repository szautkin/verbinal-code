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

    var body: some View {
        let names = model.showBoardNames ? BoardLabels.spotlit(model.boardLabelAnchors, files: model.codeFlow?.spotlight) : []
        let anchors = model.flowLabelAnchors + names   // a flow's hops first
        if !anchors.isEmpty, let camera = model.boardCamera {
            GeometryReader { geo in
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
                    let origin = geo.frame(in: .global).origin
                    let bar = model.walkThroughBarFrame.map { [$0.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -8, dy: -8)] } ?? []
                    let placed = Self.placed(anchors, plates: model.boardLabelPlates, camera: camera, viewport: geo.size, avoid: bar)
                    ZStack(alignment: .topLeading) {
                        ForEach(placed, id: \.anchor.id) { p in
                            Self.pill(p.anchor).position(x: p.rect.midX, y: p.rect.midY)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                }
            }
            .allowsHitTesting(false)
        }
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

    @ViewBuilder static func pill(_ a: BoardLabelAnchor) -> some View {
        HStack(spacing: 4) {
            switch a.kind {
            case .flow: Image(systemName: "arrow.right.circle.fill").accessibilityHidden(true)
            case .channel: Image(systemName: "antenna.radiowaves.left.and.right").accessibilityHidden(true)
            case .package: Image(systemName: "shippingbox").accessibilityHidden(true)
            case .file: EmptyView()
            }
            Text(a.kind == .flow ? FlowText.styled(a.text) : AttributedString(a.text)).lineLimit(1)   // a hop's `name` as code
        }
        .font(.system(size: 11, weight: .semibold, design: .rounded))
        .foregroundStyle(a.kind == .file ? Color.white : Color.white.opacity(0.9))
        .padding(.horizontal, 7).frame(height: 19)
        .background(a.kind == .flow ? AnyShapeStyle(Color.accentColor.opacity(0.85)) : AnyShapeStyle(.black.opacity(a.kind == .file ? 0.5 : 0.62)),
                    in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(a.kind == .channel ? "\(a.text) channel" : a.kind == .package ? "\(a.text) package"
                            : a.kind == .flow ? "\(a.text) travels here" : a.text)
    }
}
