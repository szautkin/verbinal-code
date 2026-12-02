import AppKit
import SwiftUI

/// Connect an AI Agent — Verbinal's guided setup (canfar-mac MCPSetupWizard): turn agents on, pick the client, set it
/// up, check every link. Help ▸ Connect an AI Agent… and the empty window's "Connect an AI Agent…" open it; Settings ▸
/// MCP Clients keeps every option for later. Plan I3.
struct AgentSetupWizard: View {
    @ObservedObject var model: AppModel
    var close: () -> Void = {}
    @State private var step: Step = .enable
    @State private var client: Client = .claudeDesktop
    @State private var note: String?
    @State private var problem: String?
    private let svc = MCPIntegrationService()

    enum Step: Int, CaseIterable {
        case enable, pickClient, configure, verify
        var title: String {
            switch self {
            case .enable: "Allow AI agents"
            case .pickClient: "Pick your client"
            case .configure: "Configure"
            case .verify: "Verify"
            }
        }
    }

    enum Client: String, CaseIterable, Identifiable {
        case claudeDesktop, claudeCode, other
        var id: String { rawValue }
        var name: String {
            switch self {
            case .claudeDesktop: "Claude Desktop"
            case .claudeCode: "Claude Code"
            case .other: "Another assistant"
            }
        }
        var icon: String {
            switch self {
            case .claudeDesktop: "menubar.dock.rectangle"
            case .claudeCode: "terminal"
            case .other: "ellipsis.bubble"
            }
        }
        var blurb: String {
            switch self {
            case .claudeDesktop: "The desktop chat app. Verbinal Code can update its config for you."
            case .claudeCode: "The CLI coding agent. Run one command to register Verbinal Code."
            case .other: "Codex, Cursor, Gemini CLI, Windsurf, VS Code, or any other: its settings, or a prompt."
            }
        }
        var relaunch: String {
            self == .other ? "Now reload your assistant's MCP servers, or restart it, then confirm the Verbinal Code tools appear."
                : "Now fully quit and relaunch \(name), then confirm the Verbinal Code tools appear."
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView { stepBody.padding(24).frame(maxWidth: .infinity, alignment: .leading) }
            Divider()
            footer
        }
        .frame(width: 580, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { if model.mcpEnabled, step == .enable { step = .pickClient } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                AgentIcon.image.font(.title2)
                Text("Connect an AI Agent").font(.title2.weight(.semibold))
            }
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.self) { s in
                    Text("\(s.rawValue + 1). \(s.title)")
                        .font(.caption.weight(s == step ? .semibold : .regular))
                        .foregroundStyle(s == step ? .primary : .secondary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(s == step ? Color.accentColor.opacity(0.25) : .clear, in: Capsule())
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var stepBody: some View {
        switch step {
        case .enable:
            VStack(alignment: .leading, spacing: 14) {
                Text("An assistant — Claude, Codex, Cursor… — drives CodeWorld and the editor through Verbinal Code's MCP server, on your terms: it asks you for a session first, every change says why, and you decide what it may change without asking (Settings ▸ AI Agent).")
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Allow external AI agents", isOn: Binding(get: { model.mcpEnabled }, set: { model.setMCPEnabled($0) }))
                    .toggleStyle(.switch)
                    .pointable("setup.allow")
                if model.mcpEnabled {
                    Label(model.mcpRunning ? "The server is running." : (model.mcpError ?? "Starting…"),
                          systemImage: model.mcpRunning ? "checkmark.circle.fill" : "hourglass")
                        .foregroundStyle(model.mcpRunning ? .green : .secondary)
                }
                if let others = OtherCopies.now() {
                    Label(OtherCopies.warning(others), systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        case .pickClient:
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Client.allCases) { c in
                    Button { client = c } label: {
                        HStack(spacing: 12) {
                            Image(systemName: c.icon).font(.title2).frame(width: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.name).font(.headline)
                                Text(c.blurb).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if client == c { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                        }
                        .padding(12)
                        .background(client == c ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointable("setup.client.\(c.rawValue)")
                }
            }
        case .configure:
            configure
        case .verify:
            VStack(alignment: .leading, spacing: 12) {
                Text(client.relaunch).fixedSize(horizontal: false, vertical: true)
                Form { MCPDiagnosticsSection(model: model) }
                    .formStyle(.grouped)
                    .frame(minHeight: 320)
            }
        }
    }

    @ViewBuilder private var configure: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch client {
            case .claudeDesktop:
                Text("Verbinal Code adds itself to Claude Desktop's config (claude_desktop_config.json), keeping a backup and the servers already there.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if !svc.hasConfigAccess {
                        Button("Grant Access…") {
                            do { try svc.grantConfigAccess(); problem = nil } catch { problem = error.localizedDescription }
                        }
                    }
                    Button { register() } label: { Label("Register with Claude Desktop", systemImage: "gearshape.2") }
                        .buttonStyle(.borderedProminent)
                        .pointable("setup.claudeDesktop.register")
                    Button("Copy snippet") { svc.copy(svc.desktopSnippet()); note = "Copied — paste it into the config yourself." }
                }
            case .claudeCode:
                Text("Run this once in Terminal:")
                command(svc.claudeCodeAddCommand())
            case .other:
                Text("Add Verbinal Code to your assistant's MCP settings — each client's lines are below — or paste the prompt into it and let it set itself up.")
                    .fixedSize(horizontal: false, vertical: true)
                Form { OtherAssistantsSection() }.formStyle(.grouped).frame(minHeight: 300)
            }
            if let note { Label(note, systemImage: "checkmark.circle").foregroundStyle(.green) }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func command(_ text: String) -> some View {
        HStack(alignment: .top) {
            Text(text).font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Copy") { svc.copy(text); note = "Copied — paste it into Terminal." }.controlSize(.small)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
    }

    private func register() {
        do { try svc.registerClaudeDesktop(); note = "Registered — quit and relaunch Claude Desktop."; problem = nil }
        catch { problem = error.localizedDescription }
    }

    private var footer: some View {
        HStack {
            Button("Settings ▸ MCP Clients") { SettingsWindowController.shared.show(.mcpClients) }
                .buttonStyle(.link)
            Spacer()
            if step != .enable { Button("Back") { step = Step(rawValue: step.rawValue - 1) ?? .enable; note = nil } }
            if step == .verify {
                Button("Done") { close() }.keyboardShortcut(.defaultAction)
            } else {
                Button("Continue") { step = Step(rawValue: step.rawValue + 1) ?? .verify; note = nil }
                    .keyboardShortcut(.defaultAction)
                    .disabled(step == .enable && !model.mcpEnabled)
                    .pointable("setup.continue")
            }
        }
        .padding(16)
    }
}

/// The wizard's window — Help ▸ Connect an AI Agent…, and open_ui "Connect an AI Agent".
@MainActor
final class AgentSetupWindow {
    static let shared = AgentSetupWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 560), styleMask: [.titled, .closable],
                             backing: .buffered, defer: false)
            w.title = "Connect an AI Agent"
            w.appearance = NSAppearance(named: .darkAqua)
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: AgentSetupWizard(model: .shared, close: { [weak w] in w?.close() }))
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
