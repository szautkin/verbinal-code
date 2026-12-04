// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import SwiftUI

/// The walk-through bar at the bottom of the board (CF-03), shown while a temporary view or a code flow is up.
///
/// Norman: the mode is always visible — "Temporary view · not saved" — and so is the way out (Exit, never
/// destructive: it puts the person's layout back) next to the only action that changes what is saved (Keep).
/// The steps are a sequence the person paces (◀ ▶, or Play), each with its own caption, so the explanation is
/// read, not raced. Every control is a named target the UI pointer can find, so an assistant drives it the same way.
struct CodeFlowPlayer: View {
    @ObservedObject var model: AppModel
    static let stepSeconds: Double = 6

    private var actions: AppActions { AppActions(model: model) }

    var body: some View {
        if model.lensActive || model.codeFlow != nil {
            VStack(alignment: .leading, spacing: 8) {
                header
                if let flow = model.codeFlow, let step = flow.step { stepRow(flow, step) }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: 600, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            .task(id: model.codeFlow?.playing == true) { await autoplay() }
            // Its real frame, so names on the board never sit under it (they showed through its material).
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.walkThroughBarFrame = $0 }
            .onDisappear { model.walkThroughBarFrame = nil }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if model.lensActive {
                Label("Temporary view · not saved", systemImage: "eye.circle")
                    .font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    .help("Nothing you see here is saved. Keep makes it your layout; Exit puts your layout back.")
            }
            Text(model.codeFlow?.spec.title ?? model.lens?.title ?? "").font(.callout.weight(.semibold)).lineLimit(1)
            Spacer(minLength: 8)
            if model.codeFlow != nil {
                Button("Save") { save() }
                    .help("Save this walk-through in the repository (.verbinal-code/flows) so your team can replay it")
                    .pointable("codeflow.save")
            }
            if model.lensActive {
                Button("Keep") { _ = actions.endCodeFlow(keep: true) }
                    .help(keepHelp)
                    .pointable("codeflow.keep")
            }
            Button(model.lensActive ? "Exit" : "Done") { _ = actions.endCodeFlow(keep: false) }
                .buttonStyle(.borderedProminent)
                .help(model.lensActive ? "Close the walk-through and put your layout back" : "Close the walk-through")
                .pointable("codeflow.exit")
        }
        .controlSize(.small)
    }

    /// What Keep will do, in numbers (Norman: the outcome is visible before the action).
    private var keepHelp: String {
        let mine = model.lens?.setAside.count ?? 0
        let theirs = model.codeFlow?.spec.lens?.slabs?.count ?? 0
        guard mine > 0, theirs > 0 else { return "Save this view as your layout" }
        return "Save this view as your layout — adds these \(theirs) slab\(theirs == 1 ? "" : "s") above your \(mine); nothing is deleted"
    }

    private func stepRow(_ flow: CodeFlowState, _ step: CodeFlowSpec.Step) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button { go(flow.index - 1) } label: { Image(systemName: "chevron.left") }
                    .disabled(!flow.canGoBack).help("Previous step (⌥⌘←)")
                    .keyboardShortcut(.leftArrow, modifiers: [.option, .command])
                    .accessibilityLabel("Previous step").pointable("codeflow.prev")
                Button { togglePlay() } label: { Image(systemName: flow.playing ? "pause.fill" : "play.fill") }
                    .help(flow.playing ? "Pause" : "Play — a step every \(Int(Self.stepSeconds)) seconds")
                    .accessibilityLabel(flow.playing ? "Pause" : "Play").pointable("codeflow.play")
                Button { go(flow.index + 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(!flow.canGoOn).help("Next step (⌥⌘→)")
                    .keyboardShortcut(.rightArrow, modifiers: [.option, .command])
                    .accessibilityLabel("Next step").pointable("codeflow.next")
                Text("Step \(flow.index + 1) of \(flow.spec.steps.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Text(step.title).font(.callout.weight(.medium)).lineLimit(1)
            }
            .buttonStyle(.borderless)
            if let caption = step.caption, !caption.isEmpty {
                Text(caption).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func save() {
        let r = actions.saveCodeFlow(slug: model.codeFlow.map { CodeFlowStore.slug($0.spec.title) })   // the person's own save: replace by title
        model.flashInfo(ToolOutcome.isFailure(r) ? String(r.dropFirst(ToolOutcome.failureMark.count)) : r.prefix(1).uppercased() + r.dropFirst())
    }

    private func go(_ i: Int) {
        guard let flow = model.codeFlow, flow.spec.steps.indices.contains(i) else { return }
        actions.showCodeFlowStep(i)
    }

    private func togglePlay() {
        guard var flow = model.codeFlow else { return }
        if !flow.playing, !flow.canGoOn { flow.index = 0 }   // Play at the end starts over
        flow.playing.toggle()
        model.codeFlow = flow
        if flow.playing, flow.index == 0 { actions.showCodeFlowStep(0) }
    }

    /// While playing: a step every `stepSeconds`, stopping at the last.
    private func autoplay() async {
        while model.codeFlow?.playing == true {
            try? await Task.sleep(for: .seconds(Self.stepSeconds))
            guard let flow = model.codeFlow, flow.playing else { return }
            if flow.canGoOn { actions.showCodeFlowStep(flow.index + 1) } else { model.codeFlow?.playing = false }
        }
    }
}
