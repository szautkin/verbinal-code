// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// What is in flight in the working tree (GIT-01), file by file and function by function — what the board's git glow
/// shows. The board showed past commits (History) but never what is being changed right now.
enum GitChange: String, Codable, Sendable, CaseIterable {
    case unstaged    // edited in the working tree, not staged
    case staged      // staged, ready to commit
    case partial     // both: some hunks staged, more edits after
    case untracked   // a new file git doesn't track yet — a working change too, marked "new"
    case skipped     // tracked, but git was told to ignore changes to it (skip-worktree / assume-unchanged) — QA2-06

    /// The value the renderer's glow channel carries per instance (0 = none; 5 is History's).
    var glowCode: Float {
        switch self { case .unstaged: 1; case .staged: 2; case .partial: 3; case .untracked: 4; case .skipped: 6 }
    }
    var title: String {
        switch self {
        case .unstaged: "Unstaged"; case .staged: "Staged"; case .partial: "Partly staged"; case .untracked: "New (untracked)"
        case .skipped: "Skipped (git ignores changes to it)"
        }
    }
}

/// A commit picked in History glows in the same language (GIT-04), in its own code.
let historyGlowCode: Float = 5

struct GitWorkingState: Equatable, Sendable {
    var files: [String: GitChange] = [:]
    var functions: [String: GitChange] = [:]   // function id → its change, from the hunks that touch its lines
    static let empty = GitWorkingState()

    var isEmpty: Bool { files.isEmpty }
    func count(_ c: GitChange) -> Int { files.values.filter { $0 == c }.count }

    /// The board ids that glow, with their glow codes: files by path, functions by id.
    var glowCodes: [String: Float] {
        var out: [String: Float] = [:]
        for (p, c) in files { out[NodeID.file(p)] = c.glowCode }
        for (f, c) in functions { out[NodeID.function(f)] = c.glowCode }
        return out
    }
}

/// Reads the working tree through git — pure parsers over its output, so they are tested against canned text.
enum GitWorkingReader {
    struct FileStatus: Equatable { var staged = false, unstaged = false, untracked = false }

    /// `git status --porcelain=v2 -z --untracked-files=all`: per path, staged / unstaged / untracked.
    static func parseStatus(_ raw: String) -> [String: FileStatus] {
        var out: [String: FileStatus] = [:]
        var records = raw.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        while let r = records.popFirst() {
            guard let type = r.first else { continue }
            switch type {
            case "1", "2", "u":
                // Fixed fields before the path: 8 for "1", 9 for "2" (adds the score), 10 for "u"; the path may hold spaces.
                let fixed = type == "1" ? 8 : type == "2" ? 9 : 10
                let parts = r.split(separator: " ", maxSplits: fixed, omittingEmptySubsequences: false)
                guard parts.count == fixed + 1 else { continue }
                let xy = Array(parts[1])
                let path = String(parts[fixed])
                var s = FileStatus()
                if type == "u" { s.unstaged = true }   // a merge conflict: in the working tree, not settled
                else if xy.count == 2 { s.staged = xy[0] != "."; s.unstaged = xy[1] != "." }
                out[path] = s
                if type == "2" { _ = records.popFirst() }   // a rename's original path follows as its own record
            case "?":
                out[String(r.dropFirst(2))] = FileStatus(untracked: true)
            default:
                continue   // "!" ignored — not on the board's concerns
            }
        }
        return out
    }

    /// `git ls-files -v -z`: the tracked files git was told to ignore changes to — tag `S` (skip-worktree) or a lowercase
    /// tag (assume-unchanged). Porcelain status never reports them (QA2-06).
    static func parseSkipped(_ raw: String) -> Set<String> {
        var out = Set<String>()
        for r in raw.split(separator: "\0", omittingEmptySubsequences: true) {
            guard r.count > 2, let tag = r.first, r.dropFirst().first == " " else { continue }
            if tag == "S" || tag.isLowercase { out.insert(String(r.dropFirst(2))) }
        }
        return out
    }

    /// `git diff -U0`: per path, the NEW side's changed line ranges (a pure deletion marks the line it falls after).
    static func parseHunks(_ raw: String) -> [String: [ClosedRange<Int>]] {
        var out: [String: [ClosedRange<Int>]] = [:]
        var path: String?
        for line in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("+++ ") {
                let p = line.dropFirst(4).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                path = p == "/dev/null" ? nil : (p.hasPrefix("b/") ? String(p.dropFirst(2)) : String(p))
            } else if line.hasPrefix("@@"), let path {
                // @@ -a[,b] +c[,d] @@
                guard let plus = line.split(separator: " ").first(where: { $0.hasPrefix("+") }) else { continue }
                let nums = plus.dropFirst().split(separator: ",").compactMap { Int($0) }
                guard let start = nums.first else { continue }
                let count = nums.count > 1 ? nums[1] : 1
                let lo = max(1, start)
                out[path, default: []].append(count > 0 ? lo...(lo + count - 1) : lo...lo)
            }
        }
        return out
    }

    /// Files and functions from the parsed outputs: a function is changed when a hunk touches its lines.
    static func combine(status: [String: FileStatus], unstagedHunks: [String: [ClosedRange<Int>]],
                        stagedHunks: [String: [ClosedRange<Int>]], functionsByFile: [String: [FunctionSymbol]],
                        skipped: Set<String> = []) -> GitWorkingState {
        var state = GitWorkingState()
        for path in skipped where status[path] == nil {   // what git ignores, it never reports changed: its own state
            state.files[path] = .skipped
            for f in functionsByFile[path] ?? [] { state.functions[f.id] = .skipped }
        }
        func change(staged: Bool, unstaged: Bool) -> GitChange? {
            staged && unstaged ? .partial : staged ? .staged : unstaged ? .unstaged : nil
        }
        for (path, s) in status {
            if s.untracked {
                state.files[path] = .untracked
                for f in functionsByFile[path] ?? [] { state.functions[f.id] = .untracked }
                continue
            }
            guard let c = change(staged: s.staged, unstaged: s.unstaged) else { continue }
            state.files[path] = c
            for f in functionsByFile[path] ?? [] {
                let lines = f.startLine...max(f.startLine, f.endLine)
                let st = stagedHunks[path]?.contains { $0.overlaps(lines) } ?? false
                let un = unstagedHunks[path]?.contains { $0.overlaps(lines) } ?? false
                if let fc = change(staged: st, unstaged: un) { state.functions[f.id] = fc }
            }
        }
        return state
    }

    /// Runs git in `root` (off the main actor — the caller's job). External diff drivers and textconv are off: the
    /// app only reads, and nothing it runs needs a repository-chosen helper.
    /// - fastGit: the repository's own "faster git" (the person turned it on for this repo — it writes git's untracked
    ///   cache into the index and starts git's file watcher daemon, so it is theirs to choose): status in ~0.1–0.5 s
    ///   instead of seconds on a big tree (4.4 s on Chromium).
    static func read(root: String, functionsByFile: [String: [FunctionSymbol]], fastGit: Bool = false,
                     git: GitRunning = SystemGitRunner.shared) -> GitWorkingState? {
        let fast = fastGit ? ["-c", "core.untrackedCache=true", "-c", "core.fsmonitor=true"] : []
        guard let raw = git.run(fast + ["-C", root, "status", "--porcelain=v2", "-z", "--untracked-files=all"]) else { return nil }
        let status = parseStatus(raw)
        // Hunks only light functions, so only a changed file with functions needs its diff — the whole tree's was 1.6 s
        // on Chromium, run twice per refresh even when nothing was changed (optimization plan C3).
        let diff = ["--no-pager", "-C", root, "diff", "-U0", "--no-color", "--no-ext-diff", "--no-textconv"]
        func hunks(_ cached: Bool, _ wanted: (FileStatus) -> Bool) -> String {
            let paths = status.filter { wanted($0.value) && functionsByFile[$0.key] != nil }.map(\.key).sorted()
            guard !paths.isEmpty else { return "" }
            let args = diff + (cached ? ["--cached"] : [])
            return git.run(paths.count > maxDiffPaths ? args : args + ["--"] + paths) ?? ""
        }
        let unstaged = hunks(false) { $0.unstaged }, staged = hunks(true) { $0.staged }
        let skipped = parseSkipped(git.run(["-C", root, "ls-files", "-v", "-z"]) ?? "")
        return combine(status: status, unstagedHunks: parseHunks(unstaged), stagedHunks: parseHunks(staged),
                       functionsByFile: functionsByFile, skipped: skipped)
    }
    /// Past this many files, one diff of the whole tree is cheaper than naming them all.
    static let maxDiffPaths = 400
}
