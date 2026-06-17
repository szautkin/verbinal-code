import Foundation

/// Persists a security-scoped bookmark for an opened repo folder so the live `RepoWatcher` can hold
/// access to it (and re-acquire it on later launches) in the sandboxed App Store build. Mirrors the
/// config-folder bookmark in `MCPIntegrationService`: a `.withSecurityScope` bookmark, falling back to a
/// plain one in the non-sandboxed dev build (where `startAccessing…` is a harmless no-op anyway).
///
/// Keyed by the repo root, so once a folder is picked the grant survives across launches that
/// auto-resolve the same `lastRepo`.
enum RepoAccess {
    static func bookmarkKey(_ root: String) -> String { "VerbinalRepoBookmark:" + root }

    /// Store a bookmark for the user-granted `url` under `root`'s key. Best effort — silently does
    /// nothing if a bookmark can't be made (the watcher then just relies on ambient dev-build access).
    static func rememberBookmark(for url: URL, root: String) {
        let data = (try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? (try? url.bookmarkData(includingResourceValuesForKeys: nil, relativeTo: nil))
        if let data { UserDefaults.standard.set(data, forKey: bookmarkKey(root)) }
    }

    static func bookmark(for root: String) -> Data? {
        UserDefaults.standard.data(forKey: bookmarkKey(root))
    }
}
