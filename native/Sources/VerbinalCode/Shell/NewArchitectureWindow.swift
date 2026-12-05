// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import AppKit
import SwiftUI

/// File ▸ New Architecture Project… (spec page 06 §3.1): three things to decide — a name, one line of purpose, and
/// whether to start from the sign-up example — then WHERE, in the system's own Save panel (in the sandbox the panel is
/// what lets the app create the folder). Low load (Norman): one small window, one decision at a time.
struct NewArchitectureView: View {
    @ObservedObject var model: AppModel
    let close: () -> Void
    @State private var name = ""
    @State private var purpose = ""
    @State private var example = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Architecture Project").font(.title3.weight(.semibold))
            Text("Plan a system as connected parts before its code exists. Verbinal Code makes the folder, its blueprint and its first specs, and starts a git repository.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            LabeledContent("Name") {
                TextField("account-onboarding", text: $name).textFieldStyle(.roundedBorder)
                    .pointable("blueprint.new.name")
            }
            LabeledContent("Purpose") {
                TextField("One line: what it is for", text: $purpose).textFieldStyle(.roundedBorder)
                    .pointable("blueprint.new.purpose")
            }
            LabeledContent("Start from") {
                Picker("", selection: $example) {
                    Text("A blank canvas").tag(false)
                    Text("The sign-up example  △ → ▭ → ⌭ → ◇").tag(true)
                }
                .pickerStyle(.radioGroup).labelsHidden()
                .pointable("blueprint.new.starter")
            }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button("Choose Location & Create…", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .pointable("blueprint.new.create")
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func create() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard let url = chooseNewProjectLocation(name: n, near: nil) else { return }
        switch model.createArchitectureProject(at: url, name: n, summary: purpose, example: example) {
        case .success: close()
        case .failure(let f): problem = f.description
        }
    }
}

/// The Save panel that says where a new project's folder goes.
@MainActor func chooseNewProjectLocation(name: String, near: URL?) -> URL? {
    let panel = NSSavePanel()
    panel.title = "New Architecture Project"
    panel.prompt = "Create"
    panel.message = "Where should the project's folder go?"
    panel.nameFieldStringValue = name
    panel.canCreateDirectories = true
    if let near { panel.directoryURL = near }
    return panel.runModal() == .OK ? panel.url : nil
}

@MainActor
final class NewArchitectureWindow {
    static let shared = NewArchitectureWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 320), styleMask: [.titled, .closable],
                             backing: .buffered, defer: false)
            w.title = "New Architecture Project"
            w.appearance = NSAppearance(named: .darkAqua)
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: NewArchitectureView(model: .shared, close: { [weak w] in w?.close() }))
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
