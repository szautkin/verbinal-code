import SwiftUI

/// MCP integration settings — turn the control surface on, register Verbinal with Claude Desktop /
/// Claude Code (no hand-pasted JSON), and self-test. Mirrors canfar-mac's flow on one screen.
struct MCPSettingsView: View {
    @ObservedObject var model: AppModel
    private let svc = MCPIntegrationService()

    @State private var actionNote: String?
    @State private var actionError: String?
    @State private var selfTestResult: String?
    @State private var testing = false
    @State private var probe = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                enableSection
                if model.mcpEnabled {
                    claudeDesktopSection
                    claudeCodeSection
                    verifySection
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 560, height: 580)
        .background(Color(red: 0.11, green: 0.12, blue: 0.14))
        .onAppear { refreshProbe() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "wand.and.rays").font(.title2).foregroundStyle(.tint)
                Text("AI agent (MCP) integration").font(.headline)
            }
            Text("Let an MCP client (Claude Desktop / Claude Code) drive the 3D board, code view, and shape legend. Verbinal stays private until you turn this on.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var enableSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: Binding(get: { model.mcpEnabled }, set: { model.setMCPEnabled($0) })) {
                    Text("Allow external AI agents").font(.system(size: 13, weight: .medium))
                }.toggleStyle(.switch)
                HStack(spacing: 6) {
                    Image(systemName: model.mcpRunning ? "circle.fill" : "circle")
                        .font(.caption2).foregroundStyle(model.mcpRunning ? .green : .secondary)
                    Text(model.mcpRunning ? "Server running" : "Server off")
                        .font(.caption).foregroundStyle(.secondary)
                    if let p = model.mcpSocketPath {
                        Text("· \((p as NSString).lastPathComponent)").font(.caption2.monospaced()).foregroundStyle(.tertiary)
                    }
                }
            }.padding(6)
        }
    }

    private var claudeDesktopSection: some View {
        GroupBox("Claude Desktop") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Adds a “\(MCPIntegrationService.serverKey)” entry to claude_desktop_config.json pointing at this app (a .bak backup is written first).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button {
                        do { try svc.registerClaudeDesktop(); actionNote = "Registered — restart Claude Desktop to load the tools."; actionError = nil; refreshProbe() }
                        catch { actionError = error.localizedDescription }
                    } label: { Label("Register with Claude Desktop", systemImage: "gearshape.2") }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                    Button("Copy snippet") { svc.copy(svc.desktopSnippet()) }.controlSize(.small)
                    Button("Reveal") { svc.revealDesktopConfig() }.controlSize(.small)
                    Button("Open Claude") { svc.openClaude() }.controlSize(.small)
                }
                Text(probe).font(.caption2.monospaced()).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                if let n = actionNote { Label(n, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green) }
                if let e = actionError { Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red) }
            }.padding(6)
        }
    }

    private var claudeCodeSection: some View {
        GroupBox("Claude Code (CLI)") {
            VStack(alignment: .leading, spacing: 8) {
                Text("~/.claude.json holds auth tokens, so run the official command instead:")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(alignment: .top) {
                    Text(svc.claudeCodeAddCommand()).font(.caption2.monospaced()).textSelection(.enabled)
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Copy") { svc.copy(svc.claudeCodeAddCommand()) }.controlSize(.small)
                }
                .padding(8).background(.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
            }.padding(6)
        }
    }

    private var verifySection: some View {
        GroupBox("Verify") {
            HStack {
                Button {
                    testing = true
                    Task { selfTestResult = await model.mcpService?.selfTest() ?? "Server not running."; testing = false }
                } label: {
                    if testing { HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Testing…") } }
                    else { Label("Self-test", systemImage: "stethoscope") }
                }.controlSize(.small).disabled(testing)
                if let r = selfTestResult {
                    Label(r, systemImage: r.hasPrefix("OK") ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.caption).foregroundStyle(r.hasPrefix("OK") ? .green : .red)
                }
                Spacer()
            }.padding(6)
        }
    }

    private func refreshProbe() {
        switch svc.probeClaudeDesktop() {
        case .fileMissing:      probe = "Not registered (no Claude Desktop config found yet)."
        case .noEntry:          probe = "Config found, Verbinal not registered yet."
        case .entry(let cmd):   probe = "Registered → \(cmd)"
        case .unreadable(let m): probe = "Config unreadable: \(m)"
        }
    }
}
