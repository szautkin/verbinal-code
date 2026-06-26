import SwiftUI
import AppKit

/// The "Slabs" tab — user-defined zones that place repo files on their own island by a filter rule and/or by
/// hand, overriding the auto-base clustering for the files they claim (everything unmatched keeps its
/// auto-island). Add / rename / recolor / reshape / reorder (priority) / delete slabs, and focus one's
/// island. Rules and placement are evaluated in `AppModel.effectivePartition`; this is just its editor.
struct SlabsPanel: View {
    @ObservedObject var model: AppModel

    private var slabs: [Slab] { model.slabsOrdered }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if slabs.isEmpty {
                empty
            } else {
                List {
                    ForEach(Array(slabs.enumerated()), id: \.element.id) { i, slab in
                        SlabRow(model: model, slab: slab, fileCount: model.effectivePartition.slabFileCount[slab.id] ?? 0,
                                canMoveUp: i > 0, canMoveDown: i < slabs.count - 1,
                                onMoveUp: { swapOrder(i, i - 1) }, onMoveDown: { swapOrder(i, i + 1) })
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.up.fill").foregroundStyle(.tint)
                Text("Slabs").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { _ = model.createSlab(name: "Slab \(slabs.count + 1)") } label: {
                    Label("Add", systemImage: "plus")
                }.controlSize(.small).help("Add a slab, then give it a filter rule (e.g. contains \".test.\")")
            }
            if !slabs.isEmpty {
                Text("\(slabs.count) slab\(slabs.count == 1 ? "" : "s") · files land on the FIRST slab (top→down) that claims them; the rest keep their auto-island")
                    .font(.panelCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up").font(.system(size: 30, weight: .thin)).foregroundStyle(.secondary)
            Text("No slabs").font(.panelRowTitle)
            Text("A slab pulls matching files onto its own island — e.g. all test files on one, all hooks on another. Add one and give it a filter (contains \".test.\", under \"src/hooks\"), or right-click a file ▸ Move to slab.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Add a slab") { _ = model.createSlab(name: "Slab 1") }.controlSize(.regular)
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

/// One editable slab row. Rule text is local @State committed on submit (Enter) so typing doesn't rebuild
/// the board on every keystroke; color/shape/reorder/delete apply immediately.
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

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                ColorPicker("", selection: Binding(
                    get: { BoardLayout.groupColor(slab.colorHex, slab.id).swiftColor },
                    set: { model.setSlabColor(slab.id, Self.hex($0)) })).labelsHidden().frame(width: 30)
                TextField("name", text: $name).textFieldStyle(.plain).font(.panelRowSubtitle)
                    .onSubmit { model.renameSlab(slab.id, name.isEmpty ? slab.name : name) }
                Text("\(fileCount)f").font(.cadCaption).foregroundStyle(.secondary)
                Button { model.deleteSlab(slab.id) } label: { Image(systemName: "trash").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Delete — its files return to their auto-bases")
            }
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
                Button { focus() } label: { Image(systemName: "scope") }.buttonStyle(.plain).help("Focus this slab's island")
            }
            .font(.system(size: 11))
        }
        .padding(.vertical, 4)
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

    private func focus() {
        model.focusPlate(slab.id)
        model.selection = Set(model.effectivePartition.keyByFile.compactMap { $0.value == slab.id ? NodeID.file($0.key) : nil })
    }

    private static func hex(_ c: Color) -> String {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .gray
        return String(format: "#%02X%02X%02X", Int((n.redComponent * 255).rounded()),
                      Int((n.greenComponent * 255).rounded()), Int((n.blueComponent * 255).rounded()))
    }
}
