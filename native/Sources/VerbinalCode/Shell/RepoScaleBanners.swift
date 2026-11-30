import SwiftUI

/// The board's PERSISTENT scale notices, stacked under the top bar. Each states something the board cannot
/// show by itself — what is missing is invisible — and each carries the action that changes it. A transient
/// `flashInfo` toast says it for four seconds and leaves no trace; on a half-million-file checkout these
/// facts have to stay on screen while the user is looking at the result.
struct RepoScaleNotices: View {
    @ObservedObject var model: AppModel

    /// Whether any notice applies — the caller mounts the stack only then.
    static func isShowing(_ model: AppModel) -> Bool { model.isRepoTruncated || model.callGraphOff }

    var body: some View {
        VStack(spacing: 6) {
            if model.isRepoTruncated { TruncatedRepoBanner(model: model) }
            if model.callGraphOff { CallGraphOffBanner(model: model) }
        }
        .padding(.top, model.mcpInfo == nil ? 56 : 96)   // clear the info banner when both are up
    }
}

/// The board is showing only part of the repo, with the action that lifts the cap.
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
        .scaleNoticeCapsule()
    }
}

/// The call graph is gated off (`AppModel.callGraphOff`): the board has no call arcs, and that absence must
/// not read as "nothing calls anything". Islands are still linked — by imports, which is what clustering
/// prefers at this scale anyway.
///
/// The action is the way back to a size where the graph IS built. It is deliberately not "open a subfolder":
/// the picker resolves any subfolder to its git toplevel, so that would reopen the same giant repo.
struct CallGraphOffBanner: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(.orange)
            Text("Call links off past \(model.callGraphFileLimit.formatted()) files · islands linked by imports")
                .font(.system(size: 11, design: .monospaced))
            Button("Limit to \(AppModel.defaultFileLimit.formatted()) files") { model.limitFiles() }
                .buttonStyle(.borderless)
                .font(.system(size: 11, weight: .semibold))
                .help("Reload with the default file cap, where the call graph is built.")
        }
        .scaleNoticeCapsule()
        .help(model.callGraphOffNote)
    }
}

private extension View {
    /// The shared look of a scale notice — one capsule style so stacked notices read as one family.
    func scaleNoticeCapsule() -> some View {
        padding(.horizontal, 12).padding(.vertical, 8)
            .background(.black.opacity(0.6), in: Capsule())
            .overlay(Capsule().strokeBorder(.orange.opacity(0.25)))
    }
}
