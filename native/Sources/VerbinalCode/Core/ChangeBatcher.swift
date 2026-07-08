import Foundation

/// Coalesces raw filesystem change paths into debounced, filtered batches so a burst of events — one
/// editor save, or a 500-file `git checkout` — collapses into ONE scene rebuild instead of hundreds.
/// This is the first line of "don't overload the machine": work is proportional to *quiet periods*, not
/// raw event count.
///
/// Pure timing logic with an injected clock (`now`) + `schedule` so tests drive a fake clock — no real
/// sleeps, fully deterministic. The classification helpers are static + pure.
///
/// Threading: `ingest` and the scheduled flushes must run on ONE serial context — in the app that's the
/// watcher's FSEvents queue (the same queue `schedule` dispatches onto), so all mutable state is touched
/// single-threaded. Constructed on the main actor (lets only), then handed to that queue; hence the
/// `@unchecked Sendable` promise.
final class ChangeBatcher: @unchecked Sendable {
    /// A debounced set of changed repo-relative paths, plus whether anything *structural* changed
    /// (branch switch / ignore-rule edit) — which the caller turns into a full reload rather than a
    /// per-file patch.
    struct Batch: Equatable { let paths: Set<String>; let structural: Bool }
    enum Kind: Equatable { case ignore, structural, relevant }

    private let root: String
    private let resolvedRoot: String   // FSEvents delivers PHYSICAL paths (/private/var); a symlinked root
                                        // (/var/…) prefix-dropped every event — accept either form.
    private let quietWindow: TimeInterval   // flush this long after the LAST relevant event…
    private let maxWait: TimeInterval       // …but never hold a pending batch longer than this
    private let now: () -> TimeInterval
    private let schedule: (TimeInterval, @escaping @Sendable () -> Void) -> Void
    private let onBatch: (Batch) -> Void

    private var pending: Set<String> = []
    private var structural = false
    private var firstEventAt: TimeInterval?
    private var generation = 0   // bumped on every event so stale scheduled flushes no-op

    /// `quietWindow` must exceed the watcher's own FSEvents latency so consecutive FSEvents callbacks
    /// during one long operation keep re-arming and coalesce into a single batch (see `RepoWatcher`).
    init(root: String, quietWindow: TimeInterval = 0.4, maxWait: TimeInterval = 2.5,
         now: @escaping () -> TimeInterval,
         schedule: @escaping (TimeInterval, @escaping @Sendable () -> Void) -> Void,
         onBatch: @escaping (Batch) -> Void) {
        let r = root.hasSuffix("/") ? String(root.dropLast()) : root
        self.root = r
        let resolved = URL(fileURLWithPath: r).resolvingSymlinksInPath().path
        self.resolvedRoot = resolved.hasSuffix("/") ? String(resolved.dropLast()) : resolved
        self.quietWindow = quietWindow
        self.maxWait = maxWait
        self.now = now
        self.schedule = schedule
        self.onBatch = onBatch
    }

    /// Feed raw absolute paths from the watcher. Irrelevant ones (`.git` internals, editor junk, paths
    /// outside the root) are dropped; relevant ones extend the debounce. Returns immediately — `onBatch`
    /// fires later via the scheduler.
    func ingest(_ absolutePaths: [String]) {
        var changed = false
        for abs in absolutePaths {
            guard let rel = Self.relativePath(abs, root: root) ?? Self.relativePath(abs, root: resolvedRoot) else { continue }
            switch Self.classify(rel) {
            case .ignore:     continue
            case .structural: structural = true; changed = true
            case .relevant:   pending.insert(rel); changed = true
            }
        }
        guard changed else { return }
        if firstEventAt == nil { firstEventAt = now() }
        arm()
    }

    private func arm() {
        generation += 1
        let gen = generation
        // Flush at the sooner of: the quiet window from now, or the max-wait cap measured from the first
        // event of this batch (so a continuous stream still flushes periodically instead of never).
        let sinceFirst = firstEventAt.map { now() - $0 } ?? 0
        let delay = min(quietWindow, max(0, maxWait - sinceFirst))
        schedule(delay) { [weak self] in self?.fire(gen) }
    }

    private func fire(_ gen: Int) {
        guard gen == generation else { return }            // a newer event re-armed → it will flush
        guard !pending.isEmpty || structural else { return }
        let batch = Batch(paths: pending, structural: structural)
        pending = []; structural = false; firstEventAt = nil
        onBatch(batch)
    }

    // MARK: - Pure classification (unit-tested)

    /// Decide what a repo-relative path means. Structural git signals (branch switch / ignore edits) are
    /// surfaced so the caller can do a full reload; `.git` internals and editor/OS junk are dropped so
    /// the watcher never fires on them.
    static func classify(_ rel: String) -> Kind {
        if rel == ".git/HEAD" || rel == ".gitignore" || rel.hasSuffix("/.gitignore") { return .structural }
        if rel == ".git" || rel.hasPrefix(".git/") { return .ignore }   // objects, index, logs, locks…
        let name = rel.split(separator: "/").last.map(String.init) ?? rel
        if name == ".DS_Store" || name.hasSuffix(".swp") || name.hasSuffix("~")
            || name.hasSuffix(".tmp") || name.hasPrefix(".#") { return .ignore }   // vim/emacs/OS junk
        return .relevant
    }

    /// Make `abs` repo-relative, or nil if it isn't strictly inside `root` (the root itself is nil).
    static func relativePath(_ abs: String, root: String) -> String? {
        if abs == root { return nil }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard abs.hasPrefix(prefix) else { return nil }
        return String(abs.dropFirst(prefix.count))
    }
}
