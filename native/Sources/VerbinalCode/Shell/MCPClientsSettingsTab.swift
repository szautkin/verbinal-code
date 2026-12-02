import SwiftUI

/// Settings ▸ MCP Clients — Verbinal's tab for setting a client up: register Verbinal Code with Claude Desktop (no
/// hand-pasted JSON), the Claude Code command, and a self-test. The App Store build is sandboxed, so registering
/// Claude Desktop needs a one-time folder grant first.
struct MCPClientsSettingsTab: View {
    @ObservedObject var model: AppModel
    private let svc = MCPIntegrationService()

    @State private var hasAccess = false
    @State private var actionNote: String?
    @State private var actionError: String?
    @State private var selfTestResult: String?
    @State private var testing = false
    @State private var probe = ""

    var body: some View {
        Form {
            if !model.mcpEnabled {
                Section {
                    Text("Turn on Allow external AI agents first (AI Agent tab) — then set a client up here.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Turn On") { model.setMCPEnabled(true) }
                }
            }
            MCPDiagnosticsSection(model: model)
            claudeDesktopSection
            claudeCodeSection
            OtherAssistantsSection()
            verifySection
        }
        .formStyle(.grouped)
        .onAppear { hasAccess = svc.hasConfigAccess; refreshProbe() }
    }

    private var claudeDesktopSection: some View {
        Section("Claude Desktop") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Adds a “\(MCPIntegrationService.serverKey)” entry to claude_desktop_config.json pointing at this app (a .bak backup is written first).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

                // Step 1 — grant access to Claude's config folder. Required because the App Store build is
                // sandboxed and can't otherwise write outside its container.
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: hasAccess ? "checkmark.circle.fill" : "1.circle")
                            .foregroundStyle(hasAccess ? .green : .secondary)
                        Button(hasAccess ? "Re-grant folder access…" : "Grant access to Claude config folder…") {
                            do {
                                try svc.grantConfigAccess(); hasAccess = svc.hasConfigAccess
                                actionNote = nil; actionError = nil; refreshProbe()
                            } catch MCPConfigError.cancelled {
                                // user dismissed the panel — not an error
                            } catch { actionError = error.localizedDescription }
                        }.controlSize(.small)
                    }
                    Text("Sandboxed for the App Store, Verbinal Code needs a one-time grant to write Claude's config folder (~/Library/Application Support/Claude).")
                        .font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                }

                // Step 2 — register (needs the grant from step 1).
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "2.circle").foregroundStyle(.secondary)
                        Button {
                            do { try svc.registerClaudeDesktop(); actionNote = "Registered — restart Claude Desktop to load the tools."; actionError = nil; refreshProbe() }
                            catch { actionError = error.localizedDescription }
                        } label: { Label("Register with Claude Desktop", systemImage: "gearshape.2") }
                            .buttonStyle(.borderedProminent).controlSize(.small).disabled(!hasAccess)
                            .pointable("settings.clients.claudeDesktop.register")
                        Button("Copy snippet") { svc.copy(svc.desktopSnippet()) }.controlSize(.small)
                        Button("Reveal") { svc.revealDesktopConfig() }.controlSize(.small)
                        Button("Open Claude") { svc.openClaude() }.controlSize(.small)
                    }
                    Text(probe).font(.caption2.monospaced()).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                    if let n = actionNote { Label(n, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.green) }
                    if let e = actionError { Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red) }
                }
            }
        }
    }

    private var claudeCodeSection: some View {
        Section("Claude Code") {
            VStack(alignment: .leading, spacing: 8) {
                Text("~/.claude.json holds auth tokens, so run the official command instead (no folder grant needed):")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top) {
                    Text(svc.claudeCodeAddCommand()).font(.caption2.monospaced()).textSelection(.enabled)
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Copy") { svc.copy(svc.claudeCodeAddCommand()) }.controlSize(.small)
                }
                .padding(8).background(.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private var verifySection: some View {
        Section("Verify") {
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
            }
        }
    }

    private func refreshProbe() {
        switch svc.probeClaudeDesktop() {
        case .noAccess:          probe = "Grant folder access (step 1) to check / register."
        case .fileMissing:       probe = "No claude_desktop_config.json in the granted folder yet (Register will create it)."
        case .noEntry:           probe = "Config found, Verbinal Code not registered yet."
        case .entry(let cmd):    probe = "Registered → \(cmd)"
        case .unreadable(let m): probe = "Config unreadable: \(m)"
        }
    }
}
