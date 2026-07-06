import SwiftUI

/// The "Selection" tab — lists the currently-selected board elements (files / functions / packages /
/// channels) so you can see what's selected, jump to one (opens it in Code), drop one, or group/clear
/// the whole set. Backed by the canonical `selection` set, resolved to names via the CodeGraph.
struct SelectionPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let g = model.codeGraph
        let ids = model.selection.sorted { sortKey($0, g) < sortKey($1, g) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("\(ids.count) selected").font(.system(size: 13, weight: .semibold))
                Spacer()
                if !ids.isEmpty {
                    markMenu
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Mark the selected files: spray, colour, or shape — one command over the whole selection")
                    moveMenu
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Move the selected files onto any island — a slab or a default island — or undo their overrides")
                    Button("Group") { _ = model.createGroupFromSelection(name: "Group \(model.overlay.groups.count + 1)") }
                    Button("Clear") { model.clearSelection() }   // clears selection AND focus, matching MCP clear_selection
                }
            }
            .controlSize(.small).padding(10)
            Divider()
            if let target = model.focusedNodeID {
                NotesSection(model: model, target: target, title: g.node(target)?.name ?? target)
                Divider()
            }
            if ids.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "cube.transparent").font(.system(size: 28, weight: .thin)).foregroundStyle(.secondary)
                    Text("Nothing selected").font(.panelRowTitle)
                    Text("Click a shape on the board. ⇧/⌘-click to add or remove. Drag a box to area-select.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).padding()
            } else {
                List(ids, id: \.self) { id in row(id, g.node(id)) }
                    .listStyle(.plain)
            }
        }
    }

    /// Bulk MARKING over the selected files: spray (initials auto-derived per filename), colour-mark,
    /// shape-mark, and clear — one command over N files, no per-file card round-trips.
    private var markMenu: some View {
        Menu("Mark") {
            Section("Spray") {
                ForEach(sprayRGB.indices, id: \.self) { i in
                    Button { model.sprayFiles(model.selectionFileIDs(), colorIndex: i) } label: {
                        Label(sprayName(i), systemImage: "circle.fill")
                    }.tint(sprayColor(i))
                }
                Button("Clear sprays") { model.sprayFiles(model.selectionFileIDs(), colorIndex: nil) }
            }
            Section("Colour") {
                ForEach(sprayRGB.indices, id: \.self) { i in
                    Button { model.setFilesColor(model.selectionFileIDs(), sprayRGBclamped(i)) } label: {
                        Label(sprayName(i), systemImage: "square.fill")
                    }.tint(sprayColor(i))
                }
                Button("Clear colours") { model.setFilesColor(model.selectionFileIDs(), nil) }
            }
            Section("Shape") {
                ForEach(ShapeClass.allCases.filter { $0 != .prism && $0 != .octagon }, id: \.self) { s in
                    Button(s.label) { model.setFilesShape(model.selectionFileIDs(), s) }
                }
                Button("Box (default)") { model.setFilesShape(model.selectionFileIDs(), nil) }
            }
        }
    }
    private func sprayName(_ i: Int) -> String {
        let names = ["Red", "Orange", "Yellow", "Green", "Cyan", "Pink", "White",
                     "Blue", "Purple", "Teal", "Brown", "Slate"]
        return names[min(i, names.count - 1)]
    }

    /// One "Move to" menu covering the whole move story: custom slabs, a new slab, any default island
    /// (the panel form of dragging the selection onto a plate — same commit, same green landing flash),
    /// and the undo (auto-base) when something in the selection is overridden.
    private var moveMenu: some View {
        Menu("Move to") {
            Section("Slabs") {
                ForEach(model.slabsOrdered) { s in
                    Button(s.name.isEmpty ? "Slab" : s.name) { model.moveSelectionToIsland(s.id) }
                }
                Button("New slab from selection…") {
                    model.assignSelectionToSlab(model.createSlab(name: "Slab \(model.overlay.slabs.count + 1)"))
                }
            }
            let bases = model.basePartition.bases.sorted { $0.name < $1.name }
            if !bases.isEmpty {
                Section("Islands") {
                    ForEach(bases, id: \.id) { b in
                        Button(b.name) { model.moveSelectionToIsland(b.id) }
                    }
                }
            }
            if model.selectionHasIslandOverride {
                Divider()
                Button("Auto-base (undo overrides)") { model.sendSelectionToAutoBase() }
            }
        }
    }

    @ViewBuilder private func row(_ id: String, _ node: GraphNode?) -> some View {
        HStack(spacing: 8) {
            // Glyph + tint come from the shared `NodeKind` presentation (Theme.swift); an unknown node
            // (no kind) keeps the original cube/secondary fallback.
            Image(systemName: node?.kind.glyphName ?? "cube")
                .foregroundStyle(node?.kind.tintColor ?? .secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(node?.name ?? id).font(.panelRowSubtitle).lineLimit(1)
                if let p = node?.path { Text(p).font(.cadCaption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            // Where the file lives NOW: its island's name, with a pin when that placement is a user
            // override (moved by hand / claimed by a slab) rather than its auto-cluster.
            if let node, node.kind == .file, let p = node.path, let isle = model.fileIsland(p) {
                HStack(spacing: 3) {
                    if isle.overridden { Image(systemName: "pin.fill").font(.system(size: 8)) }
                    Text(isle.name).font(.cadCaption).lineLimit(1)
                }
                .foregroundStyle(.secondary)
                .help(isle.overridden ? "On “\(isle.name)” by a manual move/slab — “Move to → Auto-base” reverts it"
                                      : "On its auto-cluster island “\(isle.name)”")
            }
            Button { model.selection.remove(id) } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).help("Remove from selection")
        }
        .contentShape(Rectangle())
        .onTapGesture { model.openNodeInCode(id) }   // jump to it (opens in Code), keeps the selection
        .padding(.vertical, 2)
    }

    private func sortKey(_ id: String, _ g: CodeGraph) -> String {
        let n = g.node(id); return "\(n?.kind.rawValue ?? "z")|\(n?.path ?? n?.name ?? id)"
    }
}

/// The Notes subsection of the Selection tab: the focused node's note-comments (delete inline) + an add
/// field. Notes live in the project's MetaRepo, so they persist across reopen and never touch source.
private struct NotesSection: View {
    @ObservedObject var model: AppModel
    let target: String
    let title: String
    @State private var draft = ""

    var body: some View {
        let items = model.notes(for: target)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "note.text").foregroundStyle(.secondary)
                Text("Notes — \(title)").font(.panelSectionTitle).lineLimit(1)
                Spacer()
                if !items.isEmpty { Text("\(items.count)").font(.caption).foregroundStyle(.secondary) }
            }
            ForEach(items) { note in
                HStack(alignment: .top, spacing: 6) {
                    Text(note.body).font(.panelBody).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { _ = model.deleteNote(note.id) } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain).help("Delete note")
                }
            }
            HStack(spacing: 6) {
                TextField("Add a note…", text: $draft).textFieldStyle(.roundedBorder)
                    .font(.panelBody).onSubmit(commit)
                Button("Add", action: commit).controlSize(.small)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(10)
    }

    private func commit() {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        _ = model.addNote(target: target, body: t, author: "user")
        draft = ""
    }
}
