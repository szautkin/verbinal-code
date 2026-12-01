import Foundation

/// One commit on the CodeWorld History timeline.
struct Commit: Sendable, Identifiable, Equatable {
    let sha: String         // full SHA (for tree ops)
    let shortSHA: String
    let author: String
    let date: String        // YYYY-MM-DD
    let subject: String
    var id: String { sha }
}

/// Git history plumbing for the History tab — list commits, find a commit's affected files, and (for the
/// optional "view repo at this commit") extract a commit's tree. Shells to `git`, mirroring `GitMeta`'s
/// `Process` + 0x1F-delimited idiom. Static + nonisolated so AppModel runs it off the main actor.
enum GitTimeline {
    /// Settable for injection in tests; production-identical to the real shell-out.
    static var git: GitRunning = SystemGitRunner.shared

    /// Newest-first commits on the current branch (capped). Empty if not a git repo / git fails.
    static func commits(root: String, limit: Int = 300) -> [Commit] {
        guard let out = git.run(["-C", root, "log", "-n", "\(limit)",
                                 "--format=%H\u{1f}%h\u{1f}%an\u{1f}%ad\u{1f}%s", "--date=short"]) else { return [] }
        return GitParse.commits(out)
    }

    /// Repo-relative paths the commit touched. `--root` makes the initial commit list all its files;
    /// `-m` diffs a MERGE against each parent (else merge commits report nothing); `-z` gives NUL-delimited,
    /// never-quoted paths so non-ASCII names survive.
    static func affectedFiles(root: String, sha: String) -> [String] {
        guard let out = git.run(["-C", root, "diff-tree", "-m", "-z", "--no-commit-id", "--name-only", "-r", "--root", "--end-of-options", sha]) else { return [] }   // --end-of-options: sha can never parse as a flag
        return GitParse.nulPaths(out)
    }

    /// Extract a commit's tree (tracked files, no `.git`) into a fresh temp dir via `git archive | tar -x`.
    /// Returns the dir (caller deletes it), or nil on failure.
    ///
    /// Bypasses the `GitRunning` seam on purpose: this is a two-process `git archive | tar -x` pipe, not a
    /// single `run(_:) -> String?` call. Same installed git (`SystemGitRunner.gitPath`) + /usr/bin/tar, /dev/null stderr.
    static func extractCommit(root: String, sha: String) -> URL? {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("verbinal-commit-\(sha.prefix(12))-\(UUID().uuidString)")
        guard SystemGitRunner.isAvailable, let git = SystemGitRunner.gitPath,
              (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return nil }
        let archive = Process(); archive.executableURL = URL(fileURLWithPath: git)
        archive.arguments = SystemGitRunner.hardening + ["-C", root, "archive", sha]
        let tar = Process(); tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-x", "-C", dir.path]
        let pipe = Pipe()
        // Discard stderr to /dev/null (never a live unread Pipe): a >64KB stderr burst on a blocked
        // waitUntilExit() deadlocks the whole pipeline.
        archive.standardOutput = pipe; archive.standardError = FileHandle.nullDevice
        tar.standardInput = pipe; tar.standardError = FileHandle.nullDevice
        do { try archive.run(); try tar.run() } catch {
            if archive.isRunning { archive.terminate(); archive.waitUntilExit() }   // don't leak a spawned archive
            try? FileManager.default.removeItem(at: dir); return nil
        }
        archive.waitUntilExit(); tar.waitUntilExit()
        guard archive.terminationStatus == 0, tar.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: dir); return nil
        }
        return dir
    }
}
