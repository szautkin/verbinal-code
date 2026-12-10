import SwiftUI
import AppKit

/// The "Slabs" tab — the unified island manager. Lists the repo's DEFAULT islands (auto-clustered bases) AND
/// the user's CUSTOM slabs (filter / hand-placed zones that override placement for the files they claim), with
/// full management on each: custom slabs are fully CRUD (recolour / rename / re-filter / reshape / reprioritise
/// / delete); default islands can be hidden (skipped) or promoted to a custom slab; hidden islands restore from
/// a footer section. Tap "Files" on any row to focus its island on the board and list its files. Placement is
/// resolved in `AppModel.effectivePartition`.
struct SlabsPanel: View {
    @ObservedObject var model: AppModel
    @State private var showBlueprintParts = false

    private var customSlabs: [Slab] { model.slabsOrdered.filter { $0.blueprintNode == nil } }
    private var blueprintSlabs: [Slab] { model.slabsOrdered.filter { $0.blueprintNode != nil } }
    /// Auto-bases that still hold files after slabs claim theirs — excluding bases intentionally stepped aside by the
    /// `Blueprint` layer toggle so fresh architecture projects don't list a stray `.gitignore` `·root` island.
    private func liveBases(_ counts: [String: Int]) -> [Base] {
        let layerHidden = model.blueprintLayerHiddenIslands
        return model.basePartition.bases
            .filter { (counts[$0.id] ?? 0) > 0 && !layerHidden.contains($0.id) }
            .sorted { $0.loc != $1.loc ? $0.loc > $1.loc : $0.id < $1.id }
    }
    /// Effective file count per island key (slab claims moved off their auto-base).
    /// Files per island — the model's count, kept per board version. Recounting every file's island here ran on each
    /// render of the panel (183 ms a dissect on Chromium's 507k files; optimization plan F17).
    private var effectiveCounts: [String: Int] { model.onBoardIslandFileCounts }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if model.basesMode {
                islandList
                Divider()
                storageRow
            } else {
                empty
            }
        }
    }

    private var islandList: some View {
        let counts = effectiveCounts
        let hidden = model.skippableDirs().filter { $0.excluded }
        // ScrollViewReader: a board click focuses an island (rightTab flips here) → bring ITS row into view.
        return ScrollViewReader { proxy in
            List {
                if !blueprintSlabs.isEmpty {
                    Section {
                        DisclosureGroup("Blueprint parts (\(blueprintSlabs.count))", isExpanded: $showBlueprintParts) {
                            blueprintRows(counts)
                        }
                        .font(.panelRowSubtitle)
                    }
                }
                Section("Custom slabs") { customRows(counts) }
                Section("Dependency rules") { DependencyRulesSection(model: model) }   // C7: your architecture's rules
                Section("Default islands") { defaultRows(counts) }
                if !hidden.isEmpty {
                    Section("Hidden islands") {
                        Text("Non-code dirs (every dot-dir, plus node_modules, dist, build, vendor, target…) are hidden by default so they don't clutter the archipelago. Restore any here.")
                            .font(.panelCaption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 3)
                        hiddenRows(hidden)
                    }
                }
            }
            .listStyle(.sidebar)
            .animation(.default, value: model.activePlateModule)
            .onChange(of: model.activePlateModule) { _, key in
                if let key { withAnimation { proxy.scrollTo(key, anchor: .center) } }
            }
            // Selecting a FILE on the board brings ITS island's row into view too — the panel always
            // shows where the thing you just clicked lives.
            .onChange(of: model.selectedFocusID) { _, id in
                guard let id, id.hasPrefix("file:"),
                      let key = model.effectivePartition.keyByFile[String(id.dropFirst("file:".count))] else { return }
                withAnimation { proxy.scrollTo(key, anchor: .center) }
            }
        }
    }

    /// SwiftUI Color → "#RRGGBB" (the overlay's colour vocabulary), shared by both row kinds' pickers.
    static func hexString(_ c: Color) -> String {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .gray
        return String(format: "#%02X%02X%02X", Int((n.redComponent * 255).rounded()),
                      Int((n.greenComponent * 255).rounded()), Int((n.blueComponent * 255).rounded()))
    }

    /// The "this island is selected on the board" row treatment shared by both row kinds.
    @ViewBuilder static func rowHighlight(_ active: Bool) -> some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color.accentColor.opacity(active ? 0.14 : 0))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor.opacity(active ? 0.45 : 0), lineWidth: 1))
    }

    @ViewBuilder private func blueprintRows(_ counts: [String: Int]) -> some View {
        let bp = model.blueprint
        let catalog = model.shapeCatalog
        ForEach(blueprintSlabs, id: \.id) { slab in
            let nodeID = slab.blueprintNode ?? ""
            let node = bp?.node(nodeID)
            let role = node.flatMap { catalog[$0.shapeID] }
            let files = counts[slab.id] ?? 0
            let active = model.activePlateModule == slab.id
            Button { model.blueprintPinRequest = slab.id } label: {
                HStack(spacing: 7) {
                    Text(role?.glyph2D ?? "◆")
                        .font(.system(size: 13))
                        .foregroundStyle(Color(hex: role?.color ?? slab.colorHex ?? ""))
                        .frame(width: 16)
                    Text(node?.name ?? slab.name).font(.panelRowSubtitle).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(files > 0 ? "\(files)f" : (node?.building == true ? "Building…" : "Planned"))
                        .font(.cadCaption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 3).padding(.horizontal, 4)
                .background(SlabsPanel.rowHighlight(active))
            }
            .buttonStyle(.plain)
            .id(slab.id)
        }
    }

    @ViewBuilder private func customRows(_ counts: [String: Int]) -> some View {
        if customSlabs.isEmpty {
            Text("No custom slabs yet. Tap Add (top-right) to make one, give it a filter (e.g. contains “.test.”), or use “Make slab” on a default island below.")
                .font(.panelCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.vertical, 3)
        } else {
            let zones = model.slabZonesForBuild
            ForEach(Array(customSlabs.enumerated()), id: \.element.id) { i, slab in
                SlabRow(model: model, slab: slab, fileCount: counts[slab.id] ?? 0,
                        zoneRadius: zones[slab.id]?.radius ?? AppModel.defaultSlabRadius,
                        canMoveUp: i > 0, canMoveDown: i < customSlabs.count - 1,
                        onMoveUp: { swapOrder(i, i - 1) }, onMoveDown: { swapOrder(i, i + 1) })
            }
        }
    }

    @ViewBuilder private func defaultRows(_ counts: [String: Int]) -> some View {
        let bases = liveBases(counts)
        if bases.isEmpty {
            Text(model.blueprintLayerHiddenIslands.isEmpty
                 ? "Open a repo to cluster it into islands."
                 : "Hidden by the Blueprint layer — switch to Both or Code in the dock to see code islands.")
                .font(.panelCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            ForEach(bases, id: \.id) { base in
                DefaultIslandRow(model: model, base: base, fileCount: counts[base.id] ?? 0)
            }
        }
    }

    @ViewBuilder private func hiddenRows(_ hidden: [(dir: String, files: Int, excluded: Bool)]) -> some View {
        ForEach(hidden, id: \.dir) { item in
            HStack(spacing: 8) {
                Image(systemName: "eye.slash").foregroundStyle(.secondary).frame(width: 18)
                Text(item.dir).font(.panelRowSubtitle).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Text("\(item.files)f").font(.cadCaption).foregroundStyle(.secondary)
                Button { model.setDirExcluded(item.dir, false) } label: { Image(systemName: "arrow.uturn.left.circle") }
                    .buttonStyle(.plain).help("Restore this island")
            }
            .padding(.vertical, 2)
        }
    }

    /// The committable-layout toggle (a panel FOOTER, outside the List — a List row won't grow for the
    /// wrapping caption): keep the authored layout (slabs, moved files, groups, plate positions, hidden
    /// islands) in `.verbinal-code/overlay.json` inside the repo, so committing it shares the CodeWorld
    /// with the team. Off = private app storage only (the default).
    private var storageRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { model.repoStorageEnabled }, set: { model.setRepoStorage($0) })) {
                Text("Store layout in repo").font(.panelRowSubtitle)
            }
            .toggleStyle(.switch).controlSize(.small)
            .help("Write the layout to .verbinal-code/overlay.json in the repository — commit it to share slabs, moved files and island positions with your team")
            Text(model.repoStorageEnabled
                 ? "Saving to .verbinal-code/overlay.json — commit it to share this layout. A pulled change applies live."
                 : "Layout is stored privately in the app. Turn on to keep it in the repo as .verbinal-code/overlay.json.")
                .font(.panelCaption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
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
                Button { _ = model.createSlab(name: "Slab \(customSlabs.count + 1)") } label: {
                    Label("Add", systemImage: "plus")
                }.controlSize(.small).help("Add a custom slab, then give it a filter (e.g. contains “.test.”)")
            }
            Text("Custom slabs claim matching files first (top→down); everything else stays on its default island. Type a filter and press ↵.")
                .font(.panelCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !customSlabs.isEmpty {
                // C5: an architecture view without the scatter of bare default islands — and it says what it hides.
                Toggle(isOn: Binding(get: { model.overlay.slabsOnly }, set: { model.setSlabsOnly($0) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Show slabs only").font(.panelBody)
                        Text(slabsOnlyNote).font(.panelCaption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
                .help("Take every island no slab claims off the board — laid out still, so turning this off puts each back where it was")
                .pointable("slabs.slabsOnly")
            }
        }
        .padding(10)
    }

    /// What "Show slabs only" hides (or would), in numbers.
    private var slabsOnlyNote: String {
        let keyByFile = model.effectivePartition.keyByFile
        let bases = Set(keyByFile.values.filter { !$0.isSlabKey })
        let files = keyByFile.values.filter { !$0.isSlabKey }.count
        return "\(model.overlay.slabsOnly ? "hides" : "would hide") \(bases.count) island\(bases.count == 1 ? "" : "s") · \(files) file\(files == 1 ? "" : "s")"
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

    private func swapOrder(_ a: Int, _ b: Int) {
        guard customSlabs.indices.contains(a), customSlabs.indices.contains(b) else { return }
        let sa = customSlabs[a], sb = customSlabs[b]
        model.setSlabOrder(sa.id, sb.order); model.setSlabOrder(sb.id, sa.order)
    }
}

// MARK: - custom slab row — full CRUD, all controls always visible

/// One custom slab with every control visible (no hide-behind-expand): recolour, rename, filter (contains /
/// under), reshape, reprioritise, delete. "Files" focuses its island on the board and lists its files. Rule
/// text is local @State committed on Enter so typing doesn't rebuild the board on every keystroke.
struct SlabRow: View {
    @ObservedObject var model: AppModel
    let slab: Slab
    let fileCount: Int
    let zoneRadius: Float
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void

    @State private var name = ""
    @State private var contains = ""
    @State private var newFolder = ""
    @State private var folderNote: String?   // why the folder just typed wasn't added (no files under it)

    private var active: Bool { model.activePlateModule == slab.id }
    private var folders: [String] { slab.rule?.folders ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                ColorPicker("", selection: Binding(
                    get: { BoardLayout.groupColor(slab.colorHex, slab.id).swiftColor },
                    set: { c in let hex = SlabsPanel.hexString(c); DispatchQueue.main.async { model.setSlabColor(slab.id, hex) } }))
                    .labelsHidden().fixedSize()   // the well at its own size: a 28 pt frame let it spill over the name (QA-09)
                TextField("name", text: $name).textFieldStyle(.plain).font(.panelRowSubtitle)
                    .onSubmit { model.renameSlab(slab.id, name.isEmpty ? slab.name : name) }
                MadeByBadge(model: model, key: slab.id)
                Spacer(minLength: 4)
                Text("\(fileCount)f").font(.cadCaption).foregroundStyle(fileCount == 0 ? Color.orange : .secondary)
                Button { model.deleteSlab(slab.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Delete slab — its files return to their default islands")
            }
            HStack(spacing: 6) {
                // `under` names the folders — the part that tells slabs apart — so it takes the room, and when a path
                // doesn't fit it loses its START, never the leaf (`…/VerbinalCode/MCP`). (QA-09)
                ruleField("contains", $contains, "e.g. .test.", onSubmit: commitRule).frame(width: 112)
                ruleField("under", $newFolder, folders.isEmpty ? "e.g. src/hooks" : "add a folder", keepEnd: true, onSubmit: addFolder)
            }
            // A slab may claim several folders (QA3-07): each is a token, removed by its ×.
            if !folders.isEmpty {
                FolderTokens(folders: folders, onRemove: removeFolder)
            }
            if let note = folderNote {
                Text(note).font(.cadCaption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Picker("", selection: Binding(get: { model.plateShape(for: slab.id) },
                                              set: { model.setPlateShape($0, for: slab.id) })) {
                    ForEach(PlateShape.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }.labelsHidden().pickerStyle(.menu).controlSize(.small).frame(width: 86)
                Button(action: onMoveUp) { Image(systemName: "chevron.up") }.buttonStyle(.plain).disabled(!canMoveUp).help("Higher priority")
                Button(action: onMoveDown) { Image(systemName: "chevron.down") }.buttonStyle(.plain).disabled(!canMoveDown).help("Lower priority")
                Spacer()
                filesButton(active: active) { IslandFocus.toggle(model, slab.id, active: active) }
            }
            .font(.system(size: 11))
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 9)).foregroundStyle(.secondary)
                    .help("Zone size — or drag the island's edge on the board")
                Slider(value: Binding<Double>(
                    get: { if let l = model.liveSlabRadius, l.id == slab.id { return Double(l.radius) }
                           return Double(zoneRadius) },
                    set: { (v: Double) in model.setLiveSlabRadius(slab.id, Float(v)) }),   // in-buffer scale during drag (smooth)
                    in: 2...40, onEditingChanged: { editing in if !editing { model.commitLiveSlabRadius() } })   // commit (persist + re-pack) on release
                Text("⌀\(Int((zoneRadius * 2).rounded()))").font(.cadCaption).foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
            }
            if fileCount == 0 && !active {
                Text("0 files — set a filter above (↵) or right-click files on the board → Move to slab.")
                    .font(.cadCaption).foregroundStyle(.orange.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
            }
            if active {
                IslandTransformFields(model: model, key: slab.id)   // C6: its place as numbers you can type
                IslandFiles(model: model, key: slab.id)
            }
        }
        .padding(.vertical, 3).padding(.horizontal, 4)
        .background(SlabsPanel.rowHighlight(active))   // selected on the board → its row lights up here
        .id(slab.id)                                   // scroll-to target for the board-click focus
        .onAppear { name = slab.name; contains = slab.rule?.query ?? "" }
        .onChange(of: slab.name) { _, n in name = n }   // an external rename (island card / MCP) refreshes the field
        .onChange(of: slab.rule?.query) { _, q in contains = q ?? "" }
    }

    private func ruleField(_ label: String, _ text: Binding<String>, _ hint: String, keepEnd: Bool = false,
                           onSubmit: @escaping () -> Void) -> some View {
        HStack(spacing: 3) {
            Text(label).font(.cadCaption).foregroundStyle(.secondary).fixedSize()
            TextField(hint, text: text).textFieldStyle(.roundedBorder).controlSize(.small)
                .truncationMode(keepEnd ? .head : .tail)
                .help(text.wrappedValue.isEmpty ? hint : text.wrappedValue)
                .onSubmit(onSubmit)
        }
    }

    private func setRule(query: String?, folders: [String]) {
        let r = GroupRule(kind: slab.rule?.kind, query: query, folders: folders, importsModule: slab.rule?.importsModule)
        model.setSlabRule(slab.id, r.isEmpty ? nil : r)
    }

    private func commitRule() { setRule(query: contains.isEmpty ? nil : contains, folders: folders) }

    /// ↵ in "under": the folder joins the slab's — unless no file is under it, which is said, with the nearest that
    /// exists (error prevention, NN/g #5: a typo used to make an empty island that looked like a working one).
    private func addFolder() {
        let f = newFolder.trimmingCharacters(in: .whitespaces)
        guard !f.isEmpty else { return }
        if let why = model.folderProblem(f) { folderNote = "Not added — \(why)"; return }
        folderNote = nil; newFolder = ""
        if !folders.contains(f) { setRule(query: slab.rule?.query, folders: folders + [f]) }
    }

    private func removeFolder(_ f: String) { setRule(query: slab.rule?.query, folders: folders.filter { $0 != f }) }

}

// MARK: - default (auto-base) island row — read, hide, promote

/// One DEFAULT island (auto-base). Hide (skip its directory — reversible from "Hidden islands"), or "Make slab"
/// to promote it to a custom slab seeded with its files. "Files" focuses it on the board and lists its files.
private struct DefaultIslandRow: View {
    @ObservedObject var model: AppModel
    let base: Base
    let fileCount: Int

    private var active: Bool { model.activePlateModule == base.id }

    @State private var name = ""
    @State private var caption = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                // A default island can be tinted like a slab — the override lives in overlay.baseColors.
                ColorPicker("", selection: Binding(
                    get: { BoardLayout.groupColor(model.overlay.baseColors[base.id], base.id).swiftColor },
                    set: { c in let hex = SlabsPanel.hexString(c); DispatchQueue.main.async { model.setIslandColor(base.id, hex) } }))
                    .labelsHidden().fixedSize()
                    .help("Island colour — overrides the automatic district tint")
                Image(systemName: base.isHub ? "sun.max.fill" : "hexagon.fill")
                    .foregroundStyle(base.isHub ? Color.orange : Color.secondary).frame(width: 18)
                // Editable NAME — a rename override (↵); clearing restores the directory name.
                TextField(base.name, text: $name)
                    .textFieldStyle(.plain).font(.panelRowSubtitle)
                    .onSubmit { model.setIslandName(base.id, name) }
                    .help("Rename this island (shown everywhere + sprayed big on its floor); empty restores “\(base.name)”")
                if base.isHub {
                    Text("HUB").font(.system(size: 8, weight: .bold))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Color.orange.opacity(0.22)).foregroundStyle(Color.orange).clipShape(Capsule())
                }
                Spacer(minLength: 4)
                Text("\(fileCount)f").font(.cadCaption).foregroundStyle(.secondary)
                if let dir = base.rootPath {
                    Button { model.setDirExcluded(dir, true) } label: { Image(systemName: "eye.slash") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Hide this island (skip “\(dir)”) — restore it under “Hidden islands” below")
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "paintbrush").font(.system(size: 9)).foregroundStyle(.secondary)
                    .help("Spray a caption UNDER the island's name on its floor")
                TextField("caption under the name…", text: $caption)
                    .textFieldStyle(.roundedBorder).controlSize(.small).font(.cadCaption)
                    .onSubmit { model.setIslandCaption(base.id, caption) }
            }
            HStack(spacing: 8) {
                Button {
                    _ = model.createSlab(name: base.name, members: Set(base.files.map { NodeID.file($0) }))
                } label: { Label("Make slab", systemImage: "plus.square.on.square") }
                    .controlSize(.small).help("Promote to a custom slab (seeded with its files) you can recolour, reshape and move")
                Spacer()
                filesButton(active: active) { IslandFocus.toggle(model, base.id, active: active) }
                    .font(.system(size: 11))
            }
            if active { IslandFiles(model: model, key: base.id) }
        }
        .padding(.vertical, 3).padding(.horizontal, 4)
        .background(SlabsPanel.rowHighlight(active))   // selected on the board → its row lights up here
        .id(base.id)                                   // scroll-to target for the board-click focus
        .onAppear {
            name = model.overlay.baseNames[base.id] ?? ""
            caption = model.overlay.baseCaptions[base.id] ?? ""
        }
        .onChange(of: model.overlay.baseNames[base.id]) { _, n in name = n ?? "" }        // external rename refreshes
        .onChange(of: model.overlay.baseCaptions[base.id]) { _, c in caption = c ?? "" }
    }
}

// MARK: - shared bits

/// The "Files" focus/expand control shared by both row kinds.
@ViewBuilder private func filesButton(active: Bool, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Label("Files", systemImage: active ? "chevron.down" : "chevron.right")
            .labelStyle(.titleAndIcon).foregroundStyle(active ? Color.accentColor : .secondary)
    }
    .buttonStyle(.plain).help("Focus this island on the board and list its files")
}

/// Tap-to-focus shared by both row kinds: clear any prior selection (so a big island's glow can't pile into a
/// blown-out bloom blob), then focus the island — or collapse it if already active.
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
        let preview = model.islandFilePreview(key, cap: Self.cap)   // kept per assignment: never the whole island per render
        let paths = preview.paths
        VStack(alignment: .leading, spacing: 0) {
            if paths.isEmpty {
                Text("No files on this island yet.").font(.cadCaption).foregroundStyle(.secondary).padding(.vertical, 2)
            } else {
                ForEach(paths, id: \.self) { path in
                    let id = NodeID.file(path)
                    HStack(spacing: 6) {
                        Image(systemName: NodeKind.file.glyphName)   // a file row (asking the code graph rebuilt it on 500k files)
                            .font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
                        Text((path as NSString).lastPathComponent).font(.cadCaption).lineLimit(1)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 1)
                    .onTapGesture { model.openNodeInCode(id) }
                }
                if preview.total > paths.count {
                    Text("…and \((preview.total - paths.count).formatted()) more").font(.cadCaption).foregroundStyle(.secondary).padding(.top, 1)
                }
            }
        }
        .padding(.leading, 6).padding(.top, 2)
    }
}

/// A slab's folders as tokens (QA3-07): the leaf, which is what tells folders apart, with the full path in its tooltip,
/// and an × that takes it off the slab. They wrap onto as many lines as they need.
struct FolderTokens: View {
    let folders: [String]
    let onRemove: (String) -> Void

    var body: some View {
        WrapLayout(spacing: 4) {
            ForEach(folders, id: \.self) { f in
                HStack(spacing: 3) {
                    Image(systemName: "folder").font(.system(size: 9)).foregroundStyle(.secondary)
                    Text((f as NSString).lastPathComponent.isEmpty ? f : (f as NSString).lastPathComponent)
                        .font(.cadCaption).lineLimit(1)
                    Button { onRemove(f) } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 9)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("Remove \(f)").help("Take “\(f)” off this slab")
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.secondary.opacity(0.14), in: Capsule())
                .help(f)
                .accessibilityElement(children: .contain).accessibilityLabel("Folder \(f)")
            }
        }
    }
}

/// Lays its children out left to right, wrapping to a new line when the next one doesn't fit.
struct WrapLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            for (i, x) in zip(row.items, row.xs) {
                subviews[i].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y), proposal: .unspecified)
            }
        }
    }

    private struct Row { var items: [Int] = []; var xs: [CGFloat] = []; var width: CGFloat = 0; var height: CGFloat = 0; var y: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            var row = rows[rows.count - 1]
            if !row.items.isEmpty, row.width + spacing + size.width > width {
                let y = row.y + row.height + spacing
                rows.append(Row(y: y)); row = rows[rows.count - 1]
            }
            row.xs.append(row.items.isEmpty ? 0 : row.width + spacing)
            row.width = (row.items.isEmpty ? 0 : row.width + spacing) + size.width
            row.items.append(i)
            row.height = max(row.height, size.height)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
