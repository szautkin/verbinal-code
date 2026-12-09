// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import SwiftUI

/// Where you are in the drill-down — "World › chrome › browser" — top left of the board, only while focused. Every
/// segment is a way back to that level (the camera flies to where it was entered); Esc steps out one (Norman: the map
/// says "you are here" and every road home is visible; NN/g #1 and #3).
struct FocusBreadcrumb: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let crumbs = model.focusCrumbs
        if !crumbs.isEmpty {
            HStack(spacing: 4) {
                ForEach(Array(crumbs.enumerated()), id: \.offset) { i, crumb in
                    if i > 0 {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.45))
                            .accessibilityHidden(true)
                    }
                    segment(i, current: i == crumbs.count - 1, help: help(crumb)) {
                        HStack(spacing: 4) {
                            switch crumb.kind {
                            case .world: Image(systemName: "globe")
                            case .dissected: Image(systemName: "scissors")
                            case .district: Image(systemName: "folder")
                            case .island: EmptyView()
                            }
                            Text(crumb.name).lineLimit(1)
                        }
                    }
                }
                if let island = model.dissectedIsland {
                    if model.islandsBeingRead.contains(island) {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("reading…").foregroundStyle(.white.opacity(0.7))
                        }
                        .padding(.leading, 4)
                        .help("Reading this island's files — its functions and calls arrive when done")
                        .accessibilityElement(children: .combine)
                    }
                    explodeToggle
                }
                Text("Esc").font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.25)))
                    .help("Esc steps out one level")
                    .padding(.leading, 4)
            }
            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
            .padding(.horizontal, 10).frame(height: 28)
            .background(.black.opacity(0.62), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.15)))
            .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.focusBreadcrumbFrame = $0 }
            .onDisappear { model.focusBreadcrumbFrame = nil }
            .pointableArea("board.breadcrumb", label: "Where you are")
            .transition(.opacity)
        }
    }

    /// Explode: the dissected island's districts apart, each on its own plate — or back together. Lit while apart.
    private var explodeToggle: some View {
        let on = model.explodeDissection
        return Button { model.setExplodeDissection(!on) } label: {
            Label(on ? "Apart" : "Explode", systemImage: on ? "square.grid.3x3.middle.filled" : "square.grid.3x3")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(on ? Color.cyan : Color.white.opacity(0.85))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(on ? Color.cyan.opacity(0.18) : Color.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.leading, 6)
        .help(on ? "Put the districts back together" : "Explode — set each district out on its own plate")
        .accessibilityLabel("Explode districts").accessibilityValue(on ? "on" : "off")
        .accessibilityAddTraits(on ? .isSelected : [])
        .pointable("board.breadcrumb.explode")
    }

    private func help(_ c: FocusStep.Crumb) -> String {
        switch c.kind {
        case .world: return "Back to the whole world"
        case .island: return "Back to the island, put together"
        case .dissected: return "Back to the dissected island"
        case .district: return "Back to this district"
        }
    }

    @ViewBuilder private func segment<L: View>(_ i: Int, current: Bool, help: String, @ViewBuilder _ label: () -> L) -> some View {
        Button { model.goToCrumb(i) } label: {
            label().foregroundStyle(current ? Color.cyan : Color.white.opacity(0.85))
        }
        .buttonStyle(.plain)
        .disabled(current)
        .help(current ? "You are here" : help)
        .pointable("board.breadcrumb.\(i)")
    }
}
