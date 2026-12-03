import SwiftUI
import AppKit

/// Verbinal's trailing toolbar cluster — robot · inspector · gear · About — in Verbinal's order and with its icons
/// (ContentViewToolbars), so the family's toolbars read the same. Drawn in this toolbar's `ToolbarIconStyle`: Verbinal's
/// secondary-gray icons looked exactly like the disabled tools beside them here.

/// The robot: what assistants proposed that waits for the person, with Verbinal's red count badge and a one-shot
/// bounce whenever the count changes; tinted while any assistant is connected. A click opens the AI Agent popover:
/// the pending changes (Apply / Reject), who is connected (Close), and the way to the logs and settings.
struct AgentToolbarButton: View {
    @ObservedObject var queue: ProposalQueue = .shared
    @ObservedObject var agents: AgentConnections = .shared
    @ObservedObject var model: AppModel = .shared
    @SwiftUI.Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var show = false

    var body: some View {
        let count = queue.pending.count
        Button { show.toggle() } label: {
            ZStack(alignment: .topTrailing) {
                AgentIcon.image
                    .foregroundStyle(agents.connections.isEmpty ? Color.primary : Color.accentColor)
                    .symbolEffect(.bounce, value: reduceMotion ? 0 : count)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 9, weight: .bold))
                        .contentTransition(.numericText())
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Color.red, in: Capsule())
                        .foregroundStyle(.white)
                        .offset(x: 9, y: -7)
                        .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: count)
        }
        .buttonStyle(ToolbarIconStyle(on: show))
        .accessibilityLabel(count > 0 ? "AI Agent — \(count) pending changes" : "AI Agent")
        .help(count > 0 ? "Pending changes — what your assistant proposed that waits for your approval"
                        : "AI Agent — who is connected, what waits for you, the session logs")
        .popover(isPresented: $show, arrowEdge: .bottom) { AgentPopover(queue: queue, model: model) }
        .pointable("toolbar.agent", opens: "AI Agent")
        .uiPresented("AI Agent", .popover, isPresented: $show)   // open_ui / close_ui "AI Agent"
    }
}

/// The robot's popover — Verbinal's Pending changes, with who is connected and the way on.
struct AgentPopover: View {
    @ObservedObject var queue: ProposalQueue
    @ObservedObject var model: AppModel
    @State private var confirming: ProposalQueue.Proposal?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                AgentIcon.image.font(.title3).foregroundStyle(.tint)
                Text("AI Agent").font(.headline)
                Spacer()
                Circle().fill(model.mcpRunning ? Color.green : Color.secondary).frame(width: 7, height: 7)
                Text(model.mcpEnabled ? (model.mcpRunning ? "On" : "Starting…") : "Off").font(.caption).foregroundStyle(.secondary)
            }
            if !model.mcpEnabled {
                HStack {
                    Text("External AI agents are off.").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Turn On") { model.setMCPEnabled(true) }.controlSize(.small)
                }
            }

            section("Pending changes") {
                if queue.pending.isEmpty {
                    Text("Nothing is waiting for you.").font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(queue.pending) { p in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(p.agent).font(.callout.weight(.medium))
                                Text("· \(p.kind.heldBecause)").font(.caption).foregroundStyle(p.isDestructive ? .red : .secondary)
                                Spacer()
                                Button("Reject") { queue.reject(p.id) }.controlSize(.small)
                                Button(p.isDestructive ? "Apply…" : "Apply") {
                                    if p.isDestructive { confirming = p } else { queue.apply(p.id) }
                                }.controlSize(.small)
                            }
                            Text(p.summary).font(.caption.monospaced()).lineLimit(2).textSelection(.enabled)
                            Text("Why: \(p.why)").font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            section("Connected assistants") { ConnectedAssistantsList() }

            Divider()
            HStack {
                Button("Session Logs…") { SessionLogsWindow.shared.show() }
                Spacer()
                Button("AI Agent Settings…") { SettingsWindowController.shared.show(.agent) }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 420)
        .confirmationDialog("Apply a change that removes or resets?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            presenting: confirming) { p in
            Button("Apply", role: .destructive) { queue.apply(p.id) }
        } message: { p in Text("\(p.summary)\n\nThis cannot be undone from here.") }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            content()
        }
    }
}

/// The gear: Settings (⌘,) — Verbinal's settings item, in every toolbar.
struct SettingsToolbarButton: View {
    var body: some View {
        Button { SettingsWindowController.shared.show() } label: { Image(systemName: "gearshape") }
            .pointable("toolbar.settings")
            .buttonStyle(ToolbarIconStyle())
            .help("Open Settings (⌘,)")
            .accessibilityLabel("Settings")
    }
}

/// About — Verbinal's info.circle item.
struct AboutToolbarButton: View {
    var body: some View {
        Button { (NSApp.delegate as? AppDelegate)?.showAbout() } label: { Image(systemName: "info.circle") }
            .pointable("toolbar.about")
            .buttonStyle(ToolbarIconStyle())
            .help("About Verbinal Code")
            .accessibilityLabel("About Verbinal Code")
    }
}
