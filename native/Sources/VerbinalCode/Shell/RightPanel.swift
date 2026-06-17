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
    @State private var tab: Tab = .files

    enum Tab { case files, code, legend }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Label("Files", systemImage: "list.bullet.indent").tag(Tab.files)
                Label("Code", systemImage: "doc.plaintext").tag(Tab.code)
                Label("Legend", systemImage: "paintpalette").tag(Tab.legend)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 8)
            .padding(.vertical, 6)

            Divider()

            Group {
                switch tab {
                case .files:  RepoTreePanel(model: model)
                case .code:   SourceView(model: model)
                case .legend: LegendPanel(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 260, idealWidth: 340, maxWidth: 560)
        .onChange(of: model.selectedFunction?.id) { _, id in
            if id != nil { tab = .code }   // selecting a function jumps to the Code tab
        }
    }
}
