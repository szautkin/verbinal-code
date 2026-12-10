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
        var totalFiles: Int = 0       // files the repo ACTUALLY has — so a truncated load can name the real size
        /// A big repo was listed from git's index alone: its untracked files are still to be found (`untrackedPaths`),
        /// after the board is up, instead of before it.
        var untrackedPending = false
    }

    /// Past this many indexed files the untracked scan waits until after the open: `--others --exclude-standard`
    /// walks the whole working tree (3.3 s of Chromium's 3.4 s listing), the index lists in 0.08 s (plan C1).
    static let deferUntrackedAbove = 20_000

    /// The index's paths, NUL-delimited — no working-tree walk. nil when git can't answer.
    static func indexedPaths(root: String) -> [String]? {
        git.run(["-C", root, "ls-files", "-z", "--cached"]).map(GitParse.nulPaths)
    }

    /// The untracked, not-ignored files — the working-tree walk the index listing leaves for later.
    static func untrackedPaths(root: String) -> [String]? {
        git.run(["-C", root, "ls-files", "-z", "--others", "--exclude-standard"]).map(GitParse.nulPaths)
    }

    /// Of `paths` (a watcher batch — a few), the ones git ignores: only they are tested, nothing is walked. git exits
    /// non-zero when none is ignored — that is "none".
    static func ignoredPaths(root: String, _ paths: [String]) -> Set<String> {
        // `-z` needs `--stdin` (the runner has none): one path per line, unquoted.
        guard !paths.isEmpty, let out = git.run(["-c", "core.quotePath=off", "-C", root, "check-ignore", "--"] + paths) else { return [] }
        return Set(out.split(separator: "\n").map(String.init))
    }

    /// The watcher's file set for a big repo (past `deferUntrackedAbove`), without walking the tree: the index, the
    /// untracked files already on the board that are still there, and the changed paths that exist and aren't ignored.
    /// nil when the index can't be read or the repo is small (the full listing is cheap there — `workingPaths`).
    static func watcherPaths(root: String, maxFiles: Int, known: [String], changed: Set<String>,
                             deferAbove: Int = deferUntrackedAbove) -> [String]? {
        guard let indexed = indexedPaths(root: root), indexed.count > deferAbove else { return nil }
        let inIndex = Set(indexed)
        func exists(_ p: String) -> Bool { var st = Darwin.stat(); return lstat(root + "/" + p, &st) == 0 }
        let untrackedKnown = known.filter { !inIndex.contains($0) && exists($0) }
        let knownSet = Set(known)
        let fresh = changed.filter { !inIndex.contains($0) && !knownSet.contains($0) && exists($0) }.sorted()
        let ignored = ignoredPaths(root: root, fresh)
        return Array((indexed + untrackedKnown + fresh.filter { !ignored.contains($0) }).prefix(maxFiles))
    }

    /// `maxFiles` value meaning "no cap — load the whole repo". The walk switches to a sort-once strategy
    /// for it (see `walk`), and the UI's "Show all N files" action passes it.
    static let noFileLimit = Int.max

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

    /// Tier 0: the repo's TRACKED files with their index-recorded sizes, from git's index alone — no working-tree
    /// walk (the `--others` untracked scan is 3.6 s of the 4.4 s Chromium listing) and no file reads. nil when
    /// this is not a git repo, git fails, or the index output is not in the expected shape. It is a PREVIEW of
    /// the load, not a substitute: untracked files and current sizes arrive with the full `loadOutcome`.
    static func indexEntries(root: String) -> [(path: String, size: Int)]? {
        guard let raw = git.run(["-C", root, "ls-files", "-z", "--debug"]), !raw.isEmpty else { return nil }
        return GitParse.indexEntries(raw)
    }

    /// Legacy name — the watcher's cheap membership oracle (now walk-capable). `maxFiles` has NO default on
    /// purpose: it must be the cap the board was loaded with (`AppModel.effectiveFileLimit`), and a silent
    /// 6000 default is exactly how "Show all" got undone by the next save.
    static func trackedPaths(root: String, maxFiles: Int) -> [String] {
        workingPaths(root: root, maxFiles: maxFiles)
    }

    /// The junk-skipping filesystem walk: every regular non-hidden file below `root`, skipping
    /// dot-directories and `walkSkipDirs` at ANY depth. The truncation slice is the
    /// LEXICOGRAPHICALLY-FIRST maxFiles — collected in full, then sorted, then cut. Cutting in
    /// enumerator order picked a filesystem-hash-order subset (review catch: creating unrelated
    /// files silently SWAPPED which files the board showed, and the watcher flapped membership on
    /// every tick). Permission-denied subtrees are counted, not swallowed.
    static func walk(root: String, maxFiles: Int = 6000) -> (paths: [String], truncated: Bool, unreadableDirs: Int, total: Int) {
        let fm = FileManager.default
        // The enumerator hands back PHYSICAL paths (/private/var/…) even when root came in through a
        // symlink (/var/… — every macOS temp dir does this): relativize against the resolved root.
        // `realpath(3)`, not `URL.resolvingSymlinksInPath()`: Foundation deliberately STRIPS a leading `/private`
        // (temp dirs stay `/var/…`), while the enumerator reports `/private/var/…` — the prefix would never match.
        let resolvedRoot: String = realpath(root, nil).map { p in defer { free(p) }; return String(cString: p) }
            ?? URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        let base = resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/"
        var unreadable = 0
        // Enumerate FROM the resolved root, so every URL already carries the physical prefix — no per-file
        // `resolvingSymlinksInPath()` (a syscall per path component per file). Same set: the enumerator never
        // descends a symlinked dir, and a symlinked file is not `isRegularFile`, so both are skipped either way.
        guard let en = fm.enumerator(at: URL(fileURLWithPath: resolvedRoot, isDirectory: true),
                                     includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                                     options: [.skipsHiddenFiles],
                                     errorHandler: { _, _ in unreadable += 1; return true }) else {
            return ([], false, 0, 0)
        }
        // UNLIMITED collects into a flat array and sorts once (O(n log n)). `BoundedSmallest` keeps its
        // sorted window by INSERTING into an array — O(n) per file — which is the right trade at cap 6000
        // but becomes O(n²) with no cap: a half-million-file folder would never finish.
        let unlimited = maxFiles == noFileLimit
        var smallest = BoundedSmallest(cap: unlimited ? 0 : maxFiles)
        var all: [String] = []
        var total = 0   // files SEEN, not kept — a truncated load still has to name the folder's real size
        if unlimited { all.reserveCapacity(1 << 16) }
        for case let url as URL in en {
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if vals?.isDirectory == true {
                if walkSkipDirs.contains(url.lastPathComponent) { en.skipDescendants() }
                continue
            }
            guard vals?.isRegularFile == true else { continue }
            let direct = url.path
            let physical = direct.hasPrefix(base) ? direct : url.resolvingSymlinksInPath().path   // safety net only
            let rel = physical.hasPrefix(base) ? String(physical.dropFirst(base.count)) : url.lastPathComponent
            total += 1
            if total & 0x3FF == 0, Task.isCancelled { break }   // a superseded load stops walking (git-less, huge folder)
            if unlimited { all.append(rel) } else { smallest.offer(rel) }
        }
        if unlimited { return (all.sorted(), false, unreadable, total) }
        return (smallest.items, smallest.truncated, unreadable, total)
    }

    /// Stat one repo-relative file → size + LOC, or nil if unreadable (e.g. deleted).
    /// Size + LOC for one repo-relative file, or nil if it can't be statted (e.g. deleted mid-load).
    ///
    /// ONE `lstat` supplies both facts this needs. It replaces two Foundation calls that ran for every file
    /// in the repo — `attributesOfItem` (which builds a ~15-key NSDictionary to hand back a single Int) and a
    /// `.ubiquitousItemDownloadingStatusKey` resource query — and it is a faithful swap, not just a faster
    /// one: `attributesOfItem` is itself lstat-shaped (it reports the link, not its target), and `SF_DATALESS`
    /// is the kernel's own dataless flag, so it covers evicted iCloud files *and* other dataless providers
    /// the iCloud-specific key missed. Measured over 20k Chromium files: metadata 183 ms → 13 ms, whole
    /// function 496 ms → 174 ms, with a byte-identical Σloc.
    ///
    /// The line count deliberately still goes through `String(…, encoding: .utf8)`. Counting 0x0A on the raw
    /// bytes instead is only ~10% faster and is NOT equivalent — a file that is text but not valid UTF-8
    /// currently scores 0 and would start reporting a real line count, changing box heights on real repos.
    /// Above this file count, `statFiles` switches to `statFileFast` (`lstat`-only byte-estimated LOC, zero file opens).
    /// Keeps small/medium repos 100% exact while cutting 507k-file Chromium open time from ~25 s to ~1.5 s and
    /// avoiding half a million transient UTF-8 file buffers on 16 GB machines.
    static let fastStatAboveFiles = 20_000

    /// Fast metadata-only stat (`lstat` only, ~42 bytes/line estimate for text files, zero disk reads).
    static func statFileFast(root: String, path: String) -> FileEntry? {
        let full = root + "/" + path
        var st = Darwin.stat()
        guard lstat(full, &st) == 0 else { return nil }
        let size = Int(st.st_size)
        let isDataless = (st.st_flags & UInt32(SF_DATALESS)) != 0
        let loc = (size > 0 && size < 2_000_000 && !isDataless && !isBinaryByExtension(path)) ? max(1, size / 42) : 0
        return FileEntry(path: path, loc: loc, bytes: size, mtime: Self.mtimeNs(st), inode: Int64(st.st_ino))
    }
    /// The modification time in nanoseconds — the store's stamp (a second's resolution misses a quick re-save).
    @inline(__always) static func mtimeNs(_ st: Darwin.stat) -> Int64 {
        Int64(st.st_mtimespec.tv_sec) &* 1_000_000_000 &+ Int64(st.st_mtimespec.tv_nsec)
    }

    /// Files that are not text, by extension — they score 0 lines, as the exact path scores a non-UTF-8 file. Without
    /// this the byte estimate made every video, font, database and archive a tall "code" building: measured on
    /// Chromium, 41,708 such files were 20.3% of all the estimated lines (a 1.9 MB test video = 45,000 "lines").
    static let binaryExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "avif", "heic", "ico", "icns", "bmp", "tif", "tiff", "jxl", "ktx", "icc", "svgz",
        "mp3", "mp4", "m4a", "aac", "wav", "ogg", "opus", "flac", "webm", "mov", "mkv", "avi",
        "ttf", "otf", "ttc", "woff", "woff2", "eot",
        "zip", "gz", "tgz", "xz", "bz2", "7z", "zst", "jar", "apk", "crx", "pak", "dex", "class", "pyc", "wasm",
        "so", "dylib", "a", "o", "obj", "dll", "exe", "bin", "dat", "db", "sqlite", "pb", "pdf",
        "der", "p12", "keystore",
    ]
    static func isBinaryByExtension(_ path: String) -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        return binaryExtensions.contains(name[name.index(after: dot)...].lowercased())
    }

    static func statFile(root: String, path: String, knownLOC: ((String, FileStamp) -> Int?)? = nil) -> FileEntry? {
        let full = root + "/" + path
        var st = Darwin.stat()
        guard lstat(full, &st) == 0 else { return nil }
        let size = Int(st.st_size)
        let mtime = Self.mtimeNs(st), inode = Int64(st.st_ino)
        // Counted before, at this very stamp: the analysis store remembers — no read (optimization plan C2).
        if let known = knownLOC?(path, FileStamp(size: Int64(size), mtime: mtime, inode: inode)) {
            return FileEntry(path: path, loc: known, bytes: size, mtime: mtime, inode: inode)
        }
        var loc = 0
        // Dataless iCloud files (evicted, ☁️ in Finder) must not be force-downloaded just to count
        // lines — on a 6000-file evicted repo that turns "open folder" into a full-repo download.
        // They join the board with loc 0; content fills in lazily once the file is materialized.
        let isDataless = (st.st_flags & UInt32(SF_DATALESS)) != 0
        if size < 2_000_000, !isDataless, let content = try? String(contentsOfFile: full, encoding: .utf8) {
            loc = content.utf8.lazy.filter { $0 == 0x0A }.count
        }
        return FileEntry(path: path, loc: loc, bytes: size, mtime: mtime, inode: inode)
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
    static func loadOutcome(root: String, maxFiles: Int = 6000,
                            onProgress: (@Sendable (_ done: Int, _ total: Int) -> Void)? = nil,
                            knownLOC: (@Sendable (String, FileStamp) -> Int?)? = nil,
                            deferAbove: Int = deferUntrackedAbove) -> LoadOutcome? {
        // A big repo: the index now, its untracked files after the board is up (plan C1).
        if let indexed = indexedPaths(root: root), indexed.count > deferAbove {
            let files = statFiles(root: root, paths: Array(indexed.prefix(maxFiles)), onProgress: onProgress, knownLOC: knownLOC)
            if !files.isEmpty {
                return LoadOutcome(model: RepoModel(root: root, files: files), viaWalk: false,
                                   truncated: indexed.count > maxFiles, totalFiles: indexed.count, untrackedPending: true)
            }
        }
        if let listing = git.run(lsFilesArgs(root: root)) {
            let rels = GitParse.nulPaths(listing)
            if !rels.isEmpty {
                let files = statFiles(root: root, paths: Array(rels.prefix(maxFiles)), onProgress: onProgress, knownLOC: knownLOC)
                guard !files.isEmpty else { return nil }
                return LoadOutcome(model: RepoModel(root: root, files: files),
                                   viaWalk: false, truncated: rels.count > maxFiles, totalFiles: rels.count)
            }
            // git ANSWERED but listed nothing: a fresh `git init` / all-ignored repo. Report that
            // truthfully (the caller's "nothing to show yet" alert) rather than walking around git —
            // a walk here would show exactly the files the user chose to ignore.
            if FileManager.default.fileExists(atPath: root + "/.git") { return nil }
        }
        // No git (clean Mac) or not a repo → the folder itself is the world.
        let walked = walk(root: root, maxFiles: maxFiles)
        let files = statFiles(root: root, paths: walked.paths, onProgress: onProgress, knownLOC: knownLOC)
        guard !files.isEmpty else { return nil }
        #if DEBUG
        FileHandle.standardError.write(Data("[verbinal] walk-mode root=\(root) files=\(files.count)\n".utf8))
        #endif
        return LoadOutcome(model: RepoModel(root: root, files: files),
                           viaWalk: true, truncated: walked.truncated,
                           unreadableDirs: walked.unreadableDirs, totalFiles: walked.total)
    }

    /// Stat many files across cores, preserving `paths` order. `statFile` reads each file to count lines, so
    /// this is the dominant cost of opening a repo — ~12 s per 100k files serially. `ParallelMerge.map` is the
    /// same deterministic, order-preserving primitive the analyzer uses, so the result is byte-identical to
    /// the serial walk; unreadable files still drop out.
    static func statFiles(root: String, paths: [String],
                          onProgress: (@Sendable (_ done: Int, _ total: Int) -> Void)? = nil,
                          knownLOC: (@Sendable (String, FileStamp) -> Int?)? = nil) -> [FileEntry] {
        let fast = paths.count > fastStatAboveFiles
        let statOne: @Sendable (String) -> FileEntry? = { path in
            fast ? statFileFast(root: root, path: path) : statFile(root: root, path: path, knownLOC: knownLOC)
        }
        guard let onProgress, paths.count > progressSliceMin else {
            return ParallelMerge.map(paths, statOne).compactMap { $0 }
        }
        // Sliced so the "Reading repository" bar ADVANCES instead of spinning for the ~19 s a half-million
        // file checkout takes. Slices are taken and concatenated in order, so the result is identical to the
        // single-map path above.
        let effectiveSlices = min(progressSlices, max(1, paths.count / 100))   // keep slices worth parallelising
        let sliceSize = max(1, (paths.count + effectiveSlices - 1) / effectiveSlices)
        var out: [FileEntry] = []
        out.reserveCapacity(paths.count)
        var start = 0
        while start < paths.count {
            let end = min(paths.count, start + sliceSize)
            out.append(contentsOf: ParallelMerge.map(Array(paths[start..<end]), statOne)
                .compactMap { $0 })
            start = end
            onProgress(start, paths.count)
        }
        return out
    }

    /// Slice count for the reading bar, and the size below which slicing is not worth the barriers.
    private static let progressSlices = 40
    private static let progressSliceMin = 400
}
