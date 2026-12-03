import SwiftUI

/// The board's PERSISTENT scale notices, in the board's top column (`BoardTopHUD`). Each states something the board cannot
/// show by itself — what is missing is invisible — and each carries the action that changes it. A transient
/// `flashInfo` toast says it for four seconds and leaves no trace; on a half-million-file checkout these
/// facts have to stay on screen while the user is looking at the result.
struct RepoScaleNotices: View {
    @ObservedObject var model: AppModel

    /// Whether any notice applies — the caller mounts the stack only then.
    static func isShowing(_ model: AppModel) -> Bool {
        model.skeleton != nil || model.isRepoTruncated || model.callGraphOff
    }

    var body: some View {
        VStack(spacing: 6) {
            // A Tier 0 preview is on screen: the other notices describe the PREVIOUS repo (still loaded behind
            // it), so only the preview's own notice shows until the real board lands.
            if let sk = model.skeleton {
                SkeletonPreviewBanner(skeleton: sk)
            } else {
                if model.isRepoTruncated { TruncatedRepoBanner(model: model) }
                if model.callGraphOff { CallGraphOffBanner(model: model) }
            }
        }   // placed by the board's top column (BoardTopHUD) — no offset of its own to collide with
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

/// The whole-repo call graph is gated off (`AppModel.callGraphOff`): call arcs exist only inside islands the user
/// ENTERED (`AppModel.enterIsland`), and an island without them must not read as "nothing calls anything".
/// Islands are still linked to each other — by imports.
///
/// The action is the way back to a size where the graph IS built. It is deliberately not "open a subfolder":
/// the picker resolves any subfolder to its git toplevel, so that would reopen the same giant repo.
struct CallGraphOffBanner: View {
    @ObservedObject var model: AppModel

    /// Past the gate call links are per island: say so, and how many entered islands have theirs.
    private var caption: String {
        let open = model.islandCallEdges.count
        let base = "Call links per island past \(model.callGraphFileLimit.formatted()) files · "
        return open == 0 ? base + "open an island to see its calls"
                         : base + "calls shown in \(open) open island\(open == 1 ? "" : "s")"
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(.orange)
            Text(caption).font(.system(size: 11, design: .monospaced))
            Button("Limit to \(AppModel.defaultFileLimit.formatted()) files") { model.limitFiles() }
                .buttonStyle(.borderless)
                .font(.system(size: 11, weight: .semibold))
                .help("Reload with the default file cap, where the call graph is built.")
        }
        .scaleNoticeCapsule()
        .help(model.callGraphOffNote)
    }
}

/// The board is a Tier 0 preview (`RepoSkeleton`): islands from git's index, sized by bytes, while the full load
/// reads the files. Says what it is, so slabs without files or links read as "not yet", not as the result.
struct SkeletonPreviewBanner: View {
    let skeleton: RepoSkeleton

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.dashed").foregroundStyle(.orange)
            Text("Preview from git's index · \(skeleton.partition.bases.count) islands, \(skeleton.fileCount.formatted()) files · reading…")
                .font(.system(size: 11, design: .monospaced))
        }
        .scaleNoticeCapsule()
        .help("The island map is drawn from git's index before any file is read, sized by each island's share of the repo's bytes. Files, links and line counts arrive when the load finishes.")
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
