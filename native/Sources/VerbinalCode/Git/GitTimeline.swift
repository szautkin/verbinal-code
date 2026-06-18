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
    private static let us: Character = "\u{1f}"

    /// Newest-first commits on the current branch (capped). Empty if not a git repo / git fails.
    static func commits(root: String, limit: Int = 300) -> [Commit] {
        guard let out = runGit(["-C", root, "log", "-n", "\(limit)",
                                "--format=%H\u{1f}%h\u{1f}%an\u{1f}%ad\u{1f}%s", "--date=short"]) else { return [] }
        return out.split(separator: "\n").compactMap { line in
            let f = line.split(separator: us, omittingEmptySubsequences: false)
            guard f.count >= 5 else { return nil }
            return Commit(sha: String(f[0]), shortSHA: String(f[1]), author: String(f[2]),
                          date: String(f[3]), subject: String(f[4]))
        }
    }

    /// Repo-relative paths the commit touched. `--root` makes the initial commit list all its files;
    /// `-m` diffs a MERGE against each parent (else merge commits report nothing); `-z` gives NUL-delimited,
    /// never-quoted paths so non-ASCII names survive.
    static func affectedFiles(root: String, sha: String) -> [String] {
        guard let out = runGit(["-C", root, "diff-tree", "-m", "-z", "--no-commit-id", "--name-only", "-r", "--root", sha]) else { return [] }
        var seen = Set<String>(), result: [String] = []
        for p in out.split(separator: "\0", omittingEmptySubsequences: true).map(String.init) where seen.insert(p).inserted {
            result.append(p)
        }
        return result
    }

    /// Extract a commit's tree (tracked files, no `.git`) into a fresh temp dir via `git archive | tar -x`.
    /// Returns the dir (caller deletes it), or nil on failure.
    static func extractCommit(root: String, sha: String) -> URL? {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("verbinal-commit-\(sha.prefix(12))-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return nil }
        let archive = Process(); archive.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        archive.arguments = ["-C", root, "archive", sha]
        let tar = Process(); tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-x", "-C", dir.path]
        let pipe = Pipe()
        // Discard stderr to /dev/null (never a live unread Pipe): a >64KB stderr burst on a blocked
        // waitUntilExit() deadlocks the whole pipeline.
        archive.standardOutput = pipe; archive.standardError = FileHandle.nullDevice
        tar.standardInput = pipe; tar.standardError = FileHandle.nullDevice
        do { try archive.run(); try tar.run() } catch { try? FileManager.default.removeItem(at: dir); return nil }
        archive.waitUntilExit(); tar.waitUntilExit()
        guard archive.terminationStatus == 0, tar.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: dir); return nil
        }
        return dir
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
        return String(decoding: data, as: UTF8.self)   // lossy: one bad byte must not drop the whole output
    }
}
