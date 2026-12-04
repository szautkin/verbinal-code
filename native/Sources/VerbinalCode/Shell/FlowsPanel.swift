// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import SwiftUI

/// The walk-throughs saved in this repository (CF-05), each one click from playing — no assistant needed. A flow
/// shows in a temporary view, so playing one never changes the layout (Norman: a safe action, freely tried).
struct FlowsPanel: View {
    @ObservedObject var model: AppModel
    @State private var flows: [CodeFlowStore.Entry] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Flows", systemImage: "point.topleft.down.to.point.bottomright.curvepath").font(.headline)
                Spacer()
                Button { reload() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Read the saved flows again").accessibilityLabel("Reload flows")
            }
            Text("Walk-throughs saved in this repository (.verbinal-code/flows). Each plays in a temporary view — your layout stays as it is.")
                .formNote()
            if flows.isEmpty {
                Text("None yet. When an assistant explains a feature, Save on the walk-through bar keeps it here — commit the file and your team can replay it.")
                    .formNote()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(flows, id: \.slug) { f in row(f) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .onAppear { reload() }
        .onChange(of: model.repo?.root) { _, _ in reload() }
    }

    private func row(_ e: CodeFlowStore.Entry) -> some View {
        let title = e.spec?.title ?? (e.json?["title"] as? String) ?? e.slug
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.medium)).lineLimit(2)
                if let spec = e.spec {
                    Text("\(spec.steps.count) step\(spec.steps.count == 1 ? "" : "s") · \(e.slug).json").font(.caption).foregroundStyle(.secondary)
                } else {
                    // A broken file stays in the list and says why (A5), instead of vanishing.
                    Label(e.problem ?? "can't be read", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange).lineLimit(4)
                        .help("\(e.slug).json: \(e.problem ?? "")")
                }
            }
            Spacer(minLength: 6)
            Button("Play") { play(e.slug) }
                .controlSize(.small).disabled(e.spec == nil)
                .help(e.spec == nil ? "Fix \(e.slug).json first" : "Walk through “\(title)” in a temporary view")
        }
        .padding(.vertical, 4)
        .pointableItem(title)
    }

    /// Play, and say so when it can't (the result used to be thrown away).
    private func play(_ slug: String) {
        let r = AppActions(model: model).playCodeFlow(slug)
        if ToolOutcome.isFailure(r) { model.flashInfo(String(r.dropFirst(ToolOutcome.failureMark.count))) }
    }

    private func reload() { flows = model.repo.map { CodeFlowStore.list(root: $0.root) } ?? [] }
}
