import CryptoKit
import Foundation
import os

/// One routed assistant call, as the audit stream records it: who, which tool, its class, how it ended and how long it
/// took — and a hash of its arguments, never the arguments (Verbinal's AuditEntry; plan K5).
struct AuditEntry: Equatable, Sendable, Identifiable {
    let call: UUID
    let at: Date
    let session: UUID?
    /// The connection's label (the client), never its secret or fingerprint.
    let origin: String
    let tool: String
    /// The class as a code: read · view · session · change.<kind> (`ToolClass.code`).
    let toolClass: String
    /// done · failed · held · refused
    let outcome: String
    let ms: Int
    let hash: String

    var id: UUID { call }

    /// The single line the unified log keeps — stable, grep-able, arguments never included.
    func line() -> String {
        let s = session.map { String($0.uuidString.prefix(8)) } ?? "none"
        return "call=\(call.uuidString) session=\(s) origin=\(origin.replacingOccurrences(of: " ", with: "_")) tool=\(tool) "
            + "class=\(toolClass) outcome=\(outcome) ms=\(ms) hash=\(hash.prefix(8))"
    }

    /// SHA-256 of the arguments in canonical form (sorted keys): two calls with the same arguments share it.
    static func hash(_ args: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys])) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The audit stream: every routed call into the unified log (`subsystem` below), and the last few in memory for
/// Settings ▸ AI Agent ▸ Recent Activity. Verbinal's LoggingAuditSink + its in-memory ring.
@MainActor
final class AgentAudit: ObservableObject {
    static let shared = AgentAudit()
    nonisolated static let subsystem = "com.codebg.Verbinal.apps.code.agent"
    /// What Settings ▸ Diagnostics offers to copy: the stream as it happens. `/usr/bin/log`, because zsh — Terminal's
    /// shell — has a `log` builtin of its own that answers "too many arguments".
    nonisolated static let streamCommand = "/usr/bin/log stream --level info --predicate 'subsystem == \"\(subsystem)\"'"
    nonisolated static let showCommand = "/usr/bin/log show --last 1h --info --predicate 'subsystem == \"\(subsystem)\"'"

    private let logger = Logger(subsystem: AgentAudit.subsystem, category: "audit")
    /// The newest first; the last 50 calls.
    @Published private(set) var recent: [AuditEntry] = []

    func record(_ entry: AuditEntry) {
        logger.notice("\(entry.line(), privacy: .public)")
        recent.insert(entry, at: 0)
        if recent.count > 50 { recent.removeLast(recent.count - 50) }
    }

    /// What an outcome tag reads as in Recent Activity.
    nonisolated static func words(_ outcome: String) -> String {
        switch outcome {
        case "done": "done"
        case "failed": "failed"
        case "held": "waiting for you"
        case "refused": "refused — no session"
        default: outcome
        }
    }
}
