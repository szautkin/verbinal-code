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
}
