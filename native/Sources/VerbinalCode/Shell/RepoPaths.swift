import Foundation

/// THE repo path boundary — every read or write that takes a repo-relative path from outside
/// (MCP arguments, prompt fields, plans built from them) resolves it here. Rejecting absolute
/// paths and `..` components, then re-checking the symlink-resolved result against the root,
/// is what keeps a prompt-injected agent (or a typo) from reaching outside the repository.
/// (Formerly AppActions.confinedURL; hoisted so AppModel's refactor writers share the same wall.)
enum RepoPaths {
    static func confined(root: String, path: String) -> URL? {
        if path.hasPrefix("/") || path.split(separator: "/").contains("..") { return nil }
        let rootURL = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
        let target = rootURL.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
        let rootSlash = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        return (target.path == rootURL.path || target.path.hasPrefix(rootSlash)) ? target : nil
    }

    enum WriteError: LocalizedError {
        case escapes(String)
        var errorDescription: String? {
            switch self { case .escapes(let p): return "path escapes the repository: \(p)" }
        }
    }

    /// Writes `data` to the repo-relative `path`, atomically, creating any missing folders on the way: a new file
    /// under a new folder is one change, never "the folder doesn't exist". The path is confined first, so nothing is
    /// created outside the repository. Every writer that takes an outside path (MCP `apply_edit`, refactor writes)
    /// writes through here.
    @discardableResult
    static func write(_ data: Data, to path: String, root: String) throws -> URL {
        guard let url = confined(root: root, path: path) else { throw WriteError.escapes(path) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return url
    }
}
