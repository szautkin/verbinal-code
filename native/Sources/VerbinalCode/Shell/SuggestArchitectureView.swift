// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import AppKit
import SwiftUI

/// The empty blueprint's "Suggest from This Repository's Code…": the draft `BlueprintSuggester` made from the islands,
/// to review before anything is saved. Each part can be left out or given another role; the wires between the parts
/// kept come along, and the parts stand on the foundations their roles belong to (Frontend · Backend · Data ·
/// Integrations) unless the person turns that off. Nothing is written until Add.
struct SuggestArchitectureView: View {
    @ObservedObject var model: AppModel
    let draft: BlueprintSuggester.Draft
    let close: () -> Void
    @State private var kept: Set<String>
    @State private var roles: [String: String]
    @State private var grouped = true
    @State private var problem: String?

    init(model: AppModel, draft: BlueprintSuggester.Draft, close: @escaping () -> Void) {
        self.model = model
        self.draft = draft
        self.close = close
        _kept = State(initialValue: Set(draft.parts.map(\.id)))
        _roles = State(initialValue: Dictionary(uniqueKeysWithValues: draft.parts.map { ($0.id, $0.role) }))
    }

    private var keptWires: Int { draft.wires.filter { kept.contains($0.from) && kept.contains($0.to) }.count }
    /// The foundations the kept parts would stand on, in their order.
    private var keptFoundations: [String] {
        let used = Set(draft.parts.filter { kept.contains($0.id) }.map { BlueprintSuggester.foundationID(forRole: roles[$0.id] ?? $0.role) })
        return BlueprintSuggester.foundations.filter { used.contains($0.id) }.map(\.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Suggested Architecture").font(.title3.weight(.semibold))
            Text("Drawn from this repository's islands and the links between them. Each part is tied to its folder, and each wire points the way the code depends. Untick what doesn't belong and change any role, then add it. Nothing is saved until you do.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if draft.parts.isEmpty {
                Text("There is no island with code to suggest from yet. Wait for the analysis to finish, or add parts from the dock.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(draft.parts) { part in row(part) }
                    }
                    .padding(.vertical, 4)
                }
                .frame(height: min(CGFloat(draft.parts.count) * 46 + 8, 330))
                .pointableArea("blueprint.suggest.parts", label: "Suggested parts")
                Text("\(kept.count) of \(draft.parts.count) parts · \(keptWires) wire\(keptWires == 1 ? "" : "s") between them")
                    .font(.callout)
                Toggle(isOn: $grouped) {
                    Text(keptFoundations.count >= 2
                         ? "Group the parts on foundations: " + keptFoundations.joined(separator: " · ")
                         : "Group the parts on foundations (they all stand on one, so there is nothing to group)")
                }
                .disabled(keptFoundations.count < 2)
                .pointable("blueprint.suggest.grouped")
            }
            if !draft.leftOut.isEmpty {
                Text("Left out: " + draft.leftOut.map { "\($0.name) (\($0.why))" }.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button("Add \(kept.count) Part\(kept.count == 1 ? "" : "s")", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(kept.isEmpty)
                    .pointable("blueprint.suggest.add")
            }
        }
        .padding(20)
        .frame(width: 620)
    }

    private func row(_ part: BlueprintSuggester.Part) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { kept.contains(part.id) },
                                     set: { if $0 { kept.insert(part.id) } else { kept.remove(part.id) } }))
                .labelsHidden()
            Picker("", selection: Binding(get: { roles[part.id] ?? part.role }, set: { roles[part.id] = $0 })) {
                ForEach(model.shapeCatalog.ordered, id: \.id) { role in Text("\(role.glyph2D) \(role.displayName)").tag(role.id) }
            }
            .labelsHidden().frame(width: 140)
            .disabled(!kept.contains(part.id))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(part.name).font(.body.weight(.medium))
                    if grouped, keptFoundations.count >= 2, kept.contains(part.id) {
                        Text("on " + BlueprintSuggester.foundationName(forRole: roles[part.id] ?? part.role))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("\(part.boundPaths.first ?? "")/ · \(part.files) file\(part.files == 1 ? "" : "s") · \(part.reason)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .opacity(kept.contains(part.id) ? 1 : 0.5)
    }

    private func add() {
        if model.applySuggestedBlueprint(draft, keeping: kept, roles: roles, grouped: grouped) { close() }
        else { problem = "The blueprint already has parts, so the suggestion wasn't added. It only goes into an empty blueprint." }
    }
}

/// The review window, made fresh each time from the islands on the board now.
@MainActor
final class SuggestArchitectureWindow {
    static let shared = SuggestArchitectureWindow()
    private var window: NSWindow?

    func show() {
        window?.close()
        let draft = AppModel.shared.suggestedBlueprintDraft()
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 420), styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.title = "Suggested Architecture"
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.contentViewController = NSHostingController(rootView: SuggestArchitectureView(model: .shared, draft: draft,
                                                                                        close: { [weak w] in w?.close() }))
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
