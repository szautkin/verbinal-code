import SwiftUI

// The right-hand inspector: tabs for the repo tree ("Files") and the selected file's
// source ("Code"). Both share the same selection in AppModel. Clicking a function in the
// 3D board auto-switches to Code so the spotlighted function comes into view.
struct RightPanel: View {
    @ObservedObject var model: AppModel
    @State private var tab: Tab = .files

    enum Tab { case files, code }

    var body: some View {
        TabView(selection: $tab) {
            RepoTreePanel(model: model)
                .tabItem { Label("Files", systemImage: "list.bullet.indent") }
                .tag(Tab.files)
            SourceView(model: model)
                .tabItem { Label("Code", systemImage: "doc.plaintext") }
                .tag(Tab.code)
        }
        .frame(minWidth: 260, idealWidth: 340, maxWidth: 560)
        .onChange(of: model.selectedFunction?.id) { _, id in
            if id != nil { tab = .code }   // selecting a function jumps to the Code tab
        }
    }
}
