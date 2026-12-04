import SwiftUI

/// The "Bases" tab — the isolated-octagon-islands view. Toggle the archipelago layout, collapse/expand
/// islands for a bird's-eye overview (LOD), and click a base to focus its island (it pops, the camera
/// frames it, and its files are selected). Hubs — God-modules every island depends on — are badged; a
/// footer legends the inter-base link colours (cool = toward the core, red = a layering violation).
struct BasesPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if !model.basesMode {
                empty(icon: "hexagon", title: "Archipelago off",
                      detail: "Split the repo into isolated octagon islands — one per cohesive base — connected by their dependency links.",
                      action: ("Show as islands", { model.setBasesMode(true) }))
            } else {
                let bases = model.basePartition.bases.sorted { $0.loc != $1.loc ? $0.loc > $1.loc : $0.id < $1.id }
                if bases.isEmpty {
                    empty(icon: "tray", title: "No bases", detail: "Open a repo to cluster it into bases.", action: nil)
                } else {
                    if !model.openedFolders.isEmpty || !model.foldersChanging.isEmpty { openedFoldersStrip }
                    List(bases, id: \.id) { row($0) }.listStyle(.plain)
                    Divider()
                    legend
                }
            }
        }
    }

    // MARK: opened folders (large repos: folder → island, recursively)

    /// The folders opened into islands of their sub-folders, each closable back into one island — a separate
    /// gesture from collapse (which hides an island's files without changing what the islands are).
    private var openedFoldersStrip: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Opened folders").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            ForEach(model.openedFolders.sorted(), id: \.self) { dir in
                HStack(spacing: 6) {
                    Image(systemName: "folder").foregroundStyle(.orange).font(.system(size: 10))
                    Text(dir).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { model.closeFolder(dir) } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.borderless).help("Close \(dir) back into one island")
                }
            }
            if !model.foldersChanging.isEmpty {
                Text("Splitting \(model.foldersChanging.sorted().joined(separator: ", "))…")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    // MARK: header

    private var header: some View {
        let p = model.basesMode ? model.basePartition : .empty
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "hexagon.fill").foregroundStyle(.tint)
                Text("Isolated bases").font(.system(size: 13, weight: .semibold))
                Spacer()
                Toggle("", isOn: Binding(get: { model.basesMode }, set: { model.setBasesMode($0) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
                    .help("Render the repo as an archipelago of octagon islands")
            }
            if model.basesMode {
                HStack(spacing: 6) {
                    Text("\(p.bases.count) islands")
                    if p.bases.contains(where: { $0.isHub }) { Text("· \(p.bases.filter { $0.isHub }.count) hub") }
                    Text("· \(p.links.count) island link\(p.links.count == 1 ? "" : "s")")   // the bundles between islands — not a selection's arcs
                        .help("Dependencies between islands, bundled — one per pair, thicker for more")
                    Spacer()
                    let allCollapsed = !p.bases.isEmpty && model.collapsedBases.count >= p.bases.count
                    Button(allCollapsed ? "Expand all" : "Collapse all") { model.collapseAllBases(!allCollapsed) }
                        .controlSize(.small).disabled(p.bases.isEmpty)
                }
                .font(.panelCaption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
    }

    // MARK: a base row

    @ViewBuilder private func row(_ base: Base) -> some View {
        let collapsed = model.collapsedBases.contains(base.id)
        let focused = model.activePlateModule == base.id
        HStack(spacing: 8) {
            Image(systemName: base.isHub ? "sun.max.fill" : "hexagon.fill")
                .foregroundStyle(base.isHub ? Color.orange : Color.accentColor)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(base.name).font(.panelRowSubtitle).lineLimit(1)
                    if base.isHub {
                        Text("HUB").font(.system(size: 8, weight: .bold))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Color.orange.opacity(0.22)).foregroundStyle(Color.orange)
                            .clipShape(Capsule())
                    }
                }
                Text("\(base.files.count) files · \(base.loc) loc")
                    .font(.cadCaption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button { model.setBaseCollapsed(base.id, !collapsed) } label: {
                Image(systemName: collapsed ? "chevron.right.circle" : "chevron.down.circle")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).help(collapsed ? "Expand island" : "Collapse to a bare slab")
        }
        .contentShape(Rectangle())
        .padding(.vertical, 3).padding(.horizontal, 2)
        .background(focused ? Color.white.opacity(0.07) : .clear)
        .onTapGesture {
            model.focusPlate(base.id)                                  // pop the island + frame the camera
            model.selection = Set(base.files.map { NodeID.file($0) })     // glow its members
        }
        .contextMenu {
            if let dir = base.rootPath {
                Button("Skip “\(base.name)” — hide from the board", systemImage: "eye.slash") {
                    model.setDirExcluded(dir, true)
                }
                .help("Drop this directory's files from the board, graph, and bases (toggle back in Settings → Skip directories)")
            }
        }
    }

    // MARK: link-colour legend

    private var legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Inter-base links").font(.panelCaption).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                swatch(Color(.sRGB, red: 0.30, green: 0.73, blue: 0.88), "toward core")
                swatch(Color(.sRGB, red: 0.96, green: 0.26, blue: 0.22), model.overlay.dependencyRules.isEmpty ? "violation" : "breaks your rules")
                swatch(Color(.sRGB, red: 0.85, green: 0.70, blue: 0.42), "peer")
            }
        }
        .padding(10)
    }

    private func swatch(_ c: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 14, height: 5)
            Text(label).font(.panelFootnote).foregroundStyle(.secondary)
        }
    }

    // MARK: empty / placeholder states

    @ViewBuilder private func empty(icon: String, title: String, detail: String, action: (String, () -> Void)?) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 30, weight: .thin)).foregroundStyle(.secondary)
            Text(title).font(.panelRowTitle)
            Text(detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let action { Button(action.0, action: action.1).controlSize(.regular) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding()
    }
}
