import Foundation
import CryptoKit
import Darwin

/// An assistant's session with Verbinal Code: what starts it, what works before it, and the words that tell the
/// assistant — one place for the app's server, the bridge and `describe_app`. Ported from Verbinal (canfar-mac,
/// shared/VerbinalKit MCPCore/AgentSession.swift — MPL-2.0, same author); see dev_info/agent-transparency-plan.md.
enum AgentSession {
    /// The tools that work before a session: starting one, and learning how.
    static let openBeforeSession: Set<String> = ["start_session", "describe_app"]
    /// The tools the server answers itself, because they need the caller's connection and session.
    static let connectionTools: Set<String> = ["start_session", "get_session_log", "list_session_logs",
                                               "list_proposals", "get_proposal", "withdraw_proposal", "describe_app",
                                               "explain_log_entry", "export_session_log", "list_events"]

    /// What every assistant is told first — in `initialize`, in `describe_app` and in AGENTS.md.
    static let instructions = "Call `start_session` first, saying who you are and your purpose. The person approves it in Verbinal Code and may give you instructions for the session: follow them. Its `session` id identifies every entry of your session's log; `get_session_log` reads them. Without a session, no other tool works but `describe_app`. Call it once: when Verbinal Code restarts, your session continues while your client keeps the same `mcp` process; a new one starts a new session."

    // MARK: - The bridge's introduction

    /// The bridge (`… mcp`) introduces itself to the app first on each connection, with a secret it makes once, so a
    /// reconnection after Verbinal Code restarts continues the same session. The secret is never in a log or a reply.
    static let relayNotification = "notifications/com.codebg.verbinal-code/relay"

    /// A new bridge's secret: 32 random bytes, base64url.
    static func newRelaySecret() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The introduction the bridge sends first on each connection: its secret, and who it is.
    static func relayIntroduction(secret: String, identity: RelayIdentity? = nil) -> Data {
        var params: [String: Any] = ["secret": secret]
        params["relay"] = identity?.jsonObject
        return notification(relayNotification, params)
    }

    /// Who the bridge of an introduction is; nil when it says nothing.
    static func relayIdentity(introduction params: [String: Any]?) -> RelayIdentity? {
        RelayIdentity(jsonObject: params?["relay"])
    }

    /// What the app keeps of an introduction's secret: its SHA-256, in hex. Nil when there is no secret of the
    /// bridge's shape.
    static func relayFingerprint(introduction params: [String: Any]?) -> String? {
        guard let secret = params?["secret"] as? String, secret.count == 43,
              secret.unicodeScalars.allSatisfy({ base64URL.contains($0) }) else { return nil }
        return SHA256.hash(data: Data(secret.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Closing a bridge

    /// The app tells a bridge to end: it answers what it holds with the reason, and exits, so its client sees its
    /// server end — and does not reconnect behind the person's back.
    static let relayCloseNotification = "notifications/com.codebg.verbinal-code/relay/close"

    static func relayClose(reason: String) -> Data { notification(relayCloseNotification, ["reason": reason]) }

    /// The words of a close; nil when the frame is not one.
    static func closeReason(_ frame: [String: Any]?) -> String? {
        guard frame?["method"] as? String == relayCloseNotification else { return nil }
        return (frame?["params"] as? [String: Any])?["reason"] as? String ?? "Verbinal Code closed this connection."
    }

    private static func notification(_ method: String, _ params: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": method, "params": params])) ?? Data()
    }

    private static let base64URL = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
}

/// Who a bridge is: its process, the client that launched it, and the Verbinal Code it runs from — so the person can
/// see in Connected Assistants which app on their Mac is connected, and an old or foreign bridge stands out.
struct RelayIdentity: Codable, Sendable, Equatable {
    var pid: Int32
    var started: Date
    /// The client that launched it: its process, and its name when the sandbox lets the bridge read it.
    var parentPID: Int32
    var parentName: String?
    /// The Verbinal Code it runs from: its version, build and executable.
    var version: String
    var build: String?
    var executable: String

    /// This process, as a bridge.
    static func current(now: Date = Date()) -> RelayIdentity {
        let parent = getppid()
        var name = [CChar](repeating: 0, count: 256)
        let parentName = proc_name(parent, &name, UInt32(name.count)) > 0 ? String(cString: name) : nil
        let info = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.infoDictionary : nil
        return RelayIdentity(pid: getpid(), started: now, parentPID: parent, parentName: parentName,
                             version: info?["CFBundleShortVersionString"] as? String ?? "development build",
                             build: info?["CFBundleVersion"] as? String,
                             executable: Bundle.main.executablePath ?? CommandLine.arguments.first ?? "?")
    }

    /// As a JSON object, for a frame built with `JSONSerialization`.
    var jsonObject: Any? {
        (try? Self.encoder.encode(self)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    /// From an introduction's `relay` object; nil when it has none.
    init?(jsonObject: Any?) {
        guard let jsonObject, JSONSerialization.isValidJSONObject(jsonObject),
              let data = try? JSONSerialization.data(withJSONObject: jsonObject),
              let identity = try? Self.decoder.decode(RelayIdentity.self, from: data) else { return nil }
        self = identity
    }

    init(pid: Int32, started: Date, parentPID: Int32, parentName: String?, version: String, build: String?, executable: String) {
        self.pid = pid; self.started = started; self.parentPID = parentPID; self.parentName = parentName
        self.version = version; self.build = build; self.executable = executable
    }

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}
