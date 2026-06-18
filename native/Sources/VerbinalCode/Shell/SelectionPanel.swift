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
                    Button("Group") { _ = model.createGroupFromSelection(name: "Group \(model.overlay.groups.count + 1)") }
                    Button("Clear") { model.selection = [] }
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
                    Text("Nothing selected").font(.system(size: 13, weight: .medium))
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

    @ViewBuilder private func row(_ id: String, _ node: GraphNode?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon(node?.kind)).foregroundStyle(color(node?.kind)).frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(node?.name ?? id).font(.system(size: 12, weight: .medium)).lineLimit(1)
                if let p = node?.path { Text(p).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            Button { model.selection.remove(id) } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).help("Remove from selection")
        }
        .contentShape(Rectangle())
        .onTapGesture { model.openNodeInCode(id) }   // jump to it (opens in Code), keeps the selection
        .padding(.vertical, 2)
    }

    private func icon(_ k: NodeKind?) -> String {
        switch k {
        case .folder:   return "folder"
        case .file:     return "doc"
        case .function: return "function"
        case .module:   return "shippingbox"
        case .channel:  return "antenna.radiowaves.left.and.right"
        case nil:       return "cube"
        }
    }
    private func color(_ k: NodeKind?) -> Color {
        switch k { case .function: return .blue; case .file: return .orange; case .module: return .purple; default: return .secondary }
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
                Text("Notes — \(title)").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer()
                if !items.isEmpty { Text("\(items.count)").font(.caption).foregroundStyle(.secondary) }
            }
            ForEach(items) { note in
                HStack(alignment: .top, spacing: 6) {
                    Text(note.body).font(.system(size: 11)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { _ = model.deleteNote(note.id) } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain).help("Delete note")
                }
            }
            HStack(spacing: 6) {
                TextField("Add a note…", text: $draft).textFieldStyle(.roundedBorder)
                    .font(.system(size: 11)).onSubmit(commit)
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
