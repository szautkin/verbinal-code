import Foundation

/// Seam over shelling to git so the 0x1F-delimited parsing is unit-testable against canned output.
/// Path stays hard-coded /usr/bin/git: the app is sandboxed and changing it risks the sandbox.
protocol GitRunning: Sendable {
    /// stdout of `git <args>` (stderr -> /dev/null; a live unread Pipe deadlocks waitUntilExit),
    /// nil if git missing / non-zero exit. Lossy UTF-8 decode: one bad byte must not drop the output.
    func run(_ args: [String]) -> String?
}

struct SystemGitRunner: GitRunning {
    static let shared = SystemGitRunner()
    static let gitPath = "/usr/bin/git"
    /// Whether git can actually RUN. `/usr/bin/git` always exists but is the Xcode CLT *shim* — on a Mac
    /// without the Command Line Tools it exits non-zero ("invalid active developer path"). Probed once so
    /// a repo-open failure can say "install the Command Line Tools" instead of blaming the folder.
    static let isAvailable: Bool = shared.run(["--version"]) != nil
    func run(_ args: [String]) -> String? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: Self.gitPath); p.arguments = args
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Pure 0x1F/NUL parsers, separated from the process call so they test against canned strings.
enum GitParse {
    static let unitSeparator: Character = "\u{1f}"

    static func lastCommit(_ raw: String) -> CommitInfo? {
        let trimmed = raw.trimmingCharacters(in: .newlines)
        guard let line = trimmed.split(separator: "\n", maxSplits: 1).first else { return nil }
        let f = line.split(separator: unitSeparator, omittingEmptySubsequences: false)
        guard f.count >= 4 else { return nil }
        return CommitInfo(shortSHA: String(f[0]), author: String(f[1]), date: String(f[2]), subject: String(f[3]))
    }

    static func commits(_ raw: String) -> [Commit] {
        raw.split(separator: "\n").compactMap { line in
            let f = line.split(separator: unitSeparator, omittingEmptySubsequences: false)
            guard f.count >= 5 else { return nil }
            return Commit(sha: String(f[0]), shortSHA: String(f[1]), author: String(f[2]), date: String(f[3]), subject: String(f[4]))
        }
    }

    static func nulPaths(_ raw: String) -> [String] {
        var seen = Set<String>(); var out: [String] = []
        for p in raw.split(separator: "\0", omittingEmptySubsequences: true).map(String.init) where seen.insert(p).inserted { out.append(p) }
        return out
    }
}
