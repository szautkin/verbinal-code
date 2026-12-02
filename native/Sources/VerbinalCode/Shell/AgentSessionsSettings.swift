import SwiftUI

/// Settings ▸ AI Agent ▸ Sessions: the instructions every session starts from, how long an idle session lasts, and the
/// sessions allowed now — each with **End Session**. Mirrors Verbinal's Session Instructions / Sessions settings.
struct AgentSessionsSettings: View {
    @ObservedObject var approvals: SessionApprovals = .shared
    @State private var draft = ""

    private var words: Int { SessionApprovals.words(draft) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Session Instructions").font(.panelRowTitle)
                    Spacer()
                    Button("Restore Default") { draft = SessionApprovals.builtInInstructions; commit() }
                        .controlSize(.small)
                        .disabled(draft == SessionApprovals.builtInInstructions)
                }
                TextEditor(text: $draft)
                    .font(.callout)
                    .frame(minHeight: 80)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(.separator))
                    .onChange(of: draft) { _, _ in commit() }
                    .accessibilityLabel("Session Instructions")
                Text("\(words) of \(SessionApprovals.maxWords) words · every “An assistant wants to start a session” window starts from these; you can change them there for one session.")
                    .font(.caption).foregroundStyle(words > SessionApprovals.maxWords ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Picker("End an idle session after", selection: $approvals.idleMinutes) {
                ForEach(SessionApprovals.idleChoices, id: \.self) { Text(SessionApprovals.idleText($0)).tag($0) }
            }
            .pickerStyle(.menu)
            .fixedSize()

            Divider()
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
        }
        .onAppear { draft = approvals.defaultInstructions }
    }

    private func commit() {
        guard words <= SessionApprovals.maxWords else { return }
        approvals.defaultInstructions = draft
    }
}
