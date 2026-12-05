// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import SwiftUI

extension GitGlowStyle {
    func swatch(_ c: GitChange) -> Color { let v = color(c); return Color(red: Double(v.x), green: Double(v.y), blue: Double(v.z)) }
}

/// The git glow's legend on the board (GIT-03): what is in flight, counted, in the glow's own colours — so the glow
/// reads as information, not decoration, and the counts say it in words too. Shown while the glow is on and the
/// working tree has changes; read-only.
struct GitGlowLegendPill: View {
    @ObservedObject var model: AppModel
    @State private var open = false

    var body: some View {
        let w = model.gitWorking, style = model.gitGlow
        let changed = w.count(.unstaged) + w.count(.partial), staged = w.count(.staged) + w.count(.partial)
        let new = w.count(.untracked), skipped = w.count(.skipped)
        if style.enabled, !w.isEmpty, model.highlightedFiles.isEmpty {
            Button { open.toggle() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary)
                    if changed > 0, style.showUnstaged { item(changed, "changed", style.swatch(.unstaged)) }
                    if staged > 0, style.showStaged { item(staged, "staged", style.swatch(.staged)) }
                    if new > 0, style.showUntracked { item(new, "new", style.swatch(.untracked)) }
                    if skipped > 0, style.showSkipped { item(skipped, "skipped", style.swatch(.skipped)) }
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.8)   // it opens (E2)
                }
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(.black.opacity(0.55), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Git: \(changed) changed, \(staged) staged, \(new) new, \(skipped) skipped — show the files")
            .help("The git glow: \(changed) changed, \(staged) staged, \(new) new, \(skipped) skipped (git ignores changes to them) — click for the files")
            .popover(isPresented: $open, arrowEdge: .bottom) { GitChangesList(model: model) }
            .pointable("board.git", opens: "Git Changes")        // QA4-02: open_ui / close_ui "Git Changes", as the click
            .uiPresented("Git Changes", .popover, isPresented: $open)
        }
    }

    private func item(_ n: Int, _ word: String, _ color: Color) -> some View {
        HStack(spacing: 4) { Circle().fill(color).frame(width: 7, height: 7); Text("\(n) \(word)") }
    }
}

/// Settings ▸ General ▸ Git glow (GIT-03): on/off, a colour and a show switch per state, how strong, whether it
/// breathes — and one click back to the defaults.
struct GitGlowSettingsSection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Section {
            Toggle("Show what is changing in git", isOn: $model.gitGlow.enabled)
            row("Unstaged edits", \.unstagedHex, \.showUnstaged)
            row("Staged", \.stagedHex, \.showStaged)
            row("New files", \.untrackedHex, \.showUntracked)
            row("Skipped (git ignores changes)", \.skippedHex, \.showSkipped)
            HStack {
                Text("Strength")
                Slider(value: $model.gitGlow.intensity, in: 0.3...2.0)
            }
            .disabled(!model.gitGlow.enabled)
            Toggle("Breathe (unstaged and new)", isOn: $model.gitGlow.breathe).disabled(!model.gitGlow.enabled)
            Button("Reset to Defaults") { model.gitGlow = .default }.disabled(model.gitGlow == .default)
        } header: {
            Text("Git glow")
        } footer: {
            Text("Files and functions with changes in the working tree glow on the board. Staged holds steady; unstaged edits and new files breathe (still with Reduce Motion); a function with both wears both. A commit picked in History glows amber.")
                .formNote()
        }
    }

    private func row(_ title: String, _ hex: WritableKeyPath<GitGlowStyle, String>, _ show: WritableKeyPath<GitGlowStyle, Bool>) -> some View {
        HStack {
            Toggle(title, isOn: Binding(get: { model.gitGlow[keyPath: show] }, set: { model.gitGlow[keyPath: show] = $0 }))
            Spacer()
            ColorPicker("", selection: Binding(
                get: { let v = GitGlowStyle.rgb(model.gitGlow[keyPath: hex]); return Color(red: Double(v.x), green: Double(v.y), blue: Double(v.z)) },
                set: { model.gitGlow[keyPath: hex] = SlabsPanel.hexString($0) }))
                .labelsHidden().fixedSize()
                .accessibilityLabel("\(title) colour")
        }
        .disabled(!model.gitGlow.enabled)
    }
}
