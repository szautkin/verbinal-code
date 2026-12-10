// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

extension AppModel {
    /// Re-read the working tree a beat after the last trigger (analysis landed, files changed on disk, the app came
    /// back to the front) — coalesced, so a burst of saves runs git once.
    func scheduleGitRefresh(delay: Double = 0.4) {
        gitRefreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshGitWorking() }
        gitRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Runs git off the main actor; a newer refresh, or another repository opened meanwhile, wins.
    func refreshGitWorking() {
        guard let root = repo?.root, SystemGitRunner.isAvailable else {
            if !gitWorking.isEmpty { gitWorking = .empty }
            return
        }
        if gitRefreshInFlight { gitRefreshAgain = true; return }   // one git at a time; this ask runs right after it
        gitRefreshInFlight = true
        gitRefreshGeneration += 1
        let generation = gitRefreshGeneration, functions = functionsByFile, fast = fasterGit(root)
        Task.detached(priority: .utility) { [weak self] in
            let started = CFAbsoluteTimeGetCurrent()
            let state = GitWorkingReader.read(root: root, functionsByFile: functions, fastGit: fast) ?? .empty
            let seconds = CFAbsoluteTimeGetCurrent() - started
            await self?.applyGitWorking(state, generation: generation, root: root, seconds: seconds, fast: fast)
        }
    }

    // MARK: faster git — the repository's own choice (optimization plan C3, decision 2: opt-in per repo)

    private static let fastGitKey = "verbinal-code.git.fasterRepos"
    /// Whether git's untracked cache and file watcher are on for `root` (the person turned them on for it).
    func fasterGit(_ root: String) -> Bool {
        (AppDefaults.store.dictionary(forKey: Self.fastGitKey) as? [String: Bool])?[root] ?? false
    }
    func setFasterGit(_ on: Bool, for root: String) {
        var all = (AppDefaults.store.dictionary(forKey: Self.fastGitKey) as? [String: Bool]) ?? [:]
        all[root] = on ? true : nil
        AppDefaults.store.set(all, forKey: Self.fastGitKey)
        if on { flashInfo("Faster git is on for \((root as NSString).lastPathComponent): git keeps an untracked cache in its index and runs its file watcher") }
        scheduleGitRefresh(delay: 0)
    }

    private func applyGitWorking(_ state: GitWorkingState, generation: Int, root: String, seconds: Double = 0, fast: Bool = false) {
        gitRefreshInFlight = false
        // A slow tree: offer git's own speed-up, once per repository — never turned on behind the person's back.
        if seconds > 1, !fast, !gitSpeedUpOffered.contains(root) {
            gitSpeedUpOffered.insert(root)
            flashInfo(String(format: "Git takes %.1f s to check this repository's changes — View ▸ Faster Git for This Repository makes it a fraction of that", seconds))
        }
        if gitRefreshAgain { gitRefreshAgain = false; refreshGitWorking() }   // something changed while git ran
        guard generation == gitRefreshGeneration, repo?.root == root else { return }
        if gitWorking != state { gitWorking = state }
    }
}

/// How the git glow looks (GIT-02/03) — the person's to tune in Settings ▸ Board, kept in the app's settings.
/// Defaults: hot orange for unstaged, gold for staged, and new files in the unstaged orange (a new file is a working
/// change too — the hover card and the legend say "new"). Colour is never the only cue (see the shader): staged
/// holds steady, the rest breathe, partly staged wears both.
struct GitGlowStyle: Codable, Equatable, Sendable {
    var enabled = true
    var unstagedHex = "#FF6B1A"
    var stagedHex = "#FACC15"
    var untrackedHex = "#FF6B1A"
    var skippedHex = "#38BDF8"      // cold blue — the original spec's (QA2-06)
    var intensity: Float = 1.0
    var breathe = true
    var showUnstaged = true
    var showStaged = true
    var showUntracked = true
    var showSkipped = true

    init() {}
    /// Tolerant: a style saved before a state existed keeps everything it had (synthesized decoding would throw on the
    /// missing key — and the person's colours would silently fall back to the defaults).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GitGlowStyle.default
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        unstagedHex = try c.decodeIfPresent(String.self, forKey: .unstagedHex) ?? d.unstagedHex
        stagedHex = try c.decodeIfPresent(String.self, forKey: .stagedHex) ?? d.stagedHex
        untrackedHex = try c.decodeIfPresent(String.self, forKey: .untrackedHex) ?? d.untrackedHex
        skippedHex = try c.decodeIfPresent(String.self, forKey: .skippedHex) ?? d.skippedHex
        intensity = try c.decodeIfPresent(Float.self, forKey: .intensity) ?? d.intensity
        breathe = try c.decodeIfPresent(Bool.self, forKey: .breathe) ?? d.breathe
        showUnstaged = try c.decodeIfPresent(Bool.self, forKey: .showUnstaged) ?? d.showUnstaged
        showStaged = try c.decodeIfPresent(Bool.self, forKey: .showStaged) ?? d.showStaged
        showUntracked = try c.decodeIfPresent(Bool.self, forKey: .showUntracked) ?? d.showUntracked
        showSkipped = try c.decodeIfPresent(Bool.self, forKey: .showSkipped) ?? d.showSkipped
    }

    static let `default` = GitGlowStyle()
    static let defaultsKey = "VerbinalGitGlow"

    /// The colour a change is drawn in (partly staged shows as staged + unstaged on the glyph; its swatch is staged).
    func color(_ c: GitChange) -> SIMD3<Float> {
        switch c { case .unstaged: unstaged; case .staged, .partial: staged; case .untracked: untracked; case .skipped: skipped }
    }
    var unstaged: SIMD3<Float> { Self.rgb(unstagedHex) }
    var staged: SIMD3<Float> { Self.rgb(stagedHex) }
    var untracked: SIMD3<Float> { Self.rgb(untrackedHex) }
    var skipped: SIMD3<Float> { Self.rgb(skippedHex) }

    static func rgb(_ hex: String) -> SIMD3<Float> {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return SIMD3(1, 0.42, 0.1) }
        return SIMD3(Float((v >> 16) & 0xFF), Float((v >> 8) & 0xFF), Float(v & 0xFF)) / 255
    }

    static func load(_ d: UserDefaults) -> GitGlowStyle {
        d.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(GitGlowStyle.self, from: $0) } ?? .default
    }
    func save(_ d: UserDefaults) {
        if self == .default { d.removeObject(forKey: Self.defaultsKey) }
        else if let data = try? JSONEncoder().encode(self) { d.set(data, forKey: Self.defaultsKey) }
    }
}

extension GitGlowStyle {
    /// What the board glows with right now: a commit picked in History (steady amber, code 5) while one is up — a
    /// deliberate look back replaces the working tree's — else the working tree's changes, when the glow is on.
    static func boardCodes(history: Set<String>, working: GitWorkingState, style: GitGlowStyle) -> [String: Float] {
        if !history.isEmpty { return Dictionary(uniqueKeysWithValues: history.map { (NodeID.file($0), historyGlowCode) }) }
        return style.enabled ? working.glowCodes : [:]
    }
}

