import Foundation

/// CodeWorld History — the commit-timeline ORCHESTRATION (right-panel tab), extracted from AppModel. It
/// loads the commit list, lists a commit's affected files + outlines the on-board ones, reconstructs the
/// board at a chosen commit (extract tree → AppModel.setRepo → analyze), and tears the extracted tree down.
///
/// It owns ONLY the throwaway `historyTempDir` (the extracted-commit checkout). Every piece of observable
/// state stays @Published ON AppModel — `commits` / `selectedCommit` / `commitAffectedFiles` /
/// `highlightedFiles` / `viewingCommit` are read by HistoryPanel and written via `model.…` inside the same
/// detached→MainActor.run hops as before, so the @Published notifications fire on AppModel unchanged. The
/// `loadGen` supersede counter, `analysisTask`, `setRepo`, and `contentRoot` all stay on AppModel (the
/// deferred analyze cluster); this controller reaches them through `model`. The detached closures capture
/// `model` STRONGLY (`[model]`), exactly mirroring the implicit strong `self`-capture of the original
/// AppModel methods. Plain `@MainActor final class` (NOT ObservableObject) — internal plumbing AppModel
/// owns via a `let` and delegates to.
@MainActor
final class HistoryController {
    /// Unowned back-reference (HistoryController's lifetime is nested in AppModel's — AppModel owns it via a
    /// `let` and is a singleton in production / outlives the awaited task in tests).
    private unowned let model: AppModel
    private var historyTempDir: URL?

    init(model: AppModel) { self.model = model }

    func loadCommits(root: String) {
        Task.detached(priority: .utility) { [model] in
            let cs = GitTimeline.commits(root: root)
            await MainActor.run { if model.repo?.root == root { model.commits = cs } }
        }
    }

    /// Select a commit: list its affected files + outline the ones on the board. Does NOT rebuild the scene.
    func selectCommit(_ commit: Commit) {
        model.selectedCommit = commit
        guard let root = model.repo?.root else { return }
        let boardFiles = Set(model.repo?.files.map { $0.path } ?? [])
        Task.detached(priority: .utility) { [model] in
            let affected = GitTimeline.affectedFiles(root: root, sha: commit.sha)
            await MainActor.run {
                guard model.selectedCommit == commit else { return }   // superseded by another click
                model.commitAffectedFiles = affected
                model.highlightedFiles = Set(affected).intersection(boardFiles)
            }
        }
    }

    func clearCommitSelection() {
        model.selectedCommit = nil; model.commitAffectedFiles = []; model.highlightedFiles = []
    }

    /// Reconstruct the board as the repo was at `commit` (extract the tree → analyze with the extracted
    /// contents). Pauses the watcher; `returnToLive` restores the working tree. Spinner via buildProgress.
    func viewRepoAtCommit(_ commit: Commit) {
        guard let root = model.repo?.root else { return }
        model.selectedCommit = commit; model.viewingCommit = commit
        model.stopWatching()
        model.buildProgress = AppModel.BuildProgress(phase: .reading)
        model.analysisTask?.cancel(); model.loadGen += 1; let gen = model.loadGen
        cleanupHistoryTemp()
        Task.detached(priority: .userInitiated) { [model] in
            guard let dir = GitTimeline.extractCommit(root: root, sha: commit.sha) else {
                await MainActor.run { if gen == model.loadGen { model.buildProgress = nil; model.viewingCommit = nil } }
                return
            }
            let files = RepoLoader.filesInDirectory(dir.path)
            await MainActor.run {
                guard gen == model.loadGen else { try? FileManager.default.removeItem(at: dir); return }
                self.historyTempDir = dir
                model.setRepo(RepoModel(root: root, files: files), contentRoot: dir.path, watch: false)
            }
        }
    }

    func returnToLive() {
        guard model.isTimeTravelling, let root = model.repo?.root else { clearCommitSelection(); return }
        model.load(root: root)   // same root → load() drops the time-travel state but keeps the commit highlight
    }

    func cleanupHistoryTemp() {
        if let d = historyTempDir { try? FileManager.default.removeItem(at: d); historyTempDir = nil }
    }
}
