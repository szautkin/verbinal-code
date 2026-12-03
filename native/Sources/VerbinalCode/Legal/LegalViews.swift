// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import AppKit
import SwiftUI

// Verbinal's Terms of Use views (canfar-mac Legal/Views — LegalViews, UnderTheGate), for this app: the macOS gate,
// the read-only viewer, and the root that puts the gate over the main window.

/// The Terms as a plain, structured column — no scroll view of its own, so callers control scrolling.
private struct LegalDocumentBody: View {
    let doc: LegalText.Document

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(doc.title).font(.title2.bold())
            Text(doc.lastUpdatedLine).font(.caption).foregroundStyle(.secondary)
            Text(doc.intro).font(.callout)
            ForEach(doc.sections) { section in
                VStack(alignment: .leading, spacing: 4) {
                    Text(section.heading).font(.headline)
                    Text(section.body).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(doc.copyright).font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

/// The Terms, scrolling — in the gate and in the viewer.
struct LegalDocumentView: View {
    var body: some View {
        ScrollView { LegalDocumentBody(doc: LegalText.english) }
    }
}

// MARK: - First-launch acceptance gate

/// The blocking gate shown over the main window on first launch, and whenever the Terms version changes. The person
/// must explicitly agree to continue.
///
/// BLOCKING CONTRACT (as Verbinal's — do not regress): an opaque backdrop over the app; no Done, Close or back; the app
/// beneath is out of reach (`UnderTheGate`; the window's toolbar is hidden, `TermsGateChrome`); the only ways out are
/// I Agree (once the agree box is ticked) and Quit.
struct LegalAgreementGate: View {
    @ObservedObject var service: LegalAgreementService
    @SwiftUI.Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var agreed = false

    var body: some View {
        let doc = LegalText.english
        ZStack {
            Rectangle().fill(.background).ignoresSafeArea()   // opaque: blocks the app beneath
            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.shield").font(.largeTitle).foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text(doc.acceptHeadline).font(.title3.bold())
                    Text(doc.acceptSubhead).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding()
                Divider()
                LegalDocumentView()
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: $agreed) {
                        Text(doc.agreeToggle).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button(doc.quitButton) { NSApplication.shared.terminate(nil) }
                            .keyboardShortcut("q", modifiers: .command)
                        Spacer()
                        Button(doc.agreeButton) {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { service.accept() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!agreed)
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding()
            }
            .frame(maxWidth: 720, maxHeight: 760)
            .padding()
        }
    }
}

/// Under the gate the app is out of reach, not only out of sight: the opaque backdrop stops the pointer, but VoiceOver
/// and keyboard focus would still reach every control beneath. Applied only while the gate is up — the screens beneath
/// are made anew once, when the person accepts (Verbinal's UnderTheGate).
struct UnderTheGate: ViewModifier {
    let gated: Bool

    func body(content: Content) -> some View {
        if gated {
            content.accessibilityHidden(true).disabled(true)
        } else {
            content
        }
    }
}

/// The main window's root: the app, with the Terms gate over it until the person accepts the current Terms.
struct TermsGated<Content: View>: View {
    @ObservedObject var legal: LegalAgreementService
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            content.modifier(UnderTheGate(gated: !legal.hasAcceptedCurrent))
            if !legal.hasAcceptedCurrent {
                LegalAgreementGate(service: legal)
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
    }
}

/// The window around the gate: its toolbar sits outside SwiftUI, so the gate cannot cover it — it is hidden while the
/// gate is up, and comes back with the app.
@MainActor
enum TermsGateChrome {
    static func apply(accepted: Bool, to window: NSWindow?) {
        window?.toolbar?.isVisible = accepted
    }
}

// MARK: - The viewer (Settings ▸ About ▸ Terms of Use)

/// The Terms, read-only — freely dismissible, unlike the gate.
struct LegalDocumentSheet: View {
    @SwiftUI.Environment(\.dismiss) private var dismiss

    var body: some View {
        let doc = LegalText.english
        VStack(spacing: 0) {
            HStack {
                Text(doc.title).font(.headline)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(doc.plainText, forType: .string)
                } label: {
                    Label(doc.copyButton, systemImage: "doc.on.doc")
                }
                .controlSize(.small)
                Button(doc.doneButton) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
            Divider()
            LegalDocumentView()
        }
        .frame(width: 560, height: 640)
    }
}
