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
        if !model.focusPath.isEmpty {
            HStack(spacing: 4) {
                segment(depth: 0) { Label("World", systemImage: "globe").labelStyle(.titleAndIcon) }
                ForEach(Array(model.focusPath.enumerated()), id: \.offset) { i, step in
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.45))
                        .accessibilityHidden(true)
                    let current = i == model.focusPath.count - 1
                    segment(depth: i + 1, current: current) {
                        HStack(spacing: 4) {
                            if step.level == .district { Image(systemName: "folder") }
                            Text(step.name).lineLimit(1)
                            if step.dissected { Image(systemName: "scissors").font(.system(size: 9)).accessibilityLabel("dissected") }
                        }
                    }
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

    @ViewBuilder private func segment<L: View>(depth: Int, current: Bool = false, @ViewBuilder _ label: () -> L) -> some View {
        Button { model.stepOut(toDepth: depth) } label: {
            label().foregroundStyle(current ? Color.cyan : Color.white.opacity(0.85))
        }
        .buttonStyle(.plain)
        .disabled(current)
        .help(current ? "You are here" : "Back to this level")
        .pointable("board.breadcrumb.\(depth)")
    }
}
