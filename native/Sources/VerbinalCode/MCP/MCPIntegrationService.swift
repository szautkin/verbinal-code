import Foundation
import AppKit

enum MCPConfigError: LocalizedError {
    case readFailed(String), writeFailed(String)
    var errorDescription: String? {
        switch self {
        case .readFailed(let m):  return "Couldn't read the Claude config: \(m)"
        case .writeFailed(let m): return "Couldn't update the Claude config: \(m)"
        }
    }
}

/// Registers Verbinal as an MCP server in the user's MCP-client configs — the "settings + helper" flow
/// that makes it work without hand-pasting JSON. The helper is this app's OWN binary launched with
/// `mcp` (the bridge). verbinal-code is non-sandboxed, so the real `~` is reachable directly (no
/// security-scoped bookmark, unlike the sandboxed canfar-mac).
@MainActor
final class MCPIntegrationService {
    nonisolated static let serverKey = "verbinal-code"
    nonisolated static let serverArgs = ["mcp"]

    /// The command an MCP client launches to reach Verbinal: this app's binary, in `mcp` mode.
    static var helperPath: String { Bundle.main.executableURL?.path ?? CommandLine.arguments.first ?? "VerbinalCode" }

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    static var claudeConfigURL: URL { home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json") }
    static var claudeCodeConfigURL: URL { home.appendingPathComponent(".claude.json") }

    /// Pure merge (unit-testable): set `mcpServers[serverKey]` = {command, args}, preserving every
    /// other server + top-level key, and any non-command/args fields on our own entry.
    nonisolated static func mergedRoot(existing: [String: Any]?, helperPath: String) -> [String: Any] {
        var root = existing ?? [:]
        var servers = (root["mcpServers"] as? [String: Any]) ?? [:]
        var entry = (servers[serverKey] as? [String: Any]) ?? [:]
        entry["command"] = helperPath
        entry["args"] = serverArgs
        servers[serverKey] = entry
        root["mcpServers"] = servers
        return root
    }

    /// Merge our entry into Claude Desktop's config (backs up `.bak`, writes atomically).
    func registerClaudeDesktop() throws {
        let url = Self.claudeConfigURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var existing: [String: Any]?
        var original: Data?
        if let data = try? Data(contentsOf: url), !data.isEmpty {
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw MCPConfigError.readFailed("existing config is not a valid JSON object")
            }
            existing = obj; original = data
        }
        let root = Self.mergedRoot(existing: existing, helperPath: Self.helperPath)
        guard let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else {
            throw MCPConfigError.writeFailed("could not serialize config")
        }
        if let original { try? original.write(to: url.appendingPathExtension("bak"), options: .atomic) }
        do { try out.write(to: url, options: .atomic) } catch { throw MCPConfigError.writeFailed(error.localizedDescription) }
    }

    enum Probe: Equatable { case fileMissing, noEntry, entry(String), unreadable(String) }
    func probeClaudeDesktop() -> Probe {
        guard let data = try? Data(contentsOf: Self.claudeConfigURL) else { return .fileMissing }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .unreadable("not valid JSON") }
        guard let e = (root["mcpServers"] as? [String: Any])?[Self.serverKey] as? [String: Any],
              let cmd = e["command"] as? String else { return .noEntry }
        return .entry(cmd)
    }

    // MARK: snippets / Claude Code

    func desktopSnippet() -> String {
        snippet(["mcpServers": [Self.serverKey: ["command": Self.helperPath, "args": Self.serverArgs]]])
    }
    /// Claude Code (~/.claude.json) holds auth tokens, so never auto-edit it — hand the user the
    /// official `claude mcp add` command pre-filled with our helper path.
    func claudeCodeAddCommand() -> String {
        "claude mcp add --transport stdio --scope user \(Self.serverKey) -- \(shellQuote(Self.helperPath)) mcp"
    }
    func claudeCodeSnippet() -> String {
        snippet(["mcpServers": [Self.serverKey: ["type": "stdio", "command": Self.helperPath, "args": Self.serverArgs]]])
    }
    private func snippet(_ dict: [String: Any]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "" }
        return s
    }
    private func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    // MARK: helpers
    func copy(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }
    func revealDesktopConfig() {
        let u = Self.claudeConfigURL
        NSWorkspace.shared.activateFileViewerSelecting([FileManager.default.fileExists(atPath: u.path) ? u : u.deletingLastPathComponent()])
    }
    func openClaude() {
        for id in ["com.anthropic.claudefordesktop", "com.anthropic.Claude"] {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { NSWorkspace.shared.open(app); return }
        }
        if let u = URL(string: "https://claude.ai/download") { NSWorkspace.shared.open(u) }
    }
}
