import SwiftUI

// The right-hand inspector: tabs for the repo tree ("Files") and the selected file's
// source ("Code"). Both share the same selection in AppModel. Clicking a function in the
// 3D board auto-switches to Code so the spotlighted function comes into view.
//
// NOTE: this deliberately does NOT use a SwiftUI `TabView`. TabView wraps its children in an
// `NSTabView` + an extra `NSHostingView`, and that host fails to composite the Code editor's
// layer-backed `NSTextView` to screen — the "blank Code panel". The runtime diagnostic showed the
// text view's OWN layer holds the glyphs (layerLightPx > 0) yet nothing reaches the window. A plain
// segmented control + a direct conditional host renders the active panel live and composites it.
struct RightPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.rightTab) {   // model-driven so MCP set_panel_tab can switch it
                Label("Files", systemImage: "list.bullet.indent").tag(AppModel.RightTab.files)
                Label("Code", systemImage: "doc.plaintext").tag(AppModel.RightTab.code)
                Label("Search", systemImage: "magnifyingglass").tag(AppModel.RightTab.search)
                Label("Legend", systemImage: "paintpalette").tag(AppModel.RightTab.legend)
                Label("Selection", systemImage: "cube.transparent").tag(AppModel.RightTab.selection)
                Label("Bases", systemImage: "hexagon").tag(AppModel.RightTab.bases)
                Label("Slabs", systemImage: "square.stack.3d.up").tag(AppModel.RightTab.slabs)
                Label("History", systemImage: "clock.arrow.circlepath").tag(AppModel.RightTab.history)
                Label("Flows", systemImage: "point.topleft.down.to.point.bottomright.curvepath").tag(AppModel.RightTab.flows)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .labelStyle(.iconOnly)   // 9 tabs — icon-only so they all fit the panel (text labels overflowed/hid Slabs)
            .pointable("panel.tabs")   // the pointer's: select_ui "Legend" picks a segment, as a click would
            .padding(.horizontal, 8)
            .padding(.vertical, 6)

            Divider()

            Group {
                switch model.rightTab {
                case .files:     RepoTreePanel(model: model)
                case .code:      SourceView(model: model)
                case .search:    SearchPanel(model: model)
                case .legend:    LegendPanel(model: model)
                case .selection: SelectionPanel(model: model)
                case .bases:     BasesPanel(model: model)
                case .slabs:     SlabsPanel(model: model)
                case .history:   HistoryPanel(model: model)
                case .flows:     FlowsPanel(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 340, idealWidth: 340, maxWidth: 560)   // min == ideal: the split OPENS at 340 (the
        // board has layoutPriority, which pushes a flexible panel to its floor) and the user drags wider
        // (Single-click on the board selects without switching tabs; a double-click opens Code via
        // openInCode, and MCP select_function switches explicitly — so no auto-switch here.)
    }
}
