import Foundation

/// The last commit that touched a file, as surfaced on hover.
struct CommitInfo: Sendable {
    let shortSHA: String
    let author: String
    let date: String      // YYYY-MM-DD
    let subject: String
}

/// Async, cached lookup of a file's last git commit by shelling to `git`.
///
/// Hover fires this often, so results (including known-misses) are cached and
/// the work happens off the main thread. Being an `actor` guarantees the latter:
/// the synchronous `Process` call below never runs on the main actor.
actor GitMeta {
    static let shared = GitMeta()
    private init() {}

    /// The `git` seam — injectable/stubbable like GitTimeline/RepoLoader. Production runs the real binary.
    static var git: GitRunning = SystemGitRunner.shared

    /// Cache keyed by root + path. The optional value distinguishes a cached
    /// `nil` (we ran git and found nothing) from an absent entry (never looked).
    private var cache: [String: CommitInfo?] = [:]

    /// The last commit touching `path` (repo-relative) within the repo at `root`,
    /// or `nil` if there is none / git failed. Cached after the first lookup.
    func lastCommit(root: String, path: String) async -> CommitInfo? {
        let key = "\(root)\(GitParse.unitSeparator)\(path)"
        if let cached = cache[key] {
            // Hit — return as-is, even when it's a cached nil, to avoid re-running git.
            return cached
        }
        let info = Self.runLastCommit(root: root, path: path)
        cache[key] = info
        return info
    }

    /// Drop cached last-commit info for a repo — the whole cache is per-session and never expired, so
    /// a commit/checkout/amend during the session showed STALE hover info forever. Called from the
    /// watcher's structural/.git-change path and on repo switch.
    func invalidate(root: String? = nil) {
        if let root { cache = cache.filter { !$0.key.hasPrefix("\(root)\(GitParse.unitSeparator)") } }
        else { cache.removeAll() }
    }

    /// Shell out to `git log -1` and parse the single result line. Returns nil on
    /// any failure (git missing, non-zero exit, empty/short output).
    /// %x1f emits the 0x1F field separator; --date=short gives YYYY-MM-DD.
    private static func runLastCommit(root: String, path: String) -> CommitInfo? {
        let out = Self.git.run([
            "-C", root, "log", "-1", "--format=%h%x1f%an%x1f%ad%x1f%s", "--date=short", "--", path,
        ])
        return out.flatMap(GitParse.lastCommit)
    }
}
