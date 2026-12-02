import SwiftUI
import AppKit

/// How each assistant's client adds Verbinal Code's server, and a prompt that asks an assistant to add it itself — one
/// place builds them from this Mac's executable. Ported from Verbinal's AssistantRecipes (canfar-mac plan 52 D).
enum AssistantRecipes {
    static var serverName: String { MCPIntegrationService.serverKey }
    static var arguments: [String] { MCPIntegrationService.serverArgs }

    enum Client: String, CaseIterable, Identifiable {
        case claudeDesktop, claudeCode, codex, cursor, geminiCLI, windsurf, vsCode
        var id: String { rawValue }
        var name: String {
            switch self {
            case .claudeDesktop: "Claude Desktop"
            case .claudeCode: "Claude Code"
            case .codex: "OpenAI Codex"
            case .cursor: "Cursor"
            case .geminiCLI: "Gemini CLI"
            case .windsurf: "Windsurf"
            case .vsCode: "VS Code (GitHub Copilot)"
            }
        }
    }

    /// One client's way: a file to add `text` to, or, without one, a command to run.
    struct Recipe: Identifiable, Equatable {
        let client: Client
        let file: String?
        let text: String
        var id: String { client.id }
    }

    static func recipe(for client: Client, executable: String) -> Recipe {
        switch client {
        case .claudeDesktop: Recipe(client: client, file: "~/Library/Application Support/Claude/claude_desktop_config.json", text: entry(in: "mcpServers", executable))
        case .claudeCode: Recipe(client: client, file: nil, text: claudeCodeCommand(executable))
        case .codex: Recipe(client: client, file: "~/.codex/config.toml", text: "[mcp_servers.\(serverName)]\ncommand = \(quoted(executable))\nargs = \(argumentList)")
        case .cursor: Recipe(client: client, file: "~/.cursor/mcp.json", text: entry(in: "mcpServers", executable))
        case .geminiCLI: Recipe(client: client, file: "~/.gemini/settings.json", text: entry(in: "mcpServers", executable))
        case .windsurf: Recipe(client: client, file: "~/.codeium/windsurf/mcp_config.json", text: entry(in: "mcpServers", executable))
        case .vsCode: Recipe(client: client, file: "mcp.json", text: entry(in: "servers", typed: true, executable))
        }
    }

    /// The official way to add a user-wide server to Claude Code.
    static func claudeCodeCommand(_ executable: String) -> String {
        "claude mcp add --transport stdio --scope user \(serverName) -- \(shellSingleQuoted(executable)) " + arguments.map(shellSingleQuoted).joined(separator: " ")
    }

    /// What a person gives an assistant so it connects itself.
    static func prompt(executable: String) -> String {
        "Connect yourself to Verbinal Code, the code-visualization app on this Mac. It is a local stdio MCP server: name `\(serverName)`, command `\(executable)`, arguments `\(argumentList)`; no port, URL or key. Add it to your MCP configuration without removing the servers already there, then reload so it appears. Call `describe_app`, then `start_session` saying who you are and why; I approve the session in Verbinal Code."
    }

    /// An absolute path as one POSIX shell word: spaces kept, no expansion. An embedded single quote is `'\''`.
    static func shellSingleQuoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func entry(in container: String, typed: Bool = false, _ executable: String) -> String {
        let type = typed ? #""type": "stdio", "# : ""
        return #"{ "\#(container)": { "\#(serverName)": { \#(type)"command": \#(quoted(executable)), "args": \#(argumentList) } } }"#
    }
    private static var argumentList: String { "[" + arguments.map(quoted).joined(separator: ", ") + "]" }
    /// A string as JSON writes it, which TOML reads the same.
    private static func quoted(_ s: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(s)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\(s)\""
    }
}

/// Settings ▸ MCP Clients ▸ Other Assistants: each client's file and the lines to add, and a prompt that asks an
/// assistant to connect itself. Verbinal's AssistantRecipesViews.
struct OtherAssistantsSection: View {
    private let executable = MCPIntegrationService.helperPath
    private let svc = MCPIntegrationService()

    var body: some View {
        Section {
            ForEach([AssistantRecipes.Client.codex, .cursor, .geminiCLI, .windsurf, .vsCode]) { client in
                let recipe = AssistantRecipes.recipe(for: client, executable: executable)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(client.name).font(.panelRowTitle)
                        if let file = recipe.file { Text(file).font(.caption.monospaced()).foregroundStyle(.secondary) }
                        Spacer()
                        Button("Copy") { svc.copy(recipe.text) }.controlSize(.small)
                    }
                    Text(recipe.text).font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ask an assistant to connect itself").font(.panelRowTitle)
                    Text("A prompt to paste into any assistant that can edit its own MCP settings.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Copy Prompt") { svc.copy(AssistantRecipes.prompt(executable: executable)) }.controlSize(.small)
            }
        } header: {
            Text("Other Assistants")
        } footer: {
            Text("Add these lines to the client's settings file (merge with the servers already there), then restart or reload the client. Every assistant asks you for a session first.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Settings ▸ MCP Clients ▸ Diagnostics: each link from an assistant to Verbinal Code, checked — with a fix where
/// there is one. Verbinal's MCPDiagnostics.
@MainActor
final class MCPDiagnostics: ObservableObject {
    enum Status { case pass, warn, fail, running }
    enum Fix: String { case turnOn = "Turn On", restart = "Restart Server", register = "Update Config", grant = "Grant Access…", removeSockets = "Remove" }

    struct Check: Identifiable {
        let id: String
        let title: String
        var status: Status
        var detail: String
        var fix: Fix?
    }

    @Published private(set) var checks: [Check] = []
    private let model: AppModel
    private let svc = MCPIntegrationService()

    init(model: AppModel) { self.model = model }

    func run() {
        var c: [Check] = []
        c.append(Check(id: "on", title: "AI agents allowed", status: model.mcpEnabled ? .pass : .fail,
                       detail: model.mcpEnabled ? "Allow external AI agents is on." : "Allow external AI agents is off: no assistant can connect.",
                       fix: model.mcpEnabled ? nil : .turnOn))
        let running = model.mcpRunning
        c.append(Check(id: "server", title: "Server running", status: running ? .pass : (model.mcpEnabled ? .fail : .warn),
                       detail: running ? "Listening at \((model.mcpSocketPath ?? "") as NSString).lastPathComponent." : (model.mcpError ?? "Not running."),
                       fix: model.mcpEnabled && !running ? .restart : nil))
        let advertised = MCPSidecar.read()
        let findable = running && advertised == model.mcpSocketPath
        c.append(Check(id: "sidecar", title: "A bridge can find it", status: findable ? .pass : (running ? .warn : .warn),
                       detail: findable ? "The socket is advertised where a bridge looks." : (running ? "A bridge would find another socket: \(advertised ?? "none")." : "Nothing advertised while the server is off."),
                       fix: running && !findable ? .restart : nil))
        let exe = MCPIntegrationService.helperPath
        c.append(Check(id: "bridge", title: "This app's bridge", status: FileManager.default.isExecutableFile(atPath: exe) ? .pass : .fail,
                       detail: exe, fix: nil))
        switch svc.probeClaudeDesktop() {
        case .entry(let cmd) where cmd == exe:
            c.append(Check(id: "claude", title: "Claude Desktop", status: .pass, detail: "Registered — it launches this app's bridge.", fix: nil))
        case .entry(let cmd):
            c.append(Check(id: "claude", title: "Claude Desktop", status: .warn, detail: "Registered with another copy: \(cmd).", fix: .register))
        case .noEntry, .fileMissing:
            c.append(Check(id: "claude", title: "Claude Desktop", status: .warn, detail: "Not registered (only needed if you use Claude Desktop).", fix: .register))
        case .noAccess:
            c.append(Check(id: "claude", title: "Claude Desktop", status: .warn, detail: "Not checked: grant access to Claude's config folder to check.", fix: .grant))
        case .unreadable(let m):
            c.append(Check(id: "claude", title: "Claude Desktop", status: .fail, detail: "Its config can't be read: \(m)", fix: nil))
        }
        let others = OtherCopies.now()
        c.append(Check(id: "copies", title: "Other copies running", status: others == nil ? .pass : .warn,
                       detail: others.map(OtherCopies.warning) ?? "None — assistants reach this one.", fix: nil))
        let stale = Self.leftoverSockets(current: model.mcpSocketPath)
        c.append(Check(id: "sockets", title: "Leftover sockets", status: stale.isEmpty ? .pass : .warn,
                       detail: stale.isEmpty ? "None." : "\(stale.count) from earlier runs that ended without cleaning up.",
                       fix: stale.isEmpty ? nil : .removeSockets))
        c.append(Check(id: "roundtrip", title: "Live round trip", status: running ? .running : .warn,
                       detail: running ? "Checking…" : "Needs the server running.", fix: nil))
        checks = c
        if running {
            Task {
                let result = await model.mcpService?.selfTest() ?? "Server not running."
                update("roundtrip") { $0.status = result.hasPrefix("OK") ? .pass : .fail; $0.detail = result }
            }
        }
    }

    func apply(_ fix: Fix) {
        switch fix {
        case .turnOn: model.setMCPEnabled(true)
        case .restart: model.setMCPEnabled(false); model.setMCPEnabled(true)
        case .register: try? svc.registerClaudeDesktop()
        case .grant: try? svc.grantConfigAccess()
        case .removeSockets: for path in Self.leftoverSockets(current: model.mcpSocketPath) { try? FileManager.default.removeItem(atPath: path) }
        }
        run()
    }

    private func update(_ id: String, _ change: (inout Check) -> Void) {
        guard let i = checks.firstIndex(where: { $0.id == id }) else { return }
        change(&checks[i])
    }

    /// Sockets left by earlier runs: `mcp-<pid>.sock` whose process is gone — never the live one, nor another
    /// running instance's.
    nonisolated static func leftoverSockets(current: String?, in dirs: [URL] = MCPSidecar.hostCandidates()) -> [String] {
        dirs.flatMap { dir -> [String] in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            return names.compactMap { name -> String? in
                guard name.hasPrefix("mcp-"), name.hasSuffix(".sock"),
                      let pid = Int32(name.dropFirst(4).dropLast(5)) else { return nil }
                let path = dir.appendingPathComponent(name).path
                guard path != current, kill(pid, 0) != 0, errno == ESRCH else { return nil }
                return path
            }
        }
    }
}

struct MCPDiagnosticsSection: View {
    @StateObject private var diagnostics: MCPDiagnostics

    init(model: AppModel) { _diagnostics = StateObject(wrappedValue: MCPDiagnostics(model: model)) }

    var body: some View {
        Section {
            ForEach(diagnostics.checks) { check in
                HStack(alignment: .top, spacing: 8) {
                    icon(check.status).frame(width: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(check.title)
                        Text(check.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if let fix = check.fix { Button(fix.rawValue) { diagnostics.apply(fix) }.controlSize(.small) }
                }
            }
            HStack { Spacer(); Button("Re-check") { diagnostics.run() }.controlSize(.small) }
        } header: {
            Text("Diagnostics")
        } footer: {
            Text("Assistants reach Verbinal Code by launching its bridge (… mcp), which finds the running app's socket. These check each link in that chain.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .onAppear { diagnostics.run() }
    }

    @ViewBuilder private func icon(_ status: MCPDiagnostics.Status) -> some View {
        switch status {
        case .pass: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .warn: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .fail: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .running: ProgressView().controlSize(.small)
        }
    }
}
