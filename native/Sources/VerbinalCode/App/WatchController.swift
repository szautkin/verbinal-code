import Foundation

/// The live-repo-watcher MECHANISM (FSEvents + debounce), extracted from AppModel. It owns the
/// `RepoWatcher`, the dedicated watch `DispatchQueue`, and the `ChangeBatcher` wiring; it does NOT own the
/// persisted `watchEnabled` toggle (that stays an `@Persisted` on AppModel, because `@Persisted` is
/// hard-bound to AppModel) nor the apply pipeline (`applyRepoChanges` stays on AppModel — a tested entry
/// point in the deferred analyze cluster). Each flushed batch hops to the main actor and calls back into
/// AppModel's `applyRepoChanges`, so every @Published / sceneVersion write still happens on AppModel exactly
/// as before. Plain `@MainActor final class` (NOT ObservableObject) — AppModel remains the sole observed
/// object; this is internal plumbing AppModel owns via a `let` and delegates to.
@MainActor
final class WatchController {
    /// Weak back-reference, used only for the main-actor apply hop (avoids a retain cycle: AppModel owns this).
    private weak var model: AppModel?
    private var repoWatcher: RepoWatcher?
    private let watchQueue = DispatchQueue(label: "com.codebg.verbinal.watch")
    private let makeWatcher: AppModel.WatcherFactory
    /// Whether `start` opens a real FSEvents stream (was AppModel.liveWatcher; false under tests).
    private let liveWatcher: Bool

    init(model: AppModel, makeWatcher: @escaping AppModel.WatcherFactory, liveWatcher: Bool) {
        self.model = model
        self.makeWatcher = makeWatcher
        self.liveWatcher = liveWatcher
    }

    var isRunning: Bool { repoWatcher?.isRunning ?? false }

    /// (Re)start the FSEvents watcher for the current repo. A `ChangeBatcher` debounces raw events on
    /// `watchQueue`; each flushed batch hops to the main actor and applies incrementally via AppModel.
    func start(root: String?, watchEnabled: Bool) {
        guard watchEnabled, let root else { return }
        // Never run a live FSEvents stream under tests — the build churn in .build/ would trigger
        // constant spurious activity. Tests drive `applyRepoChanges` directly instead (liveWatcher = false).
        guard liveWatcher else { return }
        stop()
        let q = watchQueue
        let batcher = ChangeBatcher(
            root: root,
            now: { ProcessInfo.processInfo.systemUptime },
            schedule: { delay, work in q.asyncAfter(deadline: .now() + delay, execute: work) },
            onBatch: { [weak model] batch in
                Task { @MainActor in
                    // A batch from THIS watcher's repo must not apply after a switch to a different
                    // repo (it would supersede the new load and strand its progress bar).
                    guard model?.repo?.root == root else { return }
                    model?.applyRepoChanges(batch.paths, structural: batch.structural)
                }
            })
        let watcher = makeWatcher()
        // bookmark: nil — AppModel already holds the repo's security scope process-wide (see holdRepoScope),
        // so FSEvents can reach the folder without the watcher taking a second, separate scope hold.
        let ok = watcher.start(root: root, bookmark: nil) { paths in
            q.async { batcher.ingest(paths) }
        }
        if ok { repoWatcher = watcher }
    }

    func stop() { repoWatcher?.stop(); repoWatcher = nil }
}
