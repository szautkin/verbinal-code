import SwiftUI

/// A PERSISTENT notice that the board is showing only part of the repo, with the action that lifts the cap.
/// The transient `flashInfo` toast says the same thing for four seconds and then leaves no trace — on a
/// half-million-file checkout the fact that 99% of the repo is missing has to stay on screen, and has to be
/// fixable from where it is stated.
///
/// The button names the real total rather than saying "Show all", because that number IS the warning: a
/// whole-repo load stat-reads every file, so the cost is the user's to accept knowingly. Once loaded, the
/// board aggregates islands into bare slabs past `AppModel.aggregateAboveFiles`, so the result stays
/// navigable and can be expanded island by island.
struct TruncatedRepoBanner: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.dashed").foregroundStyle(.orange)
            Text("Showing \((model.repo?.files.count ?? 0).formatted()) of \(model.repoTotalFiles.formatted()) files")
                .font(.system(size: 11, design: .monospaced))
            Button("Show all \(model.repoTotalFiles.formatted())") { model.showAllFiles() }
                .buttonStyle(.borderless)
                .font(.system(size: 11, weight: .semibold))
                .help("Load every file in the repository. Heavy on a large checkout — the whole tree is read to measure it.")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.black.opacity(0.6), in: Capsule())
        .overlay(Capsule().strokeBorder(.orange.opacity(0.25)))
        .padding(.top, model.mcpInfo == nil ? 56 : 96)   // clear the info banner when both are up
    }
}
