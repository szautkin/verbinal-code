// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// A TEMPORARY VIEW of the board (CF-01). Explaining a feature used to rebuild the person's saved layout for good —
/// seven slabs, five styles, sprays and notes left behind after "explain how this works" (QA, Part 3). Inside a lens
/// every change goes through the normal paths (so it looks and behaves exactly as it would for real), but nothing is
/// written to disk, and leaving it puts back the layout, legend, marks, notes and link settings it started from —
/// unless the person chooses **Keep**, which saves what they see. A crash mid-lens loses nothing of theirs: the
/// files were never touched.
///
/// Norman: a mode the person can always see (the lens bar names it and says "not saved"), with a way out that is
/// one click and never destructive (Exit restores; only Keep changes what is saved).
struct ViewLens: Equatable {
    let title: String
    let startedAt: Date
    fileprivate let snapshot: Snapshot
    /// The person's slabs a walk-through set aside so its own claim their files (QA2-02). Exit restores them with the
    /// snapshot; Keep turns them back on BELOW the walk-through's — nothing of the person's is deleted.
    var setAside: [String] = []

    fileprivate struct Snapshot: Equatable {
        let overlay: SceneOverlay
        let legend: BoardLegend
        let sprays: [String: SprayTag]
        let notes: NoteBook
        let madeBy: [String: MadeBy]
        let showLinks: Bool
        let hiddenLinkKinds: Set<LinkKind>
        let viewMode: ViewMode
        let basesMode: Bool
        let gitGlow: GitGlowStyle
        let visibleTiers: Set<Tier>   // X-2: a view that hid the underground (set_tier_visibility) gives it back on Exit
        let selection: Set<String>    // QA4-01: a step's highlights stayed selected after Exit…
        let focus: String?            // …and a step's island stayed in focus, the others dimmed
    }
}

extension AppModel {
    var lensActive: Bool { lens != nil }

    /// Opens a temporary view named `title`. False when one is already open (a lens never nests).
    @discardableResult
    func beginLens(title: String, now: Date = Date()) -> Bool {
        guard lens == nil else { return false }
        flushOverlaySave()   // what the person had before the lens is on disk first
        flushHistory()       // …and in the history: the view's own steps start here
        historyLensDepth = boardHistory.undoSteps.count
        lens = ViewLens(title: title, startedAt: now, snapshot: .init(
            overlay: overlay, legend: legend, sprays: sprays, notes: notes, madeBy: madeBy, showLinks: showLinks,
            hiddenLinkKinds: hiddenLinkKinds, viewMode: viewMode, basesMode: basesMode, gitGlow: gitGlow,
            visibleTiers: visibleTiers, selection: selection, focus: activePlateModule))
        projectStore.holdingWrites = true
        return true
    }

    /// Closes the temporary view. `keep`: save what is on the board now, as the person's. Otherwise put back exactly
    /// what the lens started from. Returns false when no lens is open.
    @discardableResult
    func endLens(keep: Bool) -> Bool {
        guard let l = lens else { return false }
        codeFlow = nil
        if keep {
            for id in l.setAside { setSlabEnabled(id, true) }   // back, below the kept slabs (their order says so)
            flushHistory()
            boardHistory.collapse(from: historyLensDepth, into: "Keep “\(l.title)”")   // the whole view: one step
        } else {
            let s = l.snapshot
            overlay = s.overlay; legend = s.legend; sprays = s.sprays; notes = s.notes; madeBy = s.madeBy
            showLinks = s.showLinks; hiddenLinkKinds = s.hiddenLinkKinds
            if viewMode != s.viewMode { toggleViewMode() }
            if basesMode != s.basesMode { setBasesMode(s.basesMode) }
            gitGlow = s.gitGlow
            if visibleTiers != s.visibleTiers { visibleTiers = s.visibleTiers }
            // What was selected and in focus before the view (QA4-01); the file open in the Code tab stays (decision 2).
            if selection != s.selection { selection = s.selection }
            if activePlateModule != s.focus { activePlateModule = s.focus }
            boardHistory.truncate(to: historyLensDepth)   // Exit: the view's steps go with it, and Exit itself is none
            historyBaseline = authoredState
        }
        lens = nil
        projectStore.holdingWrites = false
        if keep {   // now write what the person chose to keep
            projectStore.saveOverlay(overlay); projectStore.saveLegend(legend); projectStore.saveSprays(sprays)
            projectStore.saveNotes(notes); projectStore.saveMadeBy(madeBy)
            scheduleRepoMarksSave()
        }
        sceneVersion += 1
        return true
    }
}
