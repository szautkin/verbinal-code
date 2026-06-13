import SwiftUI

// Right-hand panel: the repo file tree rendered as a native outline. Selection is shared
// with the board (click a prism → its row highlights and scrolls into view, and vice versa).
struct RepoTreePanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("REPOSITORY")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                if let repo = model.repo {
                    Text("\(repo.files.count) files")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            if model.tree.isEmpty {
                VStack {
                    Spacer()
                    Text("No repository open")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(selection: Binding(get: { model.selectedPath },
                                            set: { model.selectedPath = $0 })) {
                        OutlineGroup(model.tree, children: \.children) { node in
                            row(node).tag(node.id)
                        }
                    }
                    .listStyle(.sidebar)
                    .onChange(of: model.selectedPath) { _, newValue in
                        if let v = newValue { proxy.scrollTo(v, anchor: .center) }
                    }
                }
            }
        }
        .frame(minWidth: 240)
    }

    private func row(_ node: FileTreeNode) -> some View {
        HStack(spacing: 6) {
            Image(systemName: node.isDir ? "folder" : "doc.text")
                .font(.system(size: 11))
                .foregroundStyle(node.isDir ? AnyShapeStyle(.secondary) : AnyShapeStyle(.blue))
            Text(node.name)
                .font(.system(size: 12, design: .monospaced))
            Spacer()
            if !node.isDir {
                Text("\(node.loc)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
