import Foundation

// N1: turn a local git repo into a RepoModel by shelling to `git` (no dependency,
// no API, no tokens — native's first superpower). Lists tracked + untracked-non-ignored
// files so the board reflects the working tree, not just what's committed.
enum RepoLoader {

    /// Resolve a repo root from `--repo <path>`, `VERBINAL_REPO`, then the cwd.
    /// Returns nil if none is a git repo (caller may then prompt for a folder).
    static func resolveRepoRoot() -> String? {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--repo"), i + 1 < args.count,
           let top = gitToplevel(of: args[i + 1]) {
            return top
        }
        if let env = ProcessInfo.processInfo.environment["VERBINAL_REPO"], !env.isEmpty,
           let top = gitToplevel(of: env) {
            return top
        }
        return gitToplevel(of: FileManager.default.currentDirectoryPath)
    }

    static func gitToplevel(of path: String) -> String? {
        guard let raw = runGit(["-C", path, "rev-parse", "--show-toplevel"]) else { return nil }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// The repo's working-tree files (tracked + untracked-non-ignored) with size + LOC — the git-aware
    /// membership oracle. Reused by both the initial `load` and the incremental watcher diff, so the
    /// board's file set always matches exactly what git would report. Empty if `git` fails / the tree is
    /// empty (callers treat empty as "no repo").
    static func trackedFiles(root: String, maxFiles: Int = 6000) -> [FileEntry] {
        guard let listing = runGit(["-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"]) else {
            return []
        }
        var seen = Set<String>()   // -z → NUL-delimited, never octal-quoted (non-ASCII names survive)
        let rels = listing.split(separator: "\0", omittingEmptySubsequences: true).map(String.init).filter { seen.insert($0).inserted }

        var files: [FileEntry] = []
        files.reserveCapacity(min(rels.count, maxFiles))
        for rel in rels.prefix(maxFiles) {
            if let fe = statFile(root: root, path: rel) { files.append(fe) }
        }
        return files
    }

    /// Just the working-tree path set (git ls-files), WITHOUT statting/reading each file — the cheap
    /// membership oracle for the incremental watcher diff.
    static func trackedPaths(root: String, maxFiles: Int = 6000) -> [String] {
        guard let listing = runGit(["-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"]) else { return [] }
        var seen = Set<String>()
        return Array(listing.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
            .filter { seen.insert($0).inserted }.prefix(maxFiles))
    }

    /// Stat one repo-relative file → size + LOC, or nil if unreadable (e.g. deleted).
    static func statFile(root: String, path: String) -> FileEntry? {
        let full = root + "/" + path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: full),
              let size = (attrs[.size] as? NSNumber)?.intValue else { return nil }
        var loc = 0
        if size < 2_000_000, let content = try? String(contentsOfFile: full, encoding: .utf8) {
            loc = content.utf8.lazy.filter { $0 == 0x0A }.count
        }
        return FileEntry(path: path, loc: loc, bytes: size)
    }

    /// Files in a plain directory (not a git repo) — used to load a commit's tree extracted by
    /// `GitTimeline.extractCommit`. Same size+LOC stat as `trackedFiles`, via a FileManager walk.
    static func filesInDirectory(_ dir: String, maxFiles: Int = 6000) -> [FileEntry] {
        let fm = FileManager.default
        let base = dir.hasSuffix("/") ? dir : dir + "/"
        guard let en = fm.enumerator(at: URL(fileURLWithPath: dir),
                                     includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return [] }
        var files: [FileEntry] = []
        for case let url as URL in en {
            if files.count >= maxFiles { break }
            guard let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true, let size = vals.fileSize else { continue }
            let rel = url.path.hasPrefix(base) ? String(url.path.dropFirst(base.count)) : url.lastPathComponent
            var loc = 0
            if size < 2_000_000, let content = try? String(contentsOf: url, encoding: .utf8) {
                loc = content.utf8.lazy.filter { $0 == 0x0A }.count
            }
            files.append(FileEntry(path: rel, loc: loc, bytes: size))
        }
        return files
    }

    static func load(root: String, maxFiles: Int = 6000) -> RepoModel? {
        let files = trackedFiles(root: root, maxFiles: maxFiles)
        if files.isEmpty { return nil }
        #if DEBUG
        FileHandle.standardError.write(Data("[verbinal] repo=\(root) files=\(files.count)\n".utf8))
        #endif
        return RepoModel(root: root, files: files)
    }

    private static func runGit(_ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice   // discard, never a live unread Pipe (deadlock guard)
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)   // lossy: one bad byte must not drop the listing
    }
}
