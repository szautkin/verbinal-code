import Foundation
import AppKit

/// Errors surfaced by the Claude-config grant/merge flow.
enum MCPConfigError: LocalizedError, Equatable {
    case cancelled                 // user dismissed the grant panel — not shown as an error
    case noAccess                  // no folder bookmark granted yet
    case bookmarkStale             // bookmark couldn't be resolved — re-grant needed
    case readFailed(String)
    case writeFailed(String)
    var errorDescription: String? {
        switch self {
        case .cancelled:          return "Cancelled."
        case .noAccess:           return "Grant access to the Claude config folder first."
        case .bookmarkStale:      return "Access to the Claude config folder expired — grant access again."
        case .readFailed(let m):  return "Couldn't read the Claude config: \(m)"
        case .writeFailed(let m): return "Couldn't update the Claude config: \(m)"
        }
    }
}

/// Registers Verbinal Code as an MCP server in the user's Claude config — the "settings + helper" flow
/// that makes it work without hand-pasting JSON. The helper is this app's OWN binary launched with `mcp`
/// (the bridge).
///
/// **Sandbox (App Store):** Verbinal Code ships sandboxed, so — unlike a plain CLI tool — two things differ:
///   * `homeDirectoryForCurrentUser` / `NSHomeDirectory()` return the app's CONTAINER, not `~`. Claude's
///     config lives in the REAL `~`, so we read it from the passwd entry (`realHomeDirectory`).
///   * A sandboxed app can't write outside its container without a user grant, so registering Claude
///     Desktop's `claude_desktop_config.json` requires a security-scoped **folder bookmark** (a one-time
///     NSOpenPanel grant), persisted and re-resolved on each write. This mirrors canfar-mac's MCP flow.
///
/// In a non-sandboxed dev build (`swift run`) both are harmless: `getpwuid` == home, and `grantConfigAccess`
/// falls back to a plain (non-security-scoped) bookmark, so the same code path works there too.
@MainActor
final class MCPIntegrationService {
    nonisolated static let serverKey = "verbinal-code"
    nonisolated static let serverArgs = ["mcp"]
    static let configFileName = "claude_desktop_config.json"

    private static let bookmarkKey = "VerbinalMCP.claudeConfigFolderBookmark"
    private let defaults: UserDefaults
    private var claudeConfigBookmark: Data?

    init(defaults: UserDefaults = AppDefaults.store) {
        self.defaults = defaults
        self.claudeConfigBookmark = defaults.data(forKey: Self.bookmarkKey)
    }

    var hasConfigAccess: Bool { claudeConfigBookmark != nil }

    /// The command an MCP client launches to reach Verbinal Code: this app's binary, in `mcp` mode. The
    /// MAIN app binary (not a bare bundled tool) is used deliberately — under MAS signing it carries the
    /// embedded provisioning profile + full sandbox needed to reach the App Group socket.
    nonisolated static var helperPath: String {
        Bundle.main.executableURL?.path ?? CommandLine.arguments.first ?? "VerbinalCode"
    }

    /// The user's REAL home. In a sandboxed build `homeDirectoryForCurrentUser` returns the container;
    /// Claude's config lives in the real `~`, so read the passwd entry.
    nonisolated static var realHomeDirectory: URL {
        if let pw = getpwuid(getuid()), let home = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: home), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }
    /// `~/Library/Application Support/Claude/` — where `claude_desktop_config.json` lives. Used to
    /// pre-target the grant panel and to reveal-in-Finder when no bookmark exists.
    nonisolated static var defaultConfigFolder: URL {
        realHomeDirectory.appendingPathComponent("Library/Application Support/Claude", isDirectory: true)
    }
    private func configFileURL(inFolder folder: URL) -> URL { folder.appendingPathComponent(Self.configFileName) }

    /// Pure merge (unit-testable): set `mcpServers[serverKey]` = {command, args}, preserving every other
    /// server + top-level key, and any non-command/args fields on our own entry.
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

    // MARK: grant access (security-scoped folder bookmark)

    /// One-time grant: pick Claude's config folder so a sandboxed build can write it. Stores a
    /// security-scoped bookmark (falling back to a plain bookmark in a non-sandboxed dev build, where
    /// `.withSecurityScope` may be unavailable). Throws `.cancelled` if the user dismisses the panel.
    func grantConfigAccess() throws {
        let panel = NSOpenPanel()
        panel.message = "Select Claude Desktop's “Claude” configuration folder so Verbinal Code can register its helper automatically."
        panel.prompt = "Grant Access"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        // Pre-target the REAL ~/Library/Application Support/Claude unconditionally: a sandboxed app can't
        // stat that external path before the grant, but the powerbox panel can navigate there regardless.
        panel.directoryURL = Self.defaultConfigFolder
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { throw MCPConfigError.cancelled }
        let bookmark = try (try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? url.bookmarkData(includingResourceValuesForKeys: nil, relativeTo: nil)   // dev / non-sandboxed fallback
        setBookmark(bookmark)
    }
    private func setBookmark(_ data: Data) {
        claudeConfigBookmark = data
        defaults.set(data, forKey: Self.bookmarkKey)
    }
    func revokeConfigAccess() {
        claudeConfigBookmark = nil
        defaults.removeObject(forKey: Self.bookmarkKey)
    }

    /// Resolve the folder bookmark, run `body` with the security scope active, refresh if stale. Resolves
    /// a security-scoped bookmark (sandbox) or a plain one (dev) — `startAccessing…` is a harmless no-op
    /// for the latter.
    private func withConfigFolder<T>(_ body: (_ folder: URL) throws -> T) throws -> T {
        guard let bookmark = claudeConfigBookmark else { throw MCPConfigError.noAccess }
        var stale = false
        let resolved = (try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale))
        guard let folder = resolved else { throw MCPConfigError.bookmarkStale }
        let started = folder.startAccessingSecurityScopedResource()
        defer { if started { folder.stopAccessingSecurityScopedResource() } }
        let result = try body(folder)
        if stale, let fresh = try? folder.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            setBookmark(fresh)
        }
        return result
    }

    // MARK: register (auto-merge into claude_desktop_config.json)

    /// Merge our entry into Claude Desktop's config within the granted scope: backs up `.bak`, writes
    /// atomically via a temp file + `replaceItemAt` (both need folder, not just file, access — hence the
    /// folder-scoped bookmark).
    func registerClaudeDesktop() throws {
        try withConfigFolder { folder in
            let url = configFileURL(inFolder: folder)
            var existing: [String: Any]?
            var originalData: Data?
            if FileManager.default.fileExists(atPath: url.path) {
                guard let data = try? Data(contentsOf: url) else { throw MCPConfigError.readFailed(Self.configFileName) }
                if !data.isEmpty {
                    guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                        throw MCPConfigError.readFailed("existing config is not a valid JSON object")
                    }
                    existing = obj; originalData = data
                }
            }
            let root = Self.mergedRoot(existing: existing, helperPath: Self.helperPath)
            guard let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else {
                throw MCPConfigError.writeFailed("could not serialize config")
            }
            // Back up only after the new content serialized OK — a failure must never orphan a .bak.
            if let originalData { try? originalData.write(to: url.appendingPathExtension("bak"), options: .atomic) }
            do {
                let tmp = folder.appendingPathComponent("\(Self.configFileName).verbinal-tmp")
                if FileManager.default.fileExists(atPath: tmp.path) { try? FileManager.default.removeItem(at: tmp) }
                try out.write(to: tmp, options: .atomic)
                if FileManager.default.fileExists(atPath: url.path) {
                    _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
                } else {
                    try FileManager.default.moveItem(at: tmp, to: url)
                }
            } catch { throw MCPConfigError.writeFailed(error.localizedDescription) }
        }
    }

    enum Probe: Equatable { case noAccess, fileMissing, noEntry, entry(String), unreadable(String) }
    func probeClaudeDesktop() -> Probe {
        guard hasConfigAccess else { return .noAccess }
        do {
            return try withConfigFolder { folder in
                let url = configFileURL(inFolder: folder)
                guard FileManager.default.fileExists(atPath: url.path) else { return .fileMissing }
                guard let data = try? Data(contentsOf: url) else { return .unreadable("read failed") }
                guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    return .unreadable("not valid JSON")
                }
                guard let e = (root["mcpServers"] as? [String: Any])?[Self.serverKey] as? [String: Any],
                      let cmd = e["command"] as? String else { return .noEntry }
                return .entry(cmd)
            }
        } catch let error as MCPConfigError {
            return error == .bookmarkStale ? .unreadable("access expired") : .unreadable(error.localizedDescription)
        } catch { return .unreadable(error.localizedDescription) }
    }

    // MARK: snippets / Claude Code

    func desktopSnippet() -> String {
        snippet(["mcpServers": [Self.serverKey: ["command": Self.helperPath, "args": Self.serverArgs]]])
    }
    /// Claude Code (~/.claude.json) holds auth tokens, so never auto-edit it — hand the user the official
    /// `claude mcp add` command pre-filled with our helper path.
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
        if hasConfigAccess, let target = try? withConfigFolder({ folder -> URL in
            let file = configFileURL(inFolder: folder)
            return FileManager.default.fileExists(atPath: file.path) ? file : folder
        }) {
            NSWorkspace.shared.activateFileViewerSelecting([target]); return
        }
        let folder = Self.defaultConfigFolder
        NSWorkspace.shared.activateFileViewerSelecting([FileManager.default.fileExists(atPath: folder.path) ? folder : Self.realHomeDirectory])
    }
    func openClaude() {
        for id in ["com.anthropic.claudefordesktop", "com.anthropic.Claude"] {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { NSWorkspace.shared.open(app); return }
        }
        if let u = URL(string: "https://claude.ai/download") { NSWorkspace.shared.open(u) }
    }
}
