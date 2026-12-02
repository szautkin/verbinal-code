import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Settings ▸ AI Agent ▸ Session Logs: the way in to every assistant session's log. Shown whether or not the server
/// runs — the logs of past sessions stay readable. Verbinal's SessionLogsSection.
struct SessionLogsSection: View {
    var body: some View {
        Section {
            Button("Show Session Logs…") { SessionLogsWindow.shared.show() }
        } header: {
            Text("Session Logs")
        } footer: {
            Text("A log of each assistant's session: everything that happened while it was connected — each call and its outcome, each change and why, the app's decisions, and the connection coming and going. Kept 10 days, and 10 MB in all; the assistant reads its own with get_session_log. End Session ends an allowed session at once.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Every assistant session kept, what happened in each and why — to read, export or delete. Verbinal's
/// SessionLogsView: the sessions on the left, the selected log on the right, filtered.
struct SessionLogsView: View {
    @ObservedObject var store: SessionLogStore
    @ObservedObject var approvals: SessionApprovals
    @State private var selection: UUID?

    init(store: SessionLogStore? = nil, approvals: SessionApprovals? = nil, selection: UUID? = nil) {
        self.store = store ?? .shared
        self.approvals = approvals ?? .shared
        _selection = State(initialValue: selection)
    }
    @State private var show: Show = .all
    @State private var confirmingDelete = false
    @State private var confirmingDeleteAll = false

    /// Verbinal's filters — the same SessionLogFilter get_session_log uses.
    enum Show: String, CaseIterable, Identifiable {
        case all, changes, decisions, failures, calls
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "All"
            case .changes: "Changes"
            case .decisions: "Decisions"
            case .failures: "Failures"
            case .calls: "Calls"
            }
        }
        func keeps(_ e: SessionLogEntry) -> Bool { SessionLogFilter(only: rawValue).keeps(e) }
    }

    private var logs: [SessionLogStore.Summary] { _ = store.revision; return store.list() }
    private func isOpen(_ id: UUID) -> Bool { approvals.approval(for: id) != nil }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HStack(spacing: 0) {
                sessions.frame(width: 280)
                Divider()
                detail
            }
        }
        .frame(minWidth: 860, minHeight: 540)
        .background(Color(nsColor: .windowBackgroundColor))
        .confirmationDialog("Delete this session's log?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) { if let s = selection { store.delete([s], isOpen: isOpen); selection = nil } }
        } message: { Text("This cannot be undone.") }
        .confirmationDialog("Delete every closed session's log?", isPresented: $confirmingDeleteAll) {
            Button("Delete", role: .destructive) { store.delete(logs.map(\.id), isOpen: isOpen); selection = nil }
        } message: { Text("This cannot be undone. Open sessions keep their logs.") }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text("Session Logs").font(.headline)
            Spacer()
            Menu("Export") {
                Button("Export as Text…") { export(.text) }
                Button("Export as JSON Lines…") { export(.jsonLines) }
            }
            .fixedSize()
            .disabled(selection == nil)
            Button("End Session") { if let s = selection { approvals.end(s, why: .byPerson) } }
                .disabled(selection.map { !isOpen($0) } ?? true)
            Button("Delete…", role: .destructive) { confirmingDelete = true }
                .disabled(selection.map(isOpen) ?? true)
            Button("Delete All Closed…", role: .destructive) { confirmingDeleteAll = true }
                .disabled(!logs.contains { !isOpen($0.id) })
            Button("Show in Finder") {
                let target = selection.map(store.url) ?? store.directory
                NSWorkspace.shared.activateFileViewerSelecting([target])
            }
        }
        .padding(10)
    }

    private var sessions: some View {
        List(selection: $selection) {
            ForEach(logs) { log in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(log.header.agent + (log.header.model.map { " · \($0)" } ?? "")).font(.panelRowTitle)
                        Spacer()
                        if isOpen(log.id) {
                            Text("Open").font(.caption2.weight(.semibold)).foregroundStyle(.green)
                        } else if log.header.allowedAt == nil {
                            Text("Declined").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    if let purpose = log.header.purpose { Text(purpose).font(.caption).lineLimit(2) }
                    Text(log.last.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                    Text([Self.count(log.calls, "call"), Self.count(log.changes, "change"), Self.count(log.failures, "failure"),
                          ByteCountFormatter.string(fromByteCount: Int64(log.bytes), countStyle: .file)].joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)
                .tag(log.id)
            }
        }
        .overlay {
            if logs.isEmpty {
                ContentUnavailableView("No Session Logs", systemImage: "list.bullet.rectangle",
                                       description: Text("A log is kept for each assistant that connects over MCP."))
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let id = selection, let (header, entries) = store.read(id) {
            let _ = store.revision
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(header.agent) via \(header.client)").font(.headline)
                    Text("Verbinal Code \(header.app) · macOS \(header.macOS)\(header.mcpVersion.map { " · MCP \($0)" } ?? "")")
                        .font(.caption).foregroundStyle(.secondary)
                    if !header.instructions.isEmpty {
                        Text("Instructions: \(header.instructions)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                Picker("Show", selection: $show) { ForEach(Show.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).fixedSize()
                List(entries.filter(show.keeps).reversed()) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(entry.at.formatted(date: .omitted, time: .standard)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.line).font(.callout).foregroundStyle(entry.isFailure ? .red : .primary).textSelection(.enabled)
                            let codes = [entry.who.map { "by \(Self.whoText($0))" }, entry.why.map { "why: \($0)" },
                                         entry.tag.map { MCPServer.meaning(of: $0) }, entry.retry.map { "retry: \($0)" }].compactMap { $0 }
                            if !codes.isEmpty { Text(codes.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ContentUnavailableView("Select a Session", systemImage: "sidebar.left")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    static func whoText(_ who: SessionLogEntry.Who) -> String {
        switch who {
        case .assistant: "this assistant"
        case .anotherAssistant: "another assistant"
        case .person: "you"
        case .app: "the app"
        }
    }

    static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    private func export(_ format: SessionLogStore.ExportFormat) {
        guard let id = selection, let data = store.export(id, as: format) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "session-\(id.uuidString.prefix(8)).\(format == .text ? "txt" : "jsonl")"
        panel.allowedContentTypes = [format == .text ? .plainText : UTType(filenameExtension: "jsonl") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// The Session Logs window — its own window, larger than Settings.
@MainActor
final class SessionLogsWindow {
    static let shared = SessionLogsWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SessionLogsView()))
            w.title = "Session Logs"
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            w.appearance = NSAppearance(named: .darkAqua)
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 960, height: 600))
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
