import SwiftUI
import AppKit

/// The "Slabs" tab — the unified island browser. Lists BOTH the repo's DEFAULT islands (the auto-clustered
/// bases) AND the user's CUSTOM slabs (filter/hand-placed zones that override placement for the files they
/// claim). Tap any island — default or custom — to focus it on the board and see its files inline; custom
/// slabs are also editable here (rule / colour / shape / priority / delete). Placement is resolved in
/// `AppModel.effectivePartition`; this is its editor + browser.
struct SlabsPanel: View {
    @ObservedObject var model: AppModel

    private var slabs: [Slab] { model.slabsOrdered }
    /// Auto-bases that still hold files after slabs claim theirs (so the list matches the visible islands).
    private var bases: [Base] {
        let counts = effectiveCounts
        return model.basePartition.bases
            .filter { (counts[$0.id] ?? 0) > 0 }
            .sorted { $0.loc != $1.loc ? $0.loc > $1.loc : $0.id < $1.id }
    }
    /// Effective file count per island key (slab claims moved off their auto-base).
    private var effectiveCounts: [String: Int] {
        var c: [String: Int] = [:]
        for (_, k) in model.effectivePartition.keyByFile { c[k, default: 0] += 1 }
        return c
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if model.basesMode { islandList } else { empty }
        }
    }

    private var islandList: some View {
        let counts = effectiveCounts
        return List {
            Section("Custom slabs") { customRows(counts) }
            Section("Default islands") { defaultRows(counts) }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder private func customRows(_ counts: [String: Int]) -> some View {
        if slabs.isEmpty {
            Text("No custom slabs yet — Add one and give it a filter (contains \".test.\", under \"src/hooks\"), or “Make slab” from a default island below.")
                .font(.panelCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.vertical, 2)
        } else {
            ForEach(Array(slabs.enumerated()), id: \.element.id) { i, slab in
                SlabRow(model: model, slab: slab, fileCount: counts[slab.id] ?? 0,
                        canMoveUp: i > 0, canMoveDown: i < slabs.count - 1,
                        onMoveUp: { swapOrder(i, i - 1) }, onMoveDown: { swapOrder(i, i + 1) })
            }
        }
    }

    @ViewBuilder private func defaultRows(_ counts: [String: Int]) -> some View {
        if bases.isEmpty {
            Text("Open a repo to cluster it into islands.").font(.panelCaption).foregroundStyle(.secondary)
        } else {
            ForEach(bases, id: \.id) { base in
                DefaultIslandRow(model: model, base: base, fileCount: counts[base.id] ?? 0)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.up.fill").foregroundStyle(.tint)
                Text("Slabs").font(.system(size: 13, weight: .semibold))
                Spacer()
                Toggle("", isOn: Binding(get: { model.basesMode }, set: { model.setBasesMode($0) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
                    .help("Render the repo as an archipelago of islands (required for slabs)")
                Button { _ = model.createSlab(name: "Slab \(slabs.count + 1)") } label: {
                    Label("Add", systemImage: "plus")
                }.controlSize(.small).help("Add a custom slab, then give it a filter (e.g. contains \".test.\")")
            }
            Text("Tap an island to focus it and see its files. Custom slabs claim matching files first (top→down); everything else stays on its default island.")
                .font(.panelCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up").font(.system(size: 30, weight: .thin)).foregroundStyle(.secondary)
            Text("Islands off").font(.panelRowTitle)
            Text("Slabs live in the archipelago view. Turn islands on to browse the default islands and add your own slabs.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Show as islands") { model.setBasesMode(true) }.controlSize(.regular)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding()
    }

    /// Reorder by swapping two slabs' `order` (priority = the order a file is claimed in).
    private func swapOrder(_ a: Int, _ b: Int) {
        guard slabs.indices.contains(a), slabs.indices.contains(b) else { return }
        let sa = slabs[a], sb = slabs[b]
        model.setSlabOrder(sa.id, sb.order); model.setSlabOrder(sb.id, sa.order)
    }
}

// MARK: - custom slab row (editable, expands to show its files)

/// One editable custom slab. Collapsed: colour, name, file count. Tap → focus its island + expand to the
/// rule/shape editor and its file list. Rule text is local @State committed on submit (Enter) so typing
/// doesn't rebuild the board on every keystroke; colour/shape/reorder/delete apply immediately.
private struct SlabRow: View {
    @ObservedObject var model: AppModel
    let slab: Slab
    let fileCount: Int
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void

    @State private var name = ""
    @State private var contains = ""
    @State private var under = ""

    private var active: Bool { model.activePlateModule == slab.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                ColorPicker("", selection: Binding(
                    get: { BoardLayout.groupColor(slab.colorHex, slab.id).swiftColor },
                    set: { c in let hex = Self.hex(c); DispatchQueue.main.async { model.setSlabColor(slab.id, hex) } }))
                    .labelsHidden().frame(width: 30)
                Text(slab.name.isEmpty ? "Slab" : slab.name).font(.panelRowSubtitle).lineLimit(1)
                Spacer()
                Text("\(fileCount)f").font(.cadCaption).foregroundStyle(.secondary)
                Image(systemName: active ? "chevron.down" : "chevron.right").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { IslandFocus.toggle(model, slab.id, active: active) }

            if active {
                TextField("name", text: $name).textFieldStyle(.roundedBorder).controlSize(.small)
                    .onSubmit { model.renameSlab(slab.id, name.isEmpty ? slab.name : name) }
                HStack(spacing: 6) {
                    field("contains", $contains)
                    field("under", $under)
                }
                HStack(spacing: 8) {
                    Picker("", selection: Binding(get: { model.plateShape(for: slab.id) },
                                                  set: { model.setPlateShape($0, for: slab.id) })) {
                        ForEach(PlateShape.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }.labelsHidden().pickerStyle(.menu).controlSize(.small).frame(width: 92)
                    Button(action: onMoveUp) { Image(systemName: "chevron.up") }.buttonStyle(.plain).disabled(!canMoveUp).help("Higher priority")
                    Button(action: onMoveDown) { Image(systemName: "chevron.down") }.buttonStyle(.plain).disabled(!canMoveDown).help("Lower priority")
                    Spacer()
                    Button { model.deleteSlab(slab.id) } label: { Image(systemName: "trash").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).help("Delete — its files return to their auto-islands")
                }
                .font(.system(size: 11))
                IslandFiles(model: model, key: slab.id)
            }
        }
        .padding(.vertical, 3)
        .onAppear { name = slab.name; contains = slab.rule?.query ?? ""; under = slab.rule?.under ?? "" }
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        HStack(spacing: 3) {
            Text(label).font(.cadCaption).foregroundStyle(.secondary)
            TextField("…", text: text).textFieldStyle(.roundedBorder).controlSize(.small)
                .onSubmit { commitRule() }
        }
    }

    private func commitRule() {
        var r = slab.rule ?? GroupRule()
        r.query = contains.isEmpty ? nil : contains
        r.under = under.isEmpty ? nil : under
        model.setSlabRule(slab.id, r.isEmpty ? nil : r)
    }

    private static func hex(_ c: Color) -> String {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .gray
        return String(format: "#%02X%02X%02X", Int((n.redComponent * 255).rounded()),
                      Int((n.greenComponent * 255).rounded()), Int((n.blueComponent * 255).rounded()))
    }
}

// MARK: - default (auto-base) island row (read-only, expands to files + "Make slab")

/// One DEFAULT island (an auto-clustered base). Tap → focus + expand to its file list. "Make slab" promotes
/// it to a custom slab (seeded with its current files) so it can be recoloured / reshaped / moved.
private struct DefaultIslandRow: View {
    @ObservedObject var model: AppModel
    let base: Base
    let fileCount: Int

    private var active: Bool { model.activePlateModule == base.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: base.isHub ? "sun.max.fill" : "hexagon.fill")
                    .foregroundStyle(base.isHub ? Color.orange : Color.secondary).frame(width: 18)
                Text(base.name).font(.panelRowSubtitle).lineLimit(1)
                if base.isHub {
                    Text("HUB").font(.system(size: 8, weight: .bold))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Color.orange.opacity(0.22)).foregroundStyle(Color.orange).clipShape(Capsule())
                }
                Spacer()
                Text("\(fileCount)f").font(.cadCaption).foregroundStyle(.secondary)
                Image(systemName: active ? "chevron.down" : "chevron.right").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture { IslandFocus.toggle(model, base.id, active: active) }

            if active {
                Button {
                    _ = model.createSlab(name: base.name, members: Set(base.files.map { "file:" + $0 }))
                } label: { Label("Make slab", systemImage: "plus.square.on.square") }
                    .controlSize(.small).help("Promote this default island to a custom slab you can recolour, reshape and move")
                IslandFiles(model: model, key: base.id)
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - shared helpers

/// Tap-to-focus behaviour shared by both row kinds: clear any prior selection (so a big island's glow
/// can't pile into a blown-out bloom blob), then focus the island — or collapse it if already active.
private enum IslandFocus {
    @MainActor static func toggle(_ model: AppModel, _ key: String, active: Bool) {
        model.selection = []
        model.focusPlate(active ? nil : key)
    }
}

/// The files currently on an island (its effective members), listed compactly. Tap one to open it in Code.
/// Capped so a 150-file island doesn't make an enormous row; the rest are summarised.
private struct IslandFiles: View {
    @ObservedObject var model: AppModel
    let key: String

    private static let cap = 60

    var body: some View {
        let paths = model.effectivePartition.keyByFile.compactMap { $0.value == key ? $0.key : nil }.sorted()
        VStack(alignment: .leading, spacing: 0) {
            if paths.isEmpty {
                Text("No files on this island.").font(.cadCaption).foregroundStyle(.secondary).padding(.vertical, 2)
            } else {
                ForEach(paths.prefix(Self.cap), id: \.self) { path in
                    let id = "file:" + path
                    HStack(spacing: 6) {
                        Image(systemName: model.codeGraph.node(id)?.kind.glyphName ?? "doc")
                            .font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
                        Text((path as NSString).lastPathComponent).font(.cadCaption).lineLimit(1)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 1)
                    .onTapGesture { model.openNodeInCode(id) }
                }
                if paths.count > Self.cap {
                    Text("…and \(paths.count - Self.cap) more").font(.cadCaption).foregroundStyle(.secondary).padding(.top, 1)
                }
            }
        }
        .padding(.leading, 6).padding(.top, 2)
    }
}
