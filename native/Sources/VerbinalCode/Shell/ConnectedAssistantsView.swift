import SwiftUI

/// Each assistant connected right now — who (as its client names itself), how it connected, its bridge process and
/// the app that launched it, its calls and last tool — with **Close**. The one list Settings ▸ AI Agent and the
/// toolbar show (plan: dev_info/agent-transparency-plan.md, A1/A4).
struct ConnectedAssistantsList: View {
    @ObservedObject var agents: AgentConnections = .shared
    var closeReason = "The person closed this connection in Verbinal Code."

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if agents.connections.isEmpty {
                Text("No assistant is connected.").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(agents.connections) { c in
                    ConnectedAssistantRow(connection: c) {
                        Task { await agents.close(c.id, reason: closeReason) }
                    }
                    if c.id != agents.connections.last?.id { Divider() }
                }
                if agents.connections.count > 1 {
                    HStack {
                        Spacer()
                        Button("Close All") { Task { await agents.closeAll(reason: closeReason) } }.controlSize(.small)
                    }
                }
            }
        }
    }
}

private struct ConnectedAssistantRow: View {
    let connection: AgentConnections.Connection
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "person.crop.circle.badge.checkmark").foregroundStyle(.tint).font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text(connection.title).font(.panelRowTitle)
                Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if let bridge { Text(bridge).font(.caption2.monospaced()).foregroundStyle(.tertiary).textSelection(.enabled) }
                if connection.relay == nil {
                    Label("Connected without Verbinal Code's bridge — it can't be told to end; Close only drops it.",
                          systemImage: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.orange)
                }
            }
            Spacer()
            Button("Close", action: close).controlSize(.small)
                .help("End this assistant's connection. Its bridge is told why and exits, so it does not reconnect by itself.")
        }
    }

    private var detail: String {
        var parts = ["since \(connection.since.formatted(date: .omitted, time: .shortened))"]
        parts.append(connection.calls == 1 ? "1 call" : "\(connection.calls) calls")
        if let tool = connection.lastTool, let at = connection.lastCall {
            parts.append("last: \(tool) \(at.formatted(.relative(presentation: .named)))")
        }
        if let v = connection.protocolVersion { parts.append("MCP \(v)") }
        return parts.joined(separator: " · ")
    }

    private var bridge: String? {
        guard let r = connection.relay else { return nil }
        let parent = r.parentName.map { "\($0) (\(r.parentPID))" } ?? "pid \(r.parentPID)"
        return "bridge pid \(r.pid) · launched by \(parent) · Verbinal Code \(r.version)\(r.build.map { " (\($0))" } ?? "")"
    }
}

/// "2 assistants" with Verbinal's robot while any is connected; a click lists them, each with Close. Verbinal's
/// ConnectedAssistantsButton — there beside the activity bar, here at the board's bottom-right corner.
struct ConnectedAssistantsButton: View {
    @ObservedObject var agents: AgentConnections = .shared
    @State private var showList = false

    var body: some View {
        let count = agents.connections.count
        if count > 0 {
            Button { showList.toggle() } label: {
                Label { Text(count == 1 ? "1 assistant" : "\(count) assistants") } icon: { AgentIcon.image }
                    .font(.caption)
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.quaternary))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("The assistants connected now")
            .popover(isPresented: $showList, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Connected Assistants").font(.headline)
                    ConnectedAssistantsList(agents: agents)
                }
                .padding(12)
                .frame(width: 380)
            }
        }
    }
}

/// "AI agent is working…" — Verbinal's top-of-window banner, shown on every call an assistant makes (reads too), with a
/// running count; it goes a few seconds after the last call, or when dismissed. Generic on purpose: what matters is
/// that an AI agent is driving the app; which client it is stays in Connected Assistants and the session log.
struct AgentActivitySnackbar: View {
    @ObservedObject var live: AgentLiveActivity = .shared

    var body: some View {
        VStack {
            if let banner = live.banner {
                content(banner)
                    .id(banner.id)
                    .transition(.move(edge: .top).combined(with: .opacity))
                Spacer()
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: live.banner?.id)
        .allowsHitTesting(live.banner != nil)
    }

    private func content(_ banner: AgentLiveActivity.Banner) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                AgentIcon.image
                    .foregroundStyle(.tint)
                    .font(.callout.weight(.semibold))
                    .symbolEffect(.pulse, options: .repeating, isActive: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("AI agent is working…").font(.caption.weight(.semibold)).lineLimit(1)
                    Text(banner.count > 1 ? "\(banner.count) tool calls · \(banner.latestTool)" : banner.latestTool)
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        .contentTransition(.identity)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel("AI agent used \(banner.latestTool)")
            Button { live.dismiss() } label: {
                Image(systemName: "xmark").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss agent activity")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.quaternary))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
    }
}

/// "N pending" while an assistant's changes wait for the person; a click brings Pending Changes forward.
struct PendingChangesButton: View {
    @ObservedObject var queue: ProposalQueue = .shared

    var body: some View {
        let count = queue.pending.count
        if count > 0 {
            Button { (NSApp.delegate as? AppDelegate)?.pendingChangesWindow?.show() } label: {
                Label(count == 1 ? "1 pending" : "\(count) pending", systemImage: "hand.raised.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.orange.opacity(0.6)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("An assistant's changes waiting for you — Apply or Reject")
        }
    }
}
