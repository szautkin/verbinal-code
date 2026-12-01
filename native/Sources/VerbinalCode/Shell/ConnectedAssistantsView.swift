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
