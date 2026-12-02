import SwiftUI

/// Settings ▸ AI Agent ▸ Sessions: how long an idle session lasts, and the sessions allowed now — each with
/// **End Session**. Verbinal's Sessions section.
struct SessionsSection: View {
    @ObservedObject var approvals: SessionApprovals = .shared

    var body: some View {
        Section {
            Picker("End an idle session after", selection: $approvals.idleMinutes) {
                ForEach(SessionApprovals.idleChoices, id: \.self) { Text(SessionApprovals.idleText($0)).tag($0) }
            }
            if approvals.active.isEmpty {
                Text("No session is allowed now.").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(approvals.active, id: \.session) { kept in
                    if let a = kept.approval {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a.request.agent + (a.request.model.map { " · \($0)" } ?? "")).font(.panelRowTitle)
                                Text([a.request.purpose, "via \(a.request.client)",
                                      "allowed \(a.allowedAt.formatted(date: .omitted, time: .shortened))",
                                      a.automatic ? "without asking (development build)" : nil]
                                        .compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("End Session") { approvals.end(kept.session, why: .byPerson) }.controlSize(.small)
                                .help("The assistant's next call fails, saying you ended its session; it must ask again.")
                        }
                    }
                }
            }
        } header: {
            Text("Sessions")
        } footer: {
            Text("An assistant asks for a session before it can use any tool. An allowed session continues while its client keeps its connection, through Verbinal Code restarts; it ends after this long without calls.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Settings ▸ AI Agent ▸ Session Instructions: what every "An assistant wants to start a session" window starts from.
struct SessionInstructionsSection: View {
    @ObservedObject var approvals: SessionApprovals = .shared
    @State private var draft = ""

    private var words: Int { SessionApprovals.words(draft) }

    var body: some View {
        Section {
            TextEditor(text: $draft)
                .font(.callout)
                .frame(minHeight: 90)
                .onChange(of: draft) { _, _ in commit() }
                .accessibilityLabel("Session Instructions")
            HStack {
                Text("\(words) of \(SessionApprovals.maxWords) words")
                    .font(.caption).foregroundStyle(words > SessionApprovals.maxWords ? .red : .secondary)
                Spacer()
                Button("Restore Default") { draft = SessionApprovals.builtInInstructions; commit() }
                    .controlSize(.small)
                    .disabled(draft == SessionApprovals.builtInInstructions)
            }
        } header: {
            Text("Session Instructions")
        } footer: {
            Text("Every session's window starts from these; you can change them there for one session. The assistant is told to follow them for the whole session, and its log keeps them.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .onAppear { draft = approvals.defaultInstructions }
    }

    private func commit() {
        guard words <= SessionApprovals.maxWords else { return }
        approvals.defaultInstructions = draft
    }
}

/// Settings ▸ AI Agent ▸ Autonomy: how the app shows an assistant at work. Verbinal's Autonomy section.
struct AutonomySection: View {
    @ObservedObject var live: AgentLiveActivity = .shared
    @ObservedObject var sounds: AgentSounds = .shared

    var body: some View {
        Section {
            Toggle("Show activity snackbar", isOn: $live.isEnabled)
            Toggle("Play a sound when an agent starts and stops", isOn: $sounds.isEnabled)
        } header: {
            Text("Autonomy")
        } footer: {
            Text("The activity snackbar flashes “AI agent is working…” at the top of the window on every call an assistant makes. The sounds mark an assistant starting to work and going quiet, so you notice it from another window.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Settings ▸ AI Agent ▸ What an assistant may do without asking: a row per kind of change, **Allowed** or **Ask me**;
/// what removes or resets always asks. Verbinal's ChangePermissionsSection.
struct ChangePermissionsSection: View {
    @ObservedObject var permissions: ChangePermissions = .shared

    var body: some View {
        Section {
            ForEach(ChangeKind.allCases, id: \.self) { kind in
                LabeledContent {
                    Picker(kind.title, selection: Binding(get: { permissions.allows(kind) }, set: { permissions.set(kind, allowed: $0) })) {
                        Text("Allowed").tag(true)
                        Text("Ask me").tag(false)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.title)
                        Text(kind.summary).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("What an assistant may do without asking")
        } footer: {
            Text("Allowed: an assistant's change of this kind applies at once, with its reason in the session log. Ask me: it waits in Pending until you apply it.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        Section {
            LabeledContent {
                Text("Always asks").foregroundStyle(.secondary)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Delete or reset")
                    Text("Deleting a note, group or slab; resetting the layout, plates or legend.").font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("What removes or resets")
        } footer: {
            HStack(alignment: .top) {
                Text("You confirm these twice. Every change an assistant makes carries its reason in the session log.")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Restore Defaults") { permissions.restoreDefaults() }
                    .controlSize(.small).disabled(permissions.isDefault)
            }
        }
    }
}
