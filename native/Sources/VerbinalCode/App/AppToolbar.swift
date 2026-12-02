import AppKit
import SwiftUI

// The window's REAL unified toolbar — the IDE chassis. The item set is FIXED: contextual controls
// DISABLE (never appear/disappear), so the toolbar never reflows. Each item hosts a small SwiftUI
// view observing AppModel, which gives live enablement without NSToolbarItem-validation plumbing.
// (The old "toolbar" was a floating HStack painted over the 3-D scene; it collided with the anchored
// cards and its contextual buttons jumped in and out.)
@MainActor
final class AppToolbarController: NSObject, NSToolbarDelegate {
    static let shared = AppToolbarController()

    private enum ID {
        static let project   = NSToolbarItem.Identifier("vc.project")
        static let nav       = NSToolbarItem.Identifier("vc.nav")
        static let viewMode  = NSToolbarItem.Identifier("vc.viewMode")
        static let tools     = NSToolbarItem.Identifier("vc.tools")
        static let arrange   = NSToolbarItem.Identifier("vc.arrange")
        static let snapshot  = NSToolbarItem.Identifier("vc.snapshot")
        static let lights    = NSToolbarItem.Identifier("vc.lights")
        static let edit      = NSToolbarItem.Identifier("vc.edit")
        static let viewMenu  = NSToolbarItem.Identifier("vc.viewMenu")
        static let inspector = NSToolbarItem.Identifier("vc.inspector")
        static let help      = NSToolbarItem.Identifier("vc.help")
        // Verbinal's trailing cluster: robot (AI agent · pending) · inspector · gear (Settings) · About.
        static let agent     = NSToolbarItem.Identifier("vc.agent")
        static let settings  = NSToolbarItem.Identifier("vc.settings")
        static let about     = NSToolbarItem.Identifier("vc.about")
    }

    func makeToolbar() -> NSToolbar {
        let tb = NSToolbar(identifier: "vc.main")
        tb.delegate = self
        tb.displayMode = .iconOnly
        tb.allowsUserCustomization = false
        return tb
    }

    private var order: [NSToolbarItem.Identifier] {
        [ID.project, ID.nav, .flexibleSpace,
         ID.viewMode, ID.tools, ID.arrange, .flexibleSpace,
         ID.snapshot, ID.lights, ID.edit, ID.viewMenu, ID.help,
         ID.agent, ID.inspector, ID.settings, ID.about]
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { order }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { order }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func hosted<V: View>(_ v: V, label: String) -> NSToolbarItem {
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = NSHostingView(rootView: v)
            item.label = label
            return item
        }
        switch id {
        case ID.project:   return hosted(ProjectSwitcher(model: .shared), label: "Project")
        case ID.nav:       return hosted(NavCluster(model: .shared), label: "Navigate")
        case ID.viewMode:  return hosted(ViewModeControl(model: .shared), label: "Granularity")
        case ID.tools:     return hosted(ToolPalette(model: .shared), label: "Tool")
        case ID.arrange:   return hosted(ArrangeMenu(model: .shared), label: "Arrange")
        case ID.snapshot:  return hosted(SnapshotButton(model: .shared), label: "Snapshot")
        case ID.lights:    return hosted(LightsButton(model: .shared), label: "Lights")
        case ID.edit:      return hosted(EditToggle(model: .shared), label: "Edit")
        case ID.viewMenu:  return hosted(ViewOptionsMenu(model: .shared), label: "View")
        case ID.inspector: return hosted(InspectorToggle(model: .shared), label: "Inspector")
        case ID.help:      return hosted(HelpButton(), label: "Help")
        case ID.agent:     return hosted(AgentToolbarButton(), label: "AI Agent")
        case ID.settings:  return hosted(SettingsToolbarButton(), label: "Settings")
        case ID.about:     return hosted(AboutToolbarButton(), label: "About")
        default:           return nil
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
            ForEach(model.recentProjects, id: \.id) { p in
                Button(p.name) { model.openRepoFromUI(root: p.repoRoot) }   // guarded: prompts on unsaved edits
            }
            if !model.recentProjects.isEmpty { Divider() }
            Button("Open Folder…") { model.promptAndLoad() }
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
        HStack(spacing: 2) {
            Button { model.navigateBack() } label: { Image(systemName: "chevron.backward") }
                .help("Back — the camera spot before the last jump (B)")
                .accessibilityLabel("Back")
                .pointable("toolbar.back")
            Button { model.frameSelectionOrHome() } label: { Image(systemName: "scope") }
                .help("Frame the selection — or fly home when nothing is selected (F)")
                .accessibilityLabel("Frame Selection")
                .pointable("toolbar.frame")
        }
        .buttonStyle(.bordered)
        .disabled(model.repo == nil)
    }
}

/// The Files | Functions granularity control (moved from the old floating strip).
private struct ViewModeControl: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Picker("", selection: Binding(get: { model.viewMode },
                                      set: { if $0 != model.viewMode { model.toggleViewMode() } })) {
            Text("Files").tag(ViewMode.file)
            Text("Functions").tag(ViewMode.function)
        }
        .pickerStyle(.segmented).fixedSize().labelsHidden()
        .disabled(model.repo == nil)
        .help("Board granularity: one box per file, or a glyph per function")
    }
}

/// The FIXED tool palette (select · move files · move · rotate · resize) — segments disable when
/// inapplicable instead of the old buttons popping in and out. Clicking the active tool re-selects.
private struct ToolPalette: View {
    @ObservedObject var model: AppModel
    /// Each tool: its icon, its name (what VoiceOver and the pointing tools read — not the icon's), its tip.
    private static let items: [(AppModel.BoardTool, String, String, String)] = [
        (.select,    "cursorarrow",   "Select",     "Select — click · ⇧-drag box-select"),
        (.moveFiles, "doc.on.doc",    "Move Files", "Move files — drag the SELECTED files onto another island"),
        (.move,      "arrow.up.and.down.and.arrow.left.and.right", "Move", "Move — drag the active group/plate to relocate it"),
        (.rotate,    "rotate.3d",     "Rotate",     "Rotate — drag to tumble the active plate on all 3 axes"),
        (.resize,    "arrow.up.left.and.arrow.down.right", "Resize", "Resize — drag the active slab's edge to size its zone"),
    ]
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Self.items, id: \.0) { tool, icon, name, hint in
                Button {
                    model.boardTool = (model.boardTool == tool && tool != .select) ? .select : tool
                } label: {
                    Image(systemName: icon).frame(width: 20)
                }
                .buttonStyle(.bordered)
                .tint(model.boardTool == tool ? Color.accentColor : nil)
                .disabled(!model.canUse(tool) || model.repo == nil)
                .help(hint)
                .accessibilityLabel(name)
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
            Divider()
            Button("Reset Layout") { model.resetLayout() }
            Button("Reset Plates") { model.resetPlateOffsets() }
                .disabled(model.overlay.plateOffsets.isEmpty)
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
            .buttonStyle(.bordered)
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
            .buttonStyle(.bordered)
            .disabled(model.repo == nil)
            .help("Scene lights: mode, key position + brightness, ambient, glow")
            .popover(isPresented: $show, arrowEdge: .bottom) { LightingPanel(model: model) }
            .accessibilityLabel("Lights")
            .pointable("toolbar.lights", opens: "Lights")
            .uiPresented("Lights", .popover, isPresented: $show)   // open_ui / close_ui "Lights"
    }
}

private struct EditToggle: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Button {
            model.shapeEditMode.toggle()
        } label: { Image(systemName: model.shapeEditMode ? "cube.fill" : "cube") }
            .buttonStyle(.bordered)
            .tint(model.shapeEditMode ? Color.accentColor : nil)
            .disabled(model.repo == nil)
            .help("Edit shapes: click any shape on the board to restyle it")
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
        .buttonStyle(.bordered)
        .tint(model.inspectorVisible ? Color.accentColor : nil)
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
            .buttonStyle(.bordered)
            .help("CodeWorld controls")
            .popover(isPresented: $show, arrowEdge: .bottom) { HelpSheet() }
            .accessibilityLabel("CodeWorld Controls")
            .pointable("toolbar.help", opens: "CodeWorld Controls")
            .uiPresented("CodeWorld Controls", .popover, isPresented: $show)   // open_ui / close_ui "CodeWorld Controls"
    }
}
