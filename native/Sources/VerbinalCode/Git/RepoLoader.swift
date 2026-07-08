import Foundation

// N1: turn a local folder into a RepoModel. Git first (tracked + untracked-non-ignored — the exact
// working-tree semantics), falling back to a junk-skipping FILESYSTEM WALK when git can't answer:
// a clean Mac App Store machine has no Command Line Tools, and "go install Xcode's CLT" is not an
// acceptable first-run for a consumer app. In walk mode the board works fully; only git-backed
// features (history timeline, commit info, change tracking granularity) degrade — and say so.
enum RepoLoader {
    /// Settable for injection in tests; production-identical to the real shell-out.
    static var git: GitRunning = SystemGitRunner.shared

    /// What a load actually produced — the caller surfaces walk-mode, truncation, and unreadable
    /// subtrees to the user instead of silently pretending everything is a complete git repo.
    struct LoadOutcome {
        let model: RepoModel
        let viaWalk: Bool          // git couldn't list (no CLT / not a repo) — filesystem walk used
        let truncated: Bool        // the folder has MORE than maxFiles; the board shows the first slice
        var unreadableDirs: Int = 0   // permission-denied subtrees the walk could not enter
    }

    /// Resolve a repo root from `--repo <path>`, `VERBINAL_REPO`, then the cwd.
    /// Explicit paths (flag/env) fall back to the literal directory when git can't resolve a
    /// toplevel (walk mode); the cwd is only used when it IS a git repo (a Finder launch has cwd=/).
    static func resolveRepoRoot() -> String? {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--repo"), i + 1 < args.count,
           let root = gitToplevel(of: args[i + 1]) ?? existingDirectory(args[i + 1]) {
            return root
        }
        if let env = ProcessInfo.processInfo.environment["VERBINAL_REPO"], !env.isEmpty,
           let root = gitToplevel(of: env) ?? existingDirectory(env) {
            return root
        }
        return gitToplevel(of: FileManager.default.currentDirectoryPath)
    }

    private static func existingDirectory(_ path: String) -> String? {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
            ? URL(fileURLWithPath: path).standardizedFileURL.path : nil
    }

    /// Keeps the lexicographically-SMALLEST `cap` strings seen, in sorted order, in O(cap) memory —
    /// so the truncation slice is deterministic across relaunches REGARDLESS of enumeration order
    /// (a plain hardCap-then-sort cut its pool in filesystem-hash order past the cap). `truncated`
    /// reports whether anything was dropped.
    struct BoundedSmallest {
        let cap: Int
        private(set) var items: [String] = []
        private(set) var truncated = false
        mutating func offer(_ s: String) {
            if items.count < cap {
                items.insert(s, at: insertIndex(s)); return
            }
            truncated = true
            guard let last = items.last, s < last else { return }
            items.removeLast()
            items.insert(s, at: insertIndex(s))
        }
        private func insertIndex(_ s: String) -> Int {
            var lo = 0, hi = items.count
            while lo < hi { let m = (lo + hi) / 2; if items[m] < s { lo = m + 1 } else { hi = m } }
            return lo
        }
    }

    static func gitToplevel(of path: String) -> String? {
        guard let raw = git.run(["-C", path, "rev-parse", "--show-toplevel"]) else { return nil }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// Directory names the WALK fallback never descends into — dependency/build/output junk that
    /// git's --exclude-standard would normally hide. Dot-directories are skipped wholesale.
    /// Deliberately NOT listed (review catch): `bin`, `vendor`, `out`, `obj` — commonly TRACKED
    /// source (Rails bin/, Go vendor/); wrongly hiding real code is worse than showing some junk.
    static let walkSkipDirs: Set<String> = [
        "node_modules", "__pycache__", "Pods", "DerivedData", "build", "dist",
        "target", "coverage", "venv",
    ]

    /// The one git listing invocation — tracked + untracked-non-ignored, NUL-delimited (never
    /// octal-quoted). Copy-pasted in three places before.
    static func lsFilesArgs(root: String) -> [String] {
        ["-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"]
    }

    /// The repo's git-tracked working-tree files with size + LOC. NOTE: production loads go through
    /// `loadOutcome`/`workingPaths` (which add the walk fallback); this git-only variant is retained
    /// for the watcher-integration tests. Empty if git fails / the tree is empty.
    static func trackedFiles(root: String, maxFiles: Int = 6000) -> [FileEntry] {
        guard let listing = git.run(lsFilesArgs(root: root)) else {
            return []
        }
        let rels = GitParse.nulPaths(listing)   // -z → NUL-delimited, never octal-quoted; dedup preserves order

        var files: [FileEntry] = []
        files.reserveCapacity(min(rels.count, maxFiles))
        for rel in rels.prefix(maxFiles) {
            if let fe = statFile(root: root, path: rel) { files.append(fe) }
        }
        return files
    }

    /// The current file set for the watcher/loader, git-first with the walk fallback — the ONE
    /// membership choke point, so live loads, incremental diffs, and git-less mode can't disagree.
    /// The empty-git-repo rule MIRRORS loadOutcome exactly: when git ANSWERS with an empty listing
    /// for a real repo (all-ignored / fresh init), the walk must not resurrect the ignored files
    /// the loader refused to show (a `.gitignore` edit used to flip the watcher into walk mode).
    static func workingPaths(root: String, maxFiles: Int = 6000) -> [String] {
        if let listing = git.run(lsFilesArgs(root: root)) {
            let rels = GitParse.nulPaths(listing)
            if !rels.isEmpty { return Array(rels.prefix(maxFiles)) }
            if FileManager.default.fileExists(atPath: root + "/.git") { return [] }
        }
        return walk(root: root, maxFiles: maxFiles).paths
    }

    /// Legacy name — the watcher's cheap membership oracle (now walk-capable).
    static func trackedPaths(root: String, maxFiles: Int = 6000) -> [String] {
        workingPaths(root: root, maxFiles: maxFiles)
    }

    /// The junk-skipping filesystem walk: every regular non-hidden file below `root`, skipping
    /// dot-directories and `walkSkipDirs` at ANY depth. The truncation slice is the
    /// LEXICOGRAPHICALLY-FIRST maxFiles — collected in full, then sorted, then cut. Cutting in
    /// enumerator order picked a filesystem-hash-order subset (review catch: creating unrelated
    /// files silently SWAPPED which files the board showed, and the watcher flapped membership on
    /// every tick). Permission-denied subtrees are counted, not swallowed.
    static func walk(root: String, maxFiles: Int = 6000) -> (paths: [String], truncated: Bool, unreadableDirs: Int) {
        let fm = FileManager.default
        // The enumerator hands back PHYSICAL paths (/private/var/…) even when root came in through a
        // symlink (/var/… — every macOS temp dir does this): relativize against the resolved root.
        let resolvedRoot = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        let base = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        var unreadable = 0
        guard let en = fm.enumerator(at: URL(fileURLWithPath: root),
                                     includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                                     options: [.skipsHiddenFiles],
                                     errorHandler: { _, _ in unreadable += 1; return true }) else {
            return ([], false, 0)
        }
        var smallest = BoundedSmallest(cap: maxFiles)   // deterministic smallest-N in O(maxFiles) memory
        for case let url as URL in en {
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if vals?.isDirectory == true {
                if walkSkipDirs.contains(url.lastPathComponent) { en.skipDescendants() }
                continue
            }
            guard vals?.isRegularFile == true else { continue }
            let physical = url.resolvingSymlinksInPath().path
            smallest.offer(physical.hasPrefix(base) ? String(physical.dropFirst(base.count)) : url.lastPathComponent)
        }
        return (smallest.items, smallest.truncated, unreadable)
    }

    /// Stat one repo-relative file → size + LOC, or nil if unreadable (e.g. deleted).
    static func statFile(root: String, path: String) -> FileEntry? {
        let full = root + "/" + path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: full),
              let size = (attrs[.size] as? NSNumber)?.intValue else { return nil }
        var loc = 0
        // Dataless iCloud files (evicted, ☁️ in Finder) must not be force-downloaded just to count
        // lines — on a 6000-file evicted repo that turns "open folder" into a full-repo download.
        // They join the board with loc 0; content fills in lazily once the file is materialized.
        let url = URL(fileURLWithPath: full)
        let isDataless = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))
            .flatMap(\.ubiquitousItemDownloadingStatus).map { $0 != .current } ?? false
        if size < 2_000_000, !isDataless, let content = try? String(contentsOfFile: full, encoding: .utf8) {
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
        // Deterministic smallest-N (matches walk()): an enumerator-order cut picked a hash-order subset.
        var smallest = BoundedSmallest(cap: maxFiles)
        for case let url as URL in en {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            smallest.offer(url.path.hasPrefix(base) ? String(url.path.dropFirst(base.count)) : url.lastPathComponent)
        }
        return smallest.items.compactMap { statFile(root: dir, path: $0) }   // statFile reuse (one LOC/dataless impl)
    }

    static func load(root: String, maxFiles: Int = 6000) -> RepoModel? {
        loadOutcome(root: root, maxFiles: maxFiles)?.model
    }

    /// The full-fidelity load: git listing when available, the walk otherwise, with walk-mode and
    /// truncation REPORTED so the UI can tell the user instead of quietly showing a partial world.
    static func loadOutcome(root: String, maxFiles: Int = 6000) -> LoadOutcome? {
        if let listing = git.run(lsFilesArgs(root: root)) {
            let rels = GitParse.nulPaths(listing)
            if !rels.isEmpty {
                let files = rels.prefix(maxFiles).compactMap { statFile(root: root, path: $0) }
                guard !files.isEmpty else { return nil }
                return LoadOutcome(model: RepoModel(root: root, files: files),
                                   viaWalk: false, truncated: rels.count > maxFiles)
            }
            // git ANSWERED but listed nothing: a fresh `git init` / all-ignored repo. Report that
            // truthfully (the caller's "nothing to show yet" alert) rather than walking around git —
            // a walk here would show exactly the files the user chose to ignore.
            if FileManager.default.fileExists(atPath: root + "/.git") { return nil }
        }
        // No git (clean Mac) or not a repo → the folder itself is the world.
        let walked = walk(root: root, maxFiles: maxFiles)
        let files = walked.paths.compactMap { statFile(root: root, path: $0) }
        guard !files.isEmpty else { return nil }
        #if DEBUG
        FileHandle.standardError.write(Data("[verbinal] walk-mode root=\(root) files=\(files.count)\n".utf8))
        #endif
        return LoadOutcome(model: RepoModel(root: root, files: files),
                           viaWalk: true, truncated: walked.truncated,
                           unreadableDirs: walked.unreadableDirs)
    }
}
