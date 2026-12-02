import AppKit
import SwiftUI

/// Built-in tools of one area, as the AI Guide lists them.
struct AIGuideArea: Identifiable {
    struct Tool { let name: String; let description: String }
    let title: String
    let tools: [Tool]
    var id: String { title }
}

/// The AI Guide window — what the person tells every assistant: their guides, and their descriptions of Verbinal Code's
/// tools, by area, searchable. Verbinal's AIGuideView, without its launchpad: one list, the person's guides first.
struct AIGuideView: View {
    @ObservedObject var guide: AIGuideService
    /// Every built-in tool, by area: its name and its own description.
    let areas: [AIGuideArea]
    @State private var search = ""
    @State private var editingGuide: AIGuideEntry?
    @State private var creating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("AI Guide").font(.title2.weight(.semibold))
                Text("What you tell every assistant: your guides — tools that answer with your instructions — and your descriptions of Verbinal Code's tools. \(summary). An assistant may propose a change here; it always waits for you.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("Search tools", text: $search).textFieldStyle(.roundedBorder).pointable("aiGuide.search")
            }
            .padding(16)
            Divider()
            List {
                Section {
                    if guide.guides.isEmpty {
                        Text("No guides yet. A guide is a tool every assistant sees — “how we name slabs here” — answering with your instructions.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(guide.guides) { g in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(g.name).font(.body.monospaced())
                                Text(g.description).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Edit") { editingGuide = g }.controlSize(.small)
                            Button("Delete", role: .destructive) { guide.deleteGuide(id: g.id) }.controlSize(.small)
                        }
                        .pointableItem(g.name)
                    }
                    Button { creating = true } label: { Label("New Guide…", systemImage: "plus") }
                        .pointable("aiGuide.newGuide")
                } header: {
                    Text("Your guides")
                }
                ForEach(filteredAreas) { area in
                    Section(area.title) {
                        ForEach(area.tools, id: \.name) { tool in
                            ToolDescriptionRow(guide: guide, name: tool.name, builtIn: tool.description)
                        }
                    }
                }
            }
        }
        .frame(minWidth: 640, minHeight: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(item: $editingGuide) { g in GuideEditSheet(guide: guide, editing: g) }
        .sheet(isPresented: $creating) { GuideEditSheet(guide: guide, editing: nil) }
        .uiPresented("New Guide", .sheet, isPresented: $creating)
    }

    private var summary: String {
        let g = guide.guides.count, d = guide.overrides.count
        return "\(g) \(g == 1 ? "guide" : "guides") · \(d) \(d == 1 ? "tool" : "tools") described your way"
    }

    private var filteredAreas: [AIGuideArea] {
        let words = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !words.isEmpty else { return areas }
        return areas.compactMap { area -> AIGuideArea? in
            let hits = area.tools.filter { tool in
                tool.name.lowercased().contains(words)
                    || guide.description(of: tool.name, default: tool.description).lowercased().contains(words)
            }
            return hits.isEmpty ? nil : AIGuideArea(title: area.title, tools: hits)
        }
    }
}

/// One tool: its description as assistants read it, and the person's own, edited in place.
private struct ToolDescriptionRow: View {
    @ObservedObject var guide: AIGuideService
    let name: String
    let builtIn: String
    @State private var editing = false
    @State private var draft = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.callout.monospaced())
                if guide.overrides[name] != nil {
                    Text("Your description").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.25), in: Capsule())
                }
                Spacer()
                if !editing {
                    Button("Edit") { draft = guide.description(of: name, default: builtIn); problem = nil; editing = true }
                        .controlSize(.small)
                }
            }
            if editing {
                TextEditor(text: $draft).font(.caption).frame(minHeight: 60, maxHeight: 120)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary))
                if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
                HStack {
                    Button("Save") {
                        do { try guide.setOverride(tool: name, description: draft == builtIn ? "" : draft); editing = false }
                        catch { problem = error.localizedDescription }
                    }
                    .keyboardShortcut(.defaultAction).controlSize(.small)
                    Button("Cancel") { editing = false }.controlSize(.small)
                    if guide.overrides[name] != nil {
                        Button("Restore Built-in") { guide.clearOverride(tool: name); editing = false }.controlSize(.small)
                    }
                    Spacer()
                    Text("\(draft.count) / \(AIGuideService.maxDescriptionChars)").font(.caption2).foregroundStyle(.tertiary)
                }
            } else {
                Text(guide.description(of: name, default: builtIn)).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(3).textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }
}

/// A guide, new or edited: its name (a tool's), its one line, its instructions.
private struct GuideEditSheet: View {
    @ObservedObject var guide: AIGuideService
    let editing: AIGuideEntry?
    @SwiftUI.Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var summary = ""
    @State private var body_ = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(editing == nil ? "New Guide" : "Edit Guide").font(.headline)
            TextField("Name — becomes the tool's name (how_we_name_slabs)", text: $name)
            TextField("What it is for, in a line", text: $summary)
            Text("Instructions — what a call answers").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $body_).font(.callout).frame(minHeight: 140)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary))
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(editing == nil ? "Add" : "Save") {
                    do {
                        if let editing { try guide.updateGuide(id: editing.id, name: name, description: summary, body: body_) }
                        else { try guide.addGuide(name: name, description: summary, body: body_) }
                        dismiss()
                    } catch { problem = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 480)
        .onAppear {
            name = editing?.name ?? ""; summary = editing?.description ?? ""; body_ = editing?.body ?? ""
        }
    }
}

/// The AI Guide's window — Settings ▸ AI Agent ▸ Show AI Guide…, and open_ui "AI Guide".
@MainActor
final class AIGuideWindow {
    static let shared = AIGuideWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let tools = VerbinalTools.all(model: AppModel.shared)
            let areas = VerbinalTools.areas.compactMap { area -> AIGuideArea? in
                let inArea = tools.filter { $0.area == area.key }.map { AIGuideArea.Tool(name: $0.name, description: $0.description) }
                return inArea.isEmpty ? nil : AIGuideArea(title: area.title, tools: inArea)
            }
            let w = NSWindow(contentViewController: NSHostingController(rootView: AIGuideView(guide: .shared, areas: areas)))
            w.title = "AI Guide"
            w.setContentSize(NSSize(width: 720, height: 640))
            w.styleMask.insert(.resizable)
            w.appearance = NSAppearance(named: .darkAqua)
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Settings ▸ AI Agent ▸ AI Guide — Verbinal's launchpad tile, as a row.
struct AIGuideSection: View {
    @ObservedObject var guide: AIGuideService = .shared

    var body: some View {
        Section {
            HStack {
                Label("\(guide.guides.count) \(guide.guides.count == 1 ? "guide" : "guides") · \(guide.overrides.count) \(guide.overrides.count == 1 ? "tool" : "tools") described your way",
                      systemImage: "book.closed")
                    .font(.callout)
                Spacer()
                Button("Show AI Guide…") { AIGuideWindow.shared.show() }
                    .controlSize(.small)
                    .pointable("settings.agent.aiGuide", opens: "AI Guide")
            }
        } header: {
            Text("AI Guide")
        } footer: {
            Text("What you tell every assistant: your guides — tools that answer with your instructions — and your descriptions of Verbinal Code's tools. An assistant may propose a change here; it always waits for you.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}
