import SwiftUI
import AppKit

/// Settings — the same window as Verbinal's: toolbar tabs (General, AI Agent, MCP Clients, About), each a grouped Form,
/// with Verbinal's tab names and icons (plan: dev_info/verbinal-ui-parity-plan.md). Opened at a tab with
/// `show(_:)`, as Verbinal's `settingsSection` does (Help ▸ Connect an AI Agent… → MCP Clients).
enum SettingsSection: String, CaseIterable {
    case general, agent, mcpClients, about

    var title: String {
        switch self {
        case .general: "General"
        case .agent: "AI Agent"
        case .mcpClients: "MCP Clients"
        case .about: "About"
        }
    }

    var image: NSImage? {
        switch self {
        case .general: NSImage(systemSymbolName: "gear", accessibilityDescription: title)
        case .agent: AgentIcon.nsImage
        case .mcpClients: NSImage(systemSymbolName: "network", accessibilityDescription: title)
        case .about: NSImage(systemSymbolName: "info.circle", accessibilityDescription: title)
        }
    }

    @MainActor var view: AnyView {
        let model = AppModel.shared
        let content: AnyView = switch self {
        case .general: AnyView(GeneralSettingsTab(model: model))
        case .agent: AnyView(AgentSettingsTab(model: model))
        case .mcpClients: AnyView(MCPClientsSettingsTab(model: model))
        case .about: AnyView(AboutSettingsTab())
        }
        // 600 × 580 is the size the window opens at; the content follows the window's width, so a narrower window
        // wraps the text instead of cutting it off at both edges.
        return AnyView(content.frame(minWidth: 520, idealWidth: 600, maxWidth: .infinity,
                                     minHeight: 480, idealHeight: 580, maxHeight: .infinity))
    }
}

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private var tabs: NSTabViewController?

    /// Brings Settings forward — at `section`, or where the person left it.
    func show(_ section: SettingsSection? = nil) {
        if window == nil { build() }
        if let section, let i = SettingsSection.allCases.firstIndex(of: section) { tabs?.selectedTabViewItemIndex = i }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The tab showing, while Settings is open — the pointer's `settings.<tab>` screen.
    var currentSection: SettingsSection? {
        guard window?.isVisible == true, let i = tabs?.selectedTabViewItemIndex, SettingsSection.allCases.indices.contains(i) else { return nil }
        return SettingsSection.allCases[i]
    }

    func close() { window?.close() }

    private func build() {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        for section in SettingsSection.allCases {
            let host = NSHostingController(rootView: section.view)
            // The tab controller sizes the window to the tab's preferred size. A hosting controller reports none
            // unless asked, and the window kept a default 500 pt while every tab drew 600, cutting both edges
            // (seen 2026-12-02).
            host.sizingOptions = [.preferredContentSize]
            host.title = section.title
            let item = NSTabViewItem(viewController: host)
            item.label = section.title
            item.image = section.image
            item.identifier = section.rawValue
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(PointableID.Window.settings.identifier)   // the pointer's Settings
        window.center()
        self.tabs = tabs
        self.window = window
    }
}

// MARK: - General

struct GeneralSettingsTab: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("Watch repositories for changes", isOn: $model.watchEnabled)
                Picker("Render", selection: Binding(get: { model.drawnRenderDetail }, set: { model.setRenderDetail($0) })) {
                    ForEach(RenderDetail.allCases) { d in
                        Label { Text(d.title) } icon: { RenderDetailIcon(detail: d).frame(width: 13, height: 13) }.tag(d)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(model.renderDetailFixedByStage)   // the same rule as the board's pair: a stage keeps Detailed
                if model.renderDetailFixedByStage {
                    Text("An island is on the stage — it is always drawn in full detail. Step out (Esc) to choose for the map.")
                        .formNote()
                }
            } header: {
                Text("Repositories")
            } footer: {
                Text("Watching redraws CodeWorld when files change on disk. Detailed draws every file as its own building with full light; Optimized shows a large island's folders as shapes (double-click one to open it) and lightens the light — also under the projection globe, bottom right. A repository over 60,000 files opens with its folders as islands — enter one to read the calls inside it.")
                    .formNote()
            }
            GitGlowSettingsSection(model: model)
            Section {
                Toggle("Auto-save code edits", isOn: $model.autosaveCodeEdits)
            } header: {
                Text("Editor")
            }
            Section {
                Button("Show the Control Hints Again") { model.controlHintsSeen = false }
                    .disabled(!model.controlHintsSeen)
            } header: {
                Text("Help")
            } footer: {
                Text("Help ▸ What Verbinal Code Can Do… lists every control.").formNote()
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - AI Agent

/// Verbinal's Settings ▸ AI Agent: the server switch, who is connected, and the assistants' sessions.
struct AgentSettingsTab: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("Allow external AI agents", isOn: Binding(get: { model.mcpEnabled }, set: { model.setMCPEnabled($0) }))
                    .pointable("settings.agent.allow")
                HStack(spacing: 6) {
                    Image(systemName: model.mcpRunning ? "circle.fill" : "circle")
                        .font(.caption2).foregroundStyle(model.mcpRunning ? .green : .secondary)
                    Text(model.mcpRunning ? "Server running" : "Server off").font(.caption).foregroundStyle(.secondary)
                }
                if model.mcpEnabled, !model.mcpRunning, let e = model.mcpError {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.orange)
                }
                if model.mcpEnabled, let others = OtherCopies.now() {   // Verbinal's: a bridge may reach the other one
                    Label(OtherCopies.warning(others), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("MCP Server")
            } footer: {
                Text("When enabled, MCP-compatible AI clients (Claude Desktop, Claude Code, …) can call into Verbinal Code, which runs as a local MCP server on this Mac. Each assistant asks you for a session first; MCP Clients sets a client up.")
                    .formNote()
            }
            if model.mcpEnabled {
                Section("Connected Assistants") { ConnectedAssistantsList() }
                ChangePermissionsSection()
                AutonomySection()
                ActivityHistorySection()
                RecentActivitySection()
                SessionsSection()
                SessionInstructionsSection()
                AIGuideSection()
            }
            SessionLogsSection()   // past sessions stay readable with the server off
            if model.mcpEnabled {
                Section {
                    LabeledContent("Socket") {
                        Text(model.mcpSocketPath.map { ($0 as NSString).lastPathComponent } ?? "—")
                            .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    AuditStreamRow()
                } header: {
                    Text("Diagnostics")
                } footer: {
                    Text("A bridge's frames are traced to its client's log with VERBINAL_MCP_TRACE=1 — method, id and size, never the content.")
                        .formNote().textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - About

struct AboutSettingsTab: View {
    @State private var showTerms = false

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            if let icon = NSApp.applicationIconImage { Image(nsImage: icon).resizable().frame(width: 96, height: 96) }
            Text(AppInfo.name).font(.title.weight(.semibold))
            Text(AppInfo.current.marketing == AppInfo.Version.development ? "Development build" : "Version \(AppInfo.current.display)")
                .foregroundStyle(.secondary)
            if let commit = AppInfo.current.commit {
                Text("Built from commit \(commit)").font(.caption.monospaced()).foregroundStyle(.tertiary).textSelection(.enabled)
            }
            Text("Your repository as a living 3D world, with an editor built in — and an optional AI agent connection that stays on your Mac.")
                .multilineTextAlignment(.center).frame(maxWidth: 420).padding(.top, 4)
            Text(AppInfo.copyright + " · " + AppInfo.licenseLine).font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 460)
            HStack(spacing: 12) {
                Button("Verbinal Code Help") { NSWorkspace.shared.open(AppLinks.help) }
                Button("Privacy Policy") { NSWorkspace.shared.open(AppLinks.privacy) }
                Button(LegalText.english.termsLink) { showTerms = true }   // the Terms the person accepted, in the app
                    .pointable("settings.about.terms", opens: "Terms of Use")
                Button("Report an Issue") { NSWorkspace.shared.open(AppLinks.reportIssue) }
            }
            .padding(.top, 6)
            .sheet(isPresented: $showTerms) { LegalDocumentSheet() }
            .uiPresented("Terms of Use", .sheet, isPresented: $showTerms)   // open_ui / close_ui "Terms of Use"
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .background(Color(nsColor: .windowBackgroundColor))   // like the Form tabs: its own background, never see-through
    }
}
