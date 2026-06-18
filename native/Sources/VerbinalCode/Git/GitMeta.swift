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

    /// ASCII unit separator (0x1F). Used as the field delimiter because commit
    /// subjects may contain spaces, tabs, or any other printable character.
    private static let unitSeparator: Character = "\u{1f}"

    /// Cache keyed by root + path. The optional value distinguishes a cached
    /// `nil` (we ran git and found nothing) from an absent entry (never looked).
    private var cache: [String: CommitInfo?] = [:]

    /// The last commit touching `path` (repo-relative) within the repo at `root`,
    /// or `nil` if there is none / git failed. Cached after the first lookup.
    func lastCommit(root: String, path: String) async -> CommitInfo? {
        let key = "\(root)\(Self.unitSeparator)\(path)"
        if let cached = cache[key] {
            // Hit — return as-is, even when it's a cached nil, to avoid re-running git.
            return cached
        }
        let info = Self.runLastCommit(root: root, path: path)
        cache[key] = info
        return info
    }

    /// Shell out to `git log -1` and parse the single result line. Returns nil on
    /// any failure (git missing, non-zero exit, empty/short output).
    private static func runLastCommit(root: String, path: String) -> CommitInfo? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        // %x1f emits the 0x1F separator between fields; --date=short gives YYYY-MM-DD.
        p.arguments = [
            "-C", root,
            "log", "-1",
            "--format=%h%x1f%an%x1f%ad%x1f%s",
            "--date=short",
            "--", path,
        ]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice   // discard to /dev/null — a live unread Pipe deadlocks waitUntilExit

        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()

        guard p.terminationStatus == 0 else { return nil }
        let raw = String(decoding: data, as: UTF8.self)

        // Trim the trailing newline and take the first line only.
        let trimmed = raw.trimmingCharacters(in: .newlines)
        guard let line = trimmed.split(separator: "\n", maxSplits: 1).first else { return nil }

        let fields = line.split(separator: unitSeparator, omittingEmptySubsequences: false)
        guard fields.count >= 4 else { return nil }

        return CommitInfo(
            shortSHA: String(fields[0]),
            author: String(fields[1]),
            date: String(fields[2]),
            subject: String(fields[3])
        )
    }
}
