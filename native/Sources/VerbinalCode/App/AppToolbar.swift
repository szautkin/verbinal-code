import AppKit
import SwiftUI

// The window's REAL unified toolbar — the IDE chassis. The item set is FIXED: contextual controls
// DISABLE (never appear/disappear), so the toolbar never reflows. Each item hosts a small SwiftUI
// view observing AppModel, which gives live enablement without NSToolbarItem-validation plumbing.
// (The old "toolbar" was a floating HStack painted over the 3-D scene; it collided with the anchored
// cards and its contextual buttons jumped in and out.)
//
// Grouped by what the person is doing — each group one shared region (Gestalt common region + proximity), so the
// toolbar reads as five things, not sixteen (Norman: a visible conceptual model):
//   WHERE   project ▾ │ back · frame          which world, and where in it
//   LENS    Files | Functions                  what the world shows
//   ARRANGE select · move files · move · rotate · resize │ arrange ▾    what a drag does, and the layout verbs
//   SCENE   lights · edit shapes · view ▾ │ export image                  how it looks, and a picture of it
//   APP     help · robot · inspector · gear · About                       Verbinal's trailing cluster, help first
@MainActor
final class AppToolbarController: NSObject, NSToolbarDelegate {
    static let shared = AppToolbarController()

    private enum ID {
        static let place   = NSToolbarItem.Identifier("vc.where")
        static let lens    = NSToolbarItem.Identifier("vc.lens")
        static let arrange = NSToolbarItem.Identifier("vc.arrange")
        static let scene   = NSToolbarItem.Identifier("vc.scene")
        static let app     = NSToolbarItem.Identifier("vc.app")
    }

    func makeToolbar() -> NSToolbar {
        let tb = NSToolbar(identifier: "vc.main")
        tb.delegate = self
        tb.displayMode = .iconOnly
        tb.allowsUserCustomization = false
        return tb
    }

    private var order: [NSToolbarItem.Identifier] {
        [ID.place, .flexibleSpace, ID.lens, ID.arrange, .flexibleSpace, ID.scene, .space, ID.app]
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { order }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { order }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func hosted<V: View>(_ v: V, label: String, priority: NSToolbarItem.VisibilityPriority = .standard) -> NSToolbarItem {
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = NSHostingView(rootView: v)
            item.label = label
            item.visibilityPriority = priority
            return item
        }
        let model = AppModel.shared
        switch id {
        case ID.place:
            return hosted(ToolbarGroup {
                ProjectSwitcher(model: model)
                ToolbarDivider()
                NavCluster(model: model)
            }, label: "Navigate", priority: .high)
        case ID.lens:
            return hosted(ViewModeControl(model: model), label: "Granularity")
        case ID.arrange:
            return hosted(ToolbarGroup {
                ToolPalette(model: model)
                ToolbarDivider()
                ArrangeMenu(model: model)
            }, label: "Arrange")
        case ID.scene:
            return hosted(ToolbarGroup {
                LightsButton(model: model)
                EditToggle(model: model)
                ViewOptionsMenu(model: model)
                ToolbarDivider()
                SnapshotButton(model: model)
            }, label: "Scene", priority: .low)
        case ID.app:   // never overflows: the assistant's robot and Settings stay in reach
            return hosted(ToolbarGroup {
                HelpButton()
                AgentToolbarButton()
                InspectorToggle(model: model)
                SettingsToolbarButton()
                AboutToolbarButton()
            }, label: "App", priority: .user)
        default:
            return nil
        }
    }
}

// MARK: - the toolbar's look

/// Related controls as one shared rounded region — the same quiet track the Files | Functions control draws, so the
/// groups read alike — with `ToolbarDivider` between the parts of a group.
struct ToolbarGroup<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 1) { content }
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
            .fixedSize()
            .padding(.horizontal, ToolbarGap.half)   // groups never touch, even when the window is narrow
    }
}

/// Half the space between two toolbar groups: more than the space inside one, so proximity alone tells them apart.
enum ToolbarGap { static let half: CGFloat = 5 }

/// A thin rule between the parts of one group.
struct ToolbarDivider: View {
    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.16)).frame(width: 1, height: 16).padding(.horizontal, 4)
            .accessibilityHidden(true)
    }
}

/// One toolbar icon (Norman's signifiers and feedback): full contrast when it can be used and dimmed when it cannot, so
/// an enabled control never looks disabled; a highlight under the pointer says it can be pressed; a filled pill —
/// the selected segment's look — says its mode is on.
struct ToolbarIconStyle: ButtonStyle {
    var on = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, on: on) }

    private struct Face: View {
        let configuration: Configuration
        let on: Bool
        @SwiftUI.Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 15))
                .foregroundStyle(enabled ? Color.primary : Color.primary.opacity(0.28))
                .frame(minWidth: 28, minHeight: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(fill))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }

        private var fill: Color {
            if on { return Color.primary.opacity(configuration.isPressed ? 0.26 : 0.18) }
            guard enabled else { return .clear }
            if configuration.isPressed { return Color.primary.opacity(0.14) }
            return hovering ? Color.primary.opacity(0.08) : .clear
        }
    }
}

// MARK: - items

/// LEADING: the project switcher (VS Code-style) — the open repo's name; click for recent projects
/// (the ProjectStore already tracks them; `open_project` over MCP uses the same registry) + Open….
private struct ProjectSwitcher: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Menu {
            let recents = model.recentProjects
            let titles = RecentProjects.titles(recents)   // same-named folders say where they live
            ForEach(recents, id: \.id) { p in
                Button(titles[p.id] ?? p.name) { model.openRepoFromUI(root: p.repoRoot) }   // guarded: prompts on unsaved edits
            }
            if !recents.isEmpty { Divider() }
            Button("Open Folder…") { model.promptAndLoad() }
            if model.repo != nil {
                Divider()
                Button("Close Project") { model.closeRepository() }
            }
        } label: {
            // A menu is read by its label's icon: the icon carries the name (else it read as "move").
            Label { Text(projectName) } icon: { Image(systemName: "folder").accessibilityLabel(Text(projectName)) }
                .font(.system(size: 12, weight: .medium))
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Switch repository — recent projects, or open a folder (⌘O)")
        .pointable("toolbar.project")
    }

    private var projectName: String {
        model.repo.map { ($0.root as NSString).lastPathComponent } ?? "Open Repository"
    }
}

/// LEADING: the browser-style nav cluster — Back through the camera history, Frame/Home.
private struct NavCluster: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 1) {
            Button { model.navigateBack() } label: { Image(systemName: "chevron.backward") }
                .help(model.repo == nil ? "Back — open a repository first"
                      : model.focusPath.isEmpty ? "Back — the camera spot before the last jump (B)"
                      : "Back — step out of “\(model.focusPath.last?.name ?? "")” (B or Esc)")
                .accessibilityLabel("Back")
                .pointable("toolbar.back")
            Button { model.frameSelectionOrHome() } label: { Image(systemName: "scope") }
                .help(model.repo == nil ? "Frame — open a repository first" : "Frame the selection — or fly home when nothing is selected (F)")
                .accessibilityLabel("Frame Selection")
                .pointable("toolbar.frame")
        }
        .buttonStyle(ToolbarIconStyle())
        .disabled(model.repo == nil)
    }
}

/// The Files | Functions granularity control (moved from the old floating strip).
private struct ViewModeControl: View {
    @ObservedObject var model: AppModel
    var body: some View {
        // The segmented control in the AppKit toolbar reports a click while SwiftUI is still updating the toolbar, and
        // toggling publishes the mode, the selection and the board ("Publishing changes from within view updates").
        // So the board switches on the next turn of the run loop, once that update is over.
        Picker("", selection: Binding(get: { model.viewMode },
                                      set: { chosen in
                                          guard chosen != model.viewMode else { return }
                                          DispatchQueue.main.async { if chosen != model.viewMode { model.toggleViewMode() } }
                                      })) {
            Text("Files").tag(ViewMode.file)
            Text("Functions").tag(ViewMode.function)
        }
        .pickerStyle(.segmented).fixedSize().labelsHidden()
        .padding(.horizontal, ToolbarGap.half)
        .disabled(model.repo == nil)
        .help(help)
    }
    /// What the control does — and, where the board is mostly in a language whose functions aren't read, that those
    /// files stay buildings in both views (asked of the island in view: a memo per file list).
    private var help: String {
        let base = "Board granularity: one box per file, or a glyph per function"
        let _ = model.unreadCountsLanded   // a big repo's count lands later: re-read then
        guard let island = model.languageScopeIsland, let u = model.unreadSource(island: island), u.unread > 0 else { return base }
        return base + " · \(u.languages.prefix(3).joined(separator: ", ")) files stay buildings in both views: their functions aren't read yet"
    }
}

/// The FIXED tool palette (select · move files · move · rotate · resize) — segments disable when
/// inapplicable instead of the old buttons popping in and out. Clicking the active tool re-selects.
private struct ToolPalette: View {
    @ObservedObject var model: AppModel
    /// Each tool: its icon, its name (what VoiceOver and the pointing tools read — not the icon's), its tip. The icons
    /// show the act (Norman's mapping): two boxes trading places for files going to another island — not the Copy
    /// icon it used to borrow — and a turning square for Rotate, not the globe `rotate.3d` reads as.
    private static let items: [(AppModel.BoardTool, String, String, String)] = [
        (.select,    "cursorarrow",   "Select",     "Select — click · ⇧-drag box-select"),
        (.moveFiles, "rectangle.2.swap", "Move Files", "Move files — drag the SELECTED files onto another island"),
        (.move,      "arrow.up.and.down.and.arrow.left.and.right", "Move", "Move — drag the active group/plate to relocate it"),
        (.rotate,    "rotate.right",  "Rotate",     "Rotate — drag to tumble the active plate on all 3 axes"),
        (.resize,    "arrow.up.left.and.arrow.down.right", "Resize", "Resize — drag the active slab's edge to size its zone"),
    ]

    /// Why a tool cannot be used now, said where the person looks for it (NN/g: a disabled control says what enables it).
    private func unavailable(_ tool: AppModel.BoardTool) -> String? {
        if model.repo == nil { return "open a repository first" }
        guard !model.canUse(tool) else { return nil }
        switch tool {
        case .select: return nil
        case .moveFiles: return "select files on the board first"
        case .move, .rotate: return "click an island or a group first"
        case .resize: return "click a slab first"
        }
    }

    var body: some View {
        HStack(spacing: 1) {
            ForEach(Self.items, id: \.0) { tool, icon, name, hint in
                let why = unavailable(tool)
                Button {
                    model.boardTool = (model.boardTool == tool && tool != .select) ? .select : tool
                } label: {
                    Image(systemName: icon)
                }
                .buttonStyle(ToolbarIconStyle(on: model.boardTool == tool && model.repo != nil))
                .disabled(why != nil)
                .help(why.map { "\(name) — \($0)" } ?? hint)
                .accessibilityLabel(name)
                .accessibilityHint(why ?? "")
                .accessibilityAddTraits(model.boardTool == tool ? .isSelected : [])
                .pointable("toolbar.tool.\(tool.rawValue)")
            }
        }
    }
}

/// The Arrange menu — group/scatter/onion/reset verbs, enabled per state (never hidden).
private struct ArrangeMenu: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Menu {
            Button("Group from Selection (\(model.selection.count))") {
                _ = model.createGroupFromSelection(name: "Group \(model.overlay.groups.count + 1)")
                model.flashInfo("Grouped \(model.selection.count) element(s). Pick the Move tool to drag it.")
            }.disabled(model.selection.isEmpty)
            Divider()
            Button("Spread Group More") { model.scatterActiveGroup(by: 0.35) }
                .disabled(model.activeGroupID == nil)
            Button("Gather Group") { model.scatterActiveGroup(by: -0.35) }
                .disabled(model.activeGroupID == nil)
            Button("Onion Layout (All Groups)") { model.applyOnionLayout() }
                .disabled(model.overlay.groups.isEmpty)
            if model.blueprint != nil {
                Menu("Arrange Blueprint") {
                    Button("Active Pattern (\(model.blueprint?.project.pattern?.displayName ?? BlueprintPattern.pipeline.displayName))") {
                        model.arrangeBlueprint()
                    }
                    Divider()
                    ForEach(BlueprintPattern.allCases, id: \.self) { pat in
                        Button(pat.displayName) { model.arrangeBlueprint(pattern: pat) }
                    }
                }
                .disabled(model.blueprint?.nodes.isEmpty ?? true)
            }
            Divider()
            Button("Reset Layout") { model.resetLayout() }
            Button("Reset Plates") { model.resetPlateOffsets() }
                .disabled(!model.hasPlateMoves)   // any island moved or turned, slabs included (A6)
        } label: {
            Label { Text("Arrange") } icon: {
                Image(systemName: "square.grid.3x1.below.line.grid.1x2").accessibilityLabel(Text("Arrange"))
            }
        }
        .menuStyle(.borderlessButton).fixedSize()
        .disabled(model.repo == nil)
        .help("Group the selection · scatter/gather · onion layout · reset")
        .pointable("toolbar.arrange")
    }
}

private struct SnapshotButton: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Button { model.exportBoardImage() } label: { Image(systemName: "camera") }
            .buttonStyle(ToolbarIconStyle())
            .disabled(model.repo == nil)
            .help("Export the board as a PNG image (⇧⌘E)")
            .accessibilityLabel("Export Image")
            .pointable("toolbar.snapshot")
    }
}

private struct LightsButton: View {
    @ObservedObject var model: AppModel
    @State private var show = false
    var body: some View {
        Button { show.toggle() } label: { Image(systemName: "lightbulb") }
            .buttonStyle(ToolbarIconStyle(on: show))
            .disabled(model.repo == nil)
            .help("Scene lights: mode, key position + brightness, ambient, glow")
            .popover(isPresented: $show, arrowEdge: .bottom) { LightingPanel(model: model) }
            .accessibilityLabel("Lights")
            .pointable("toolbar.lights", opens: "Lights")
            .uiPresented("Lights", .popover, isPresented: $show)   // open_ui / close_ui "Lights"
    }
}

/// Restyle mode — a click on a shape opens its style editor. It changes how things LOOK, so it sits with the scene's
/// controls, and its brush says "restyle" (it was a cube, which said nothing about what a click would do).
private struct EditToggle: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Button {
            model.shapeEditMode.toggle()
        } label: { Image(systemName: model.shapeEditMode ? "paintbrush.pointed.fill" : "paintbrush.pointed") }
            .buttonStyle(ToolbarIconStyle(on: model.shapeEditMode))
            .disabled(model.repo == nil)
            .help(model.shapeEditMode ? "Edit shapes is on: click any shape on the board to restyle it — click here to stop"
                                      : "Edit shapes: click any shape on the board to restyle it")
            .accessibilityLabel("Edit Shapes")
            .accessibilityAddTraits(model.shapeEditMode ? .isSelected : [])
            .pointable("toolbar.edit")
    }
}

/// The View options menu, restructured IDE-style: Layout / Overlays / Appearance / Data.
private struct ViewOptionsMenu: View {
    @ObservedObject var model: AppModel

    private func linkBinding(_ kind: LinkKind) -> Binding<Bool> {
        Binding(get: { !model.hiddenLinkKinds.contains(kind) }, set: { model.setLinkKind(kind, visible: $0) })
    }
    private func tierBinding(_ tier: Tier) -> Binding<Bool> {
        Binding(get: { model.visibleTiers.contains(tier) }, set: { model.setTierVisible(tier, $0) })
    }

    var body: some View {
        Menu {
            Menu("Layout") {
                BoardToggle.islands.toggleRow(model)
                BoardToggle.plates.toggleRow(model)
                BoardToggle.galaxy.toggleRow(model)
                Picker("Default Plate Shape", selection: Binding(get: { model.plateShape }, set: { model.setPlateShape($0) })) {
                    Text("Rectangle").tag(PlateShape.rect)
                    Text("Circle").tag(PlateShape.circle)
                    Text("Octagon").tag(PlateShape.octagon)
                }.pickerStyle(.menu)
                Menu("Skip Directories") {
                    let dirs = model.skippableDirs()
                    if dirs.isEmpty {
                        Button("Open a repo first") {}.disabled(true)
                    } else {
                        Section("Checked dirs are hidden from the board + islands") {
                            ForEach(dirs, id: \.dir) { d in
                                Toggle("\(d.dir)  ·  \(d.files) files",
                                       isOn: Binding(get: { d.excluded }, set: { model.setDirExcluded(d.dir, $0) }))
                            }
                        }
                    }
                }
            }
            Menu("Overlays") {
                Section("Tiers") {
                    Toggle("Sky (Heaven)", isOn: tierBinding(.sky))
                    Toggle("Surface (Ground)", isOn: tierBinding(.surface))
                    Toggle("Underground", isOn: tierBinding(.underground))
                }
                Section("Links") {
                    Toggle("All Links", isOn: Binding(get: { model.showLinks }, set: { model.showLinks = $0 }))
                    Toggle("Imports", isOn: linkBinding(.imports))
                    Toggle("Calls", isOn: linkBinding(.calls))
                    Toggle("External I/O", isOn: linkBinding(.external))
                    Toggle("Islands: Bundles Only", isOn: Binding(get: { model.declutterBaseLinks }, set: { model.setDeclutterBaseLinks($0) }))
                }
                BoardToggle.paradigmHue.toggleRow(model)
                BoardToggle.names.toggleRow(model)
                BoardToggle.waterNames.toggleRow(model)
                BoardToggle.people.toggleRow(model)
                BoardToggle.threeD.toggleRow(model)
            }
            Menu("Appearance") {
                Picker("Background", selection: Binding(get: { model.backgroundStyle }, set: { model.setBackgroundStyle($0) })) {
                    ForEach(BackgroundStyle.allCases, id: \.self) { Text($0.label).tag($0) }
                }.pickerStyle(.menu)
                Picker("Material Finish", selection: Binding(get: { model.materialFinish }, set: { model.setMaterialFinish($0) })) {
                    ForEach(MaterialFinish.allCases, id: \.self) { Text($0.label).tag($0) }
                }.pickerStyle(.menu)
                Picker("Lighting", selection: Binding(get: { model.lightMode }, set: { model.setLightMode($0) })) {
                    ForEach(LightMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }.pickerStyle(.menu)
            }
            Menu("Data") {
                BoardToggle.watch.toggleRow(model)
                Picker("Lock/Generated Files", selection: Binding(get: { model.noiseDisplay }, set: { model.setNoiseDisplay($0) })) {
                    Text("Shrink").tag(NoiseDisplay.shrunk)
                    Text("Real Size").tag(NoiseDisplay.real)
                    Text("Hide").tag(NoiseDisplay.hidden)
                }.pickerStyle(.menu)
                Button("Re-analyze Repo") { model.reanalyze() }.disabled(model.repo == nil)
            }
        } label: {
            Label { Text("View Options") } icon: { Image(systemName: "eye").accessibilityLabel(Text("View Options")) }
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("Layout · overlays · appearance · data")
        .pointable("toolbar.view")
    }
}

/// The classic IDE inspector toggle: show/hide the right panel. Persisted.
private struct InspectorToggle: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Button { model.inspectorVisible.toggle() } label: {
            Image(systemName: "sidebar.right")
        }
        .buttonStyle(ToolbarIconStyle(on: model.inspectorVisible))
        .help("Show or hide the inspector panel (⌥⌘0)")
        .accessibilityLabel("Inspector")
        .accessibilityAddTraits(model.inspectorVisible ? .isSelected : [])
        .pointable("toolbar.inspector")
    }
}

private struct HelpButton: View {
    @State private var show = false
    var body: some View {
        Button { show.toggle() } label: { Image(systemName: "questionmark.circle") }
            .buttonStyle(ToolbarIconStyle(on: show))
            .help("CodeWorld controls")
            .popover(isPresented: $show, arrowEdge: .bottom) { HelpSheet() }
            .accessibilityLabel("CodeWorld Controls")
            .pointable("toolbar.help", opens: "CodeWorld Controls")
            .uiPresented("CodeWorld Controls", .popover, isPresented: $show)   // open_ui / close_ui "CodeWorld Controls"
    }
}
