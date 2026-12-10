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
        if !model.focusCrumbs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                bar
                if let step = model.focusPath.last, step.level == .district, let sum = step.summary {
                    districtPanel(step, sum).transition(.opacity)
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.focusBreadcrumbFrame = $0 }
            .onDisappear { model.focusBreadcrumbFrame = nil }
        }
    }

    /// The focused district's numbers and its landmarks — each a click from its code (NN/g #6: recognition, not recall).
    private func districtPanel(_ step: FocusStep, _ sum: DistrictSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(step.path ?? step.name).font(.system(size: 11, weight: .semibold, design: .monospaced)).lineLimit(1)
                    .truncationMode(.head)
                if let p = step.path, model.districtsBeingRead.contains(p) {
                    ProgressView().controlSize(.mini)
                    Text("reading…").foregroundStyle(.white.opacity(0.7))
                }
            }
            HStack(spacing: 8) {
                Text("\(sum.files.formatted()) files")
                Text("\(Self.lines(sum.loc)) lines")
                if sum.changed > 0 { Text("\(sum.changed.formatted()) changed").foregroundStyle(Color.orange) }
            }
            .foregroundStyle(.white.opacity(0.75))
            if !sum.landmarks.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "building.2").foregroundStyle(.white.opacity(0.5)).accessibilityHidden(true)
                    ForEach(sum.landmarks, id: \.self) { path in
                        Button((path as NSString).lastPathComponent) { model.openNodeInCode(NodeID.file(path)) }
                            .buttonStyle(.plain).foregroundStyle(Color.cyan)
                            .lineLimit(1).truncationMode(.middle)
                            .help("Open \(path) — one of its biggest files")
                            .pointable("board.breadcrumb.landmark")
                    }
                }
            }
            Text(step.dissected && step.exploded ? "Its folders are apart — double-click one to go in · Esc puts it back"
                 : step.dissected ? "On the stage — Explode takes it apart · Esc puts it back"
                 : "Click a neighbourhood to go in · double-click to dissect it · Esc steps out")
                .foregroundStyle(.white.opacity(0.45))
        }
        .font(.system(size: 11, design: .rounded))
        .frame(maxWidth: Self.panelMaxWidth, alignment: .leading)   // long landmark names truncate, not widen it
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.12)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("District \(step.name)")
    }

    static func lines(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000) : n >= 10_000 ? String(format: "%.0fk", Double(n) / 1_000) : n.formatted()
    }

    static let panelMaxWidth: CGFloat = 360
    /// Past this many crumbs the middle folds into "…" (a menu of the levels it holds): the trail stays one short line
    /// however deep the drill-down goes — the world and the island first, where you are last (NN/g: a breadcrumb shows
    /// the way home; a long one truncates its middle, never its ends).
    static let maxCrumbs = 7

    /// The crumbs shown: all of them, or the first two, the fold, and the last four (`folded`: the indices in the fold).
    static func shown(_ count: Int) -> (indices: [Int], folded: [Int]) {
        guard count > maxCrumbs else { return (Array(0..<count), []) }
        let tail = Array((count - 4)..<count)
        return ([0, 1] + tail, Array(2..<(count - 4)))
    }

    private var bar: some View {
        let crumbs = model.focusCrumbs
        let (indices, folded) = Self.shown(crumbs.count)
        return HStack(spacing: 4) {
                ForEach(indices, id: \.self) { i in
                    let crumb = crumbs[i]
                    if i > 0 {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.45))
                            .accessibilityHidden(true)
                    }
                    if !folded.isEmpty, i == indices[2] {   // the fold, before the tail
                        foldMenu(folded, crumbs)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.45))
                            .accessibilityHidden(true)
                    }
                    segment(i, current: i == crumbs.count - 1, help: help(crumb)) {
                        HStack(spacing: 4) {
                            switch crumb.kind {
                            case .world: Image(systemName: "globe")
                            case .dissected: Image(systemName: "scissors").accessibilityLabel("dissected, on the stage")
                            case .district: Image(systemName: "folder")
                            case .island: EmptyView()
                            }
                            if !crumb.name.isEmpty { Text(crumb.name).lineLimit(1) }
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
            .pointableArea("board.breadcrumb", label: "Where you are")
            .transition(.opacity)
    }

    /// Explode: the stage's districts apart, each on its own plate — or back together; the stage is the dissected district,
    /// else the island (the same control at every level). Lit while apart.
    private var explodeToggle: some View {
        let on = model.explodeAtStage
        return Button { model.setExplodeAtStage(!on) } label: {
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

    /// The folded middle of a deep trail: each level it holds, a click away — a district goes back to it as the stage
    /// when it was (its scissors crumb follows it).
    private func foldMenu(_ folded: [Int], _ crumbs: [FocusStep.Crumb]) -> some View {
        Menu {
            ForEach(folded.filter { !crumbs[$0].name.isEmpty && crumbs[$0].kind != .dissected }, id: \.self) { i in
                let staged = i + 1 < crumbs.count && crumbs[i + 1].kind == .dissected
                Button(crumbs[i].name + (staged ? " — on the stage" : "")) { model.goToCrumb(staged ? i + 1 : i) }
            }
        } label: {
            Text("…").foregroundStyle(.white.opacity(0.85))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("The levels in between — go back to one")
        .accessibilityLabel("More levels")
        .pointable("board.breadcrumb.more")
    }

    private func help(_ c: FocusStep.Crumb) -> String {
        switch c.kind {
        case .world: return "Back to the whole world"
        case .island: return "Back to the island, put together"
        case .dissected: return "Back to it, on the stage"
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
