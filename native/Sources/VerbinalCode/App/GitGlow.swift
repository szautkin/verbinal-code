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
        gitRefreshGeneration += 1
        let generation = gitRefreshGeneration, functions = functionsByFile
        Task.detached(priority: .utility) { [weak self] in
            let state = GitWorkingReader.read(root: root, functionsByFile: functions) ?? .empty
            await self?.applyGitWorking(state, generation: generation, root: root)
        }
    }

    private func applyGitWorking(_ state: GitWorkingState, generation: Int, root: String) {
        guard generation == gitRefreshGeneration, repo?.root == root else { return }
        if gitWorking != state { gitWorking = state }
    }
}
