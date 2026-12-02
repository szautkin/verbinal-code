import Foundation

/// Every assistant connected right now — one entry per bridge connection: which client, how it connected, who its
/// bridge is, how many calls, the last one. The one list Settings ▸ AI Agent and the toolbar show, and the person can
/// close any of them (the bridge is told to end, so its client does not quietly reconnect). Ported from Verbinal's
/// AssistantConnections (plan: dev_info/agent-transparency-plan.md, A1).
@MainActor
final class AgentConnections: ObservableObject {
    static let shared = AgentConnections()

    struct Connection: Identifiable, Equatable {
        let id: UUID
        let since: Date
        /// As the client names itself in `initialize`: "claude-ai 0.1.0".
        var client: String?
        var protocolVersion: String?
        /// Who its bridge is, from the bridge's introduction; nil for a client that connected without one.
        var relay: RelayIdentity?
        /// The bridge's secret, kept only as its SHA-256: a reconnection after a restart is the same bridge.
        var relayFingerprint: String?
        var calls = 0
        var lastCall: Date?
        var lastTool: String?
        /// Its session (A2): the bridge's earlier one after a restart, or a new one.
        var session: UUID?

        /// "Claude", "claude-ai 0.1.0", or the bridge's parent app — the best name the connection gives.
        var title: String { client ?? relay?.parentName ?? "An unnamed client" }
    }

    @Published private(set) var connections: [Connection] = []
    private var transports: [UUID: any MCPTransport] = [:]
    /// Told the session of a connection the person closes: it ends too.
    var onClosedByPerson: ((_ session: UUID) -> Void)?

    func assignSession(_ id: UUID, _ session: UUID) { update(id) { $0.session = session } }

    func opened(_ transport: any MCPTransport, at now: Date = Date()) -> UUID {
        let id = UUID()
        transports[id] = transport
        connections.append(Connection(id: id, since: now))
        return id
    }

    /// The bridge's introduction: who it is, and its secret's fingerprint.
    func introduced(_ id: UUID, params: [String: Any]?) {
        update(id) {
            $0.relay = AgentSession.relayIdentity(introduction: params)
            $0.relayFingerprint = AgentSession.relayFingerprint(introduction: params)
        }
    }

    /// The client's `initialize`: its name and version, and the MCP version it speaks.
    func initialized(_ id: UUID, params: [String: Any]?) {
        let info = params?["clientInfo"] as? [String: Any]
        let name = (info?["name"] as? String).map { n in [n, info?["version"] as? String].compactMap { $0 }.joined(separator: " ") }
        update(id) {
            if let name, !name.isEmpty { $0.client = String(name.prefix(80)) }
            // What is spoken with it: a modern client's own version, else the one `initialize` negotiates.
            let asked = params?["protocolVersion"] as? String
            $0.protocolVersion = asked.flatMap { MCPProtocol.modern.contains($0) ? $0 : nil } ?? MCPProtocol.negotiated(asked)
        }
    }

    func called(_ id: UUID, tool: String, at now: Date = Date()) {
        update(id) { $0.calls += 1; $0.lastCall = now; $0.lastTool = tool }
    }

    /// The connection ended (the bridge hung up, or the app closed it).
    func closed(_ id: UUID) {
        transports[id] = nil
        connections.removeAll { $0.id == id }
    }

    func connection(_ id: UUID) -> Connection? { connections.first { $0.id == id } }

    /// The person closes a connection: its bridge is told why, answers what it holds, and exits — its client sees the
    /// server end rather than a silent reconnect.
    func close(_ id: UUID, reason: String) async {
        guard let transport = transports[id] else { return }
        if let session = connection(id)?.session { onClosedByPerson?(session) }
        try? await transport.send(AgentSession.relayClose(reason: reason))
        await transport.close()
        closed(id)
    }

    /// A notification to every connection — `notifications/tools/list_changed` after the person's AI Guide changed.
    func broadcast(_ frame: Data) async {
        for transport in transports.values { try? await transport.send(frame) }
    }

    func closeAll(reason: String) async {
        for id in connections.map(\.id) { await close(id, reason: reason) }
    }

    private func update(_ id: UUID, _ change: (inout Connection) -> Void) {
        guard let i = connections.firstIndex(where: { $0.id == id }) else { return }
        change(&connections[i])
    }
}
