import SwiftUI

// The right-hand inspector: tabs for the repo tree ("Files") and the selected file's
// source ("Code"). Both share the same selection in AppModel.
struct RightPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        TabView {
            RepoTreePanel(model: model)
                .tabItem { Label("Files", systemImage: "list.bullet.indent") }
            SourceView(model: model)
                .tabItem { Label("Code", systemImage: "doc.plaintext") }
        }
        .frame(minWidth: 260, idealWidth: 340, maxWidth: 560)
    }
}
