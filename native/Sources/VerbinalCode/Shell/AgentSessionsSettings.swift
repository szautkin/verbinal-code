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
    @ObservedObject var follow: AgentFollow = .shared

    var body: some View {
        Section {
            Toggle("Follow agent activity", isOn: $follow.isEnabled).pointable("settings.agent.follow")
            Toggle("Show activity snackbar", isOn: $live.isEnabled).pointable("settings.agent.snackbar")
            Toggle("Play a sound when an agent starts and stops", isOn: $sounds.isEnabled).pointable("settings.agent.sounds")
        } header: {
            Text("Autonomy")
        } footer: {
            Text("Follow agent activity takes the window where an assistant's change shows — the note's code, the Slabs or Legend tab, the marked file (navigate_to ignores this). The activity snackbar flashes “AI agent is working…” at the top of the window on every call an assistant makes. The sounds mark an assistant starting to work and going quiet, so you notice it from another window.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Settings ▸ AI Agent ▸ What an assistant may do without asking / What removes, replaces or stops — Verbinal's two
/// lists: a row per kind of change, **Allowed** or **Ask me**; "What every assistant is told" always asks.
/// Verbinal's ChangePermissionsSection.
struct ChangePermissionsSection: View {
    @ObservedObject var permissions: ChangePermissions = .shared

    var body: some View {
        Section {
            ForEach(ChangeKind.allCases.filter { !$0.isDestructive }, id: \.self, content: row)
        } header: {
            Text("What an assistant may do without asking")
        } footer: {
            Text("Allowed: an assistant's change of this kind applies at once, with its reason in the session log. Ask me: it waits in Pending until you apply it.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        Section {
            ForEach(ChangeKind.allCases.filter(\.isDestructive), id: \.self, content: row)
        } header: {
            Text("What removes, replaces or stops")
        } footer: {
            HStack(alignment: .top) {
                Text("What an assistant made is told apart by its record; what you made never is. You confirm what removes a second time when you apply it from Pending.")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Restore Defaults") { permissions.restoreDefaults() }
                    .controlSize(.small).disabled(permissions.isDefault)
            }
        }
    }

    @ViewBuilder private func row(_ kind: ChangeKind) -> some View {
        LabeledContent {
            if kind.isSettable {
                Picker(kind.title, selection: Binding(get: { permissions.allows(kind) }, set: { permissions.set(kind, allowed: $0) })) {
                    Text("Allowed").tag(true)
                    Text("Ask me").tag(false)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                .pointable("settings.agent.permission.\(kind.rawValue)")
            } else {
                Text("Always asks").foregroundStyle(.secondary)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                Text(kind.summary).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Settings ▸ AI Agent ▸ Activity History — what assistants did that you would look for later (changes applied,
/// rejected, withdrawn, failed, undone), kept across relaunches, 200 at most; Clear erases it. Verbinal's section.
struct ActivityHistorySection: View {
    @ObservedObject var history: AgentActivityHistory = .shared

    var body: some View {
        Section {
            HStack {
                Label("\(history.entries.count) \(history.entries.count == 1 ? "entry" : "entries")", systemImage: "clock.arrow.circlepath")
                    .font(.callout)
                Spacer()
                Button("Clear", role: .destructive) { history.clear() }
                    .pointable("settings.agent.activity.clear")
                    .controlSize(.small)
                    .disabled(history.entries.isEmpty)
                    .help("Erase the activity history (the session logs keep their own record)")
            }
            ForEach(history.entries.prefix(5)) { e in
                HStack(spacing: 8) {
                    Image(systemName: e.outcome.symbol).foregroundStyle(e.outcome == .failed ? .orange : .secondary).frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(e.summary).font(.caption).lineLimit(1).truncationMode(.middle)
                        Text("\(e.agent) · \(e.outcome.words)").font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(e.at, format: .relative(presentation: .named)).font(.caption2).foregroundStyle(.tertiary)
                }
            }
        } header: {
            Text("Activity History")
        } footer: {
            Text("What assistants changed — applied, rejected, withdrawn, failed or undone — kept across relaunches. Only the summary Pending Changes shows is stored, never a file's contents.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Settings ▸ AI Agent ▸ Recent Activity — the last calls, as the audit stream records them. Verbinal's section.
struct RecentActivitySection: View {
    @ObservedObject var audit: AgentAudit = .shared

    var body: some View {
        Section {
            if audit.recent.isEmpty {
                Text("No agent calls yet.").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(audit.recent.prefix(5)) { e in
                    HStack(spacing: 8) {
                        Image(systemName: e.outcome == "failed" || e.outcome == "refused" ? "exclamationmark.circle" : e.outcome == "held" ? "hourglass" : "checkmark.circle")
                            .foregroundStyle(e.outcome == "failed" || e.outcome == "refused" ? .orange : .secondary).frame(width: 18)
                        Text(e.tool).font(.caption.monospaced())
                        Text(AgentAudit.words(e.outcome)).font(.caption2).foregroundStyle(.secondary)
                        Text(e.origin).font(.caption2).foregroundStyle(.tertiary)
                        Spacer()
                        Text("\(e.ms) ms").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                if audit.recent.count > 5 { Text("Showing the 5 most recent").font(.caption2).foregroundStyle(.tertiary) }
            }
        } header: {
            Text("Recent Activity")
        } footer: {
            Text("Hashes and outcomes only — call arguments are never logged.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Settings ▸ AI Agent ▸ Diagnostics' audit-stream row: the command that shows every routed call (Verbinal's "Watching
/// live activity").
struct AuditStreamRow: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Every assistant call is in the unified log (Console.app, subsystem \(AgentAudit.subsystem)):")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text(AgentAudit.streamCommand).font(.caption2.monospaced()).textSelection(.enabled).lineLimit(2)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AgentAudit.streamCommand, forType: .string)
                }
                .controlSize(.small)
                .help("Copy the Terminal command that shows assistant calls as they happen")
            }
        }
    }
}
