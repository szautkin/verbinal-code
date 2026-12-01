import Foundation
import os

/// Seam over shelling to git so the 0x1F-delimited parsing is unit-testable against canned output.
/// The binary is the INSTALLED git (`SystemGitRunner.gitPath`), never the /usr/bin/git shim, which cannot run sandboxed.
protocol GitRunning: Sendable {
    /// stdout of `git <args>` (stderr -> /dev/null; a live unread Pipe deadlocks waitUntilExit),
    /// nil if git missing / non-zero exit. Lossy UTF-8 decode: one bad byte must not drop the output.
    func run(_ args: [String]) -> String?
}

struct SystemGitRunner: GitRunning {
    static let shared = SystemGitRunner()
    /// The git binary to RUN: the installed one (`installedGit`), never `/usr/bin/git`. That path is the Xcode
    /// shim, which hands off to `xcrun` — and `xcrun` refuses outright inside an App Sandbox ("xcrun: error: cannot
    /// be used within an App Sandbox", seen on the signed build), so through it the App Store build never had git.
    /// The real binary runs fine sandboxed. nil = no git installed.
    static let gitPath: String? = installedGit()
    /// Whether git can actually RUN. `/usr/bin/git` always exists but is the Xcode CLT *shim*, and on a Mac without
    /// the Command Line Tools RUNNING it asks the system to offer installing them — a dialog over the app, on every
    /// repo open and hover (an App Review machine usually lacks the tools). So availability is decided by LOOKING
    /// first (`installedGit`), and the shim is only ever executed when a real git is there to answer it.
    static let isAvailable: Bool = {
        let installed = gitPath
        let ok = installed != nil && shared.exec(["--version"]) != nil
        // One line, once: whether git was found — the one fact about a user's Mac this app depends on, and the one
        // a sandboxed build could get wrong (if it could not even look at the developer directory).
        Logger(subsystem: "com.codebg.Verbinal.apps.code", category: "git")
            .notice("git \(ok ? "available" : "not available", privacy: .public) (installed: \(installed ?? "none", privacy: .public))")
        return ok
    }()

    /// The git the shim would run, found WITHOUT executing anything: the selected developer directory
    /// (`DEVELOPER_DIR`, else `xcode-select`'s link), then the two standard installs. nil → treat git as absent.
    static func installedGit(developerDirs: [String]? = nil) -> String? {
        let fm = FileManager.default
        let dirs = developerDirs ?? (
            [ProcessInfo.processInfo.environment["DEVELOPER_DIR"],
             try? fm.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")].compactMap { $0 }
            + ["/Library/Developer/CommandLineTools", "/Applications/Xcode.app/Contents/Developer"])
        return dirs.map { $0 + "/usr/bin/git" }.first { fm.isExecutableFile(atPath: $0) }
    }

    /// Prepended to EVERY git invocation. Index-reading commands (`ls-files`, `archive`) honour a repository's
    /// `core.fsmonitor`, which names a program for git to run — so a repo whose `.git/config` sets it could make
    /// opening it execute a command. This app only ever reads; nothing it runs needs a repo-chosen helper.
    static let hardening = ["-c", "core.fsmonitor=false"]

    func run(_ args: [String]) -> String? {
        guard Self.isAvailable else { return nil }   // never wake the CLT shim on a Mac without the tools
        return exec(args)
    }
    private func exec(_ args: [String]) -> String? {
        guard let git = Self.gitPath else { return nil }
        let p = Process(); p.executableURL = URL(fileURLWithPath: git); p.arguments = Self.hardening + args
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

    /// `git ls-files -z --debug` → each indexed path with the SIZE git's index recorded for it (the stat data
    /// from the last index refresh — the working-tree size for every file not modified since). One git call,
    /// no per-file syscalls: 0.26 s for Chromium's 506,894 entries, where `lstat`-ing them took 3.6 s.
    ///
    /// The format is fixed by git: the NUL-terminated path, then exactly five debug lines —
    /// `  ctime: …`, `  mtime: …`, `  dev: …\tino: …`, `  uid: …\tgid: …`, `  size: N\tflags: F`. Parsing is
    /// STRICT: anything else (an older or newer git that prints a different block) returns nil, so the caller
    /// falls back to the normal load instead of mis-reading sizes. Duplicate paths (a conflicted file's index
    /// stages) are kept once, first wins — as `nulPaths` does.
    static func indexEntries(_ raw: String) -> [(path: String, size: Int)]? {
        var raw = raw
        return raw.withUTF8 { buf -> [(path: String, size: Int)]? in
            let ctime = Array("  ctime: ".utf8), size = Array("  size: ".utf8)
            func starts(_ prefix: [UInt8], at i: Int) -> Bool {
                guard i + prefix.count <= buf.count else { return false }
                for k in 0..<prefix.count where buf[i + k] != prefix[k] { return false }
                return true
            }
            var out: [(path: String, size: Int)] = []
            var seen = Set<String>()
            var i = 0
            while i < buf.count {
                var j = i
                while j < buf.count, buf[j] != 0 { j += 1 }
                guard j < buf.count, j > i else { return nil }                       // a path, NUL-terminated
                let path = String(decoding: UnsafeBufferPointer(rebasing: buf[i..<j]), as: UTF8.self)
                i = j + 1
                guard starts(ctime, at: i) else { return nil }
                for _ in 0..<4 {                                                      // ctime, mtime, dev/ino, uid/gid
                    while i < buf.count, buf[i] != 0x0A { i += 1 }
                    guard i < buf.count else { return nil }
                    i += 1
                }
                guard starts(size, at: i) else { return nil }
                i += size.count
                var value = 0, digits = 0
                while i < buf.count, buf[i] >= 0x30, buf[i] <= 0x39 { value = value * 10 + Int(buf[i] - 0x30); i += 1; digits += 1 }
                guard digits > 0 else { return nil }
                while i < buf.count, buf[i] != 0x0A { i += 1 }                       // the rest: "\tflags: F"
                guard i < buf.count else { return nil }
                i += 1
                if seen.insert(path).inserted { out.append((path, value)) }
            }
            return out
        }
    }

    static func nulPaths(_ raw: String) -> [String] {
        var seen = Set<String>(); var out: [String] = []
        for p in raw.split(separator: "\0", omittingEmptySubsequences: true).map(String.init) where seen.insert(p).inserted { out.append(p) }
        return out
    }
}
