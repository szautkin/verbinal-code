// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import Combine

/// The board's undo history (C1): every change to the authored work — the layout, the legend, notes, marks — by the
/// person or by an assistant, one step each, in the order they happened. ⌘Z / ⇧⌘Z walk it while the board has focus
/// (the code editor keeps its own text undo). Before C1 the person had no undo on the board at all: a dragged plate
/// came back only through Reset Plates, which reset every plate (NN/g #3: user control and freedom).
///
/// One mechanism, not two: a step is the work's state before and after (`AuthoredState`), exactly what an
/// assistant's `undo_last_change` already restores. Changes are noticed, not wrapped: whatever changes the work in
/// one turn of the run loop is one step — a gesture commits on release, so a drag is one step; a tool call is one
/// step; a batch of them is one step. Loads and files pulled from disk are the app's, never a step; they clear the
/// history (its snapshots no longer describe the board).
struct BoardHistory: Equatable {
    struct Step: Equatable, Identifiable {
        let id = UUID()
        let name: String          // "Move “Core”" — what the Edit menu says
        let author: String?       // an assistant's name; nil = the person
        let before: AuthoredState
        let after: AuthoredState

        /// The Edit menu's words for it: "Move “Core”" or "Arrange Islands (Claude)".
        var title: String { author.map { "\(name) (\($0))" } ?? name }
    }

    static let limit = 100
    private(set) var undoSteps: [Step] = []
    private(set) var redoSteps: [Step] = []

    var canUndo: Bool { !undoSteps.isEmpty }
    var canRedo: Bool { !redoSteps.isEmpty }

    mutating func record(_ step: Step) {
        guard step.before != step.after else { return }
        undoSteps.append(step)
        if undoSteps.count > Self.limit { undoSteps.removeFirst(undoSteps.count - Self.limit) }
        redoSteps = []   // a new change: what was undone is no longer ahead
    }

    /// Takes the last step off for undo; it becomes redoable.
    mutating func popUndo() -> Step? {
        guard let s = undoSteps.popLast() else { return nil }
        redoSteps.append(s)
        return s
    }

    mutating func popRedo() -> Step? {
        guard let s = redoSteps.popLast() else { return nil }
        undoSteps.append(s)
        return s
    }

    /// An assistant took its own last change back: that step leaves the history (never offered again).
    mutating func forget(after: AuthoredState) {
        if undoSteps.last?.after == after { undoSteps.removeLast() }
    }

    /// Steps since `depth` become one (Keep a walk-through), or go (Exit).
    mutating func collapse(from depth: Int, into name: String, author: String? = nil) {
        guard depth < undoSteps.count else { return }
        let run = undoSteps[depth...]
        let merged = Step(name: name, author: author, before: run.first!.before, after: run.last!.after)
        undoSteps.removeSubrange(depth...)
        redoSteps = []
        record(merged)
    }
    mutating func truncate(to depth: Int) {
        if depth < undoSteps.count { undoSteps.removeSubrange(depth...) }
        redoSteps = []
    }
    mutating func clear() { undoSteps = []; redoSteps = [] }

    /// A name for what changed between two states, for a change nobody named — read from the difference itself.
    static func describe(before b: AuthoredState, after a: AuthoredState, islandName: (String) -> String) -> String {
        if b.blueprint != a.blueprint { return BlueprintGraph.describe(before: b.blueprint, after: a.blueprint) }   // its slabs move with it
        let bo = b.overlay, ao = a.overlay
        let bSlabs = Dictionary(bo.slabs.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        let aSlabs = Dictionary(ao.slabs.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        let added = ao.slabs.filter { bSlabs[$0.id] == nil }, removed = bo.slabs.filter { aSlabs[$0.id] == nil }
        func quoted(_ s: [Slab]) -> String { s.count == 1 ? "“\(s[0].name)”" : "\(s.count) Slabs" }
        if !added.isEmpty, removed.isEmpty { return added.count == 1 ? "Add Slab \(quoted(added))" : "Add \(quoted(added))" }
        if !removed.isEmpty, added.isEmpty { return removed.count == 1 ? "Delete Slab \(quoted(removed))" : "Delete \(quoted(removed))" }
        if added.isEmpty, removed.isEmpty, bo.slabs.count == ao.slabs.count {
            let changed = ao.slabs.filter { $0 != bSlabs[$0.id] }
            if changed.count == 1, let was = bSlabs[changed[0].id] {
                let now = changed[0]
                if was.name != now.name { return "Rename Slab “\(now.name)”" }
                if was.centerX != now.centerX || was.centerZ != now.centerZ { return "Move “\(now.name)”" }
                if was.radius != now.radius { return "Resize “\(now.name)”" }
                if was.colorHex != now.colorHex { return "Recolor “\(now.name)”" }
                if was.members != now.members { return "Move Files" }
                if was.rule != now.rule { return "Change Rule of “\(now.name)”" }
                if was.enabled != now.enabled { return now.enabled ? "Turn On “\(now.name)”" : "Turn Off “\(now.name)”" }
                if was.order != now.order { return "Reorder Slabs" }
            }
            if !changed.isEmpty, changed.allSatisfy({ $0.order != bSlabs[$0.id]?.order }) { return "Reorder Slabs" }
        }
        let movedKeys = Set(bo.plateOffsets.keys).union(ao.plateOffsets.keys).filter { bo.plateOffsets[$0] != ao.plateOffsets[$0] }
        if movedKeys.count == 1, ao == { var o = bo; o.plateOffsets = ao.plateOffsets; return o }() {
            return "Move “\(islandName(movedKeys.first!))”"
        }
        let turned = Set(bo.plateRotations.keys).union(ao.plateRotations.keys).filter { bo.plateRotations[$0] != ao.plateRotations[$0] }
        if turned.count == 1, ao == { var o = bo; o.plateRotations = ao.plateRotations; return o }() {
            return "Turn “\(islandName(turned.first!))”"
        }
        if bo != ao {
            if bo.basePins != ao.basePins { return "Move Files" }
            if !movedKeys.isEmpty || !turned.isEmpty { return "Move Islands" }
            return "Change Layout"
        }
        if b.legend != a.legend { return "Change Style" }
        if b.notes != a.notes { return "Edit Note" }
        if b.sprays != a.sprays { return "Mark Files" }
        return "Change"
    }
}

/// The model's side: noticing changes, naming them, undoing and redoing.
extension AppModel: AppEventListener {
    /// Starts noticing the work's changes (once, at init). Changes within one run-loop turn coalesce into one step.
    func startBoardHistory() {
        historyBaseline = authoredState
        AppEvents.shared.listen(self)
        historyWatch = authoredChanged
            .sink { [weak self] _ in self?.scheduleHistoryFlush() }
    }

    private func scheduleHistoryFlush() {
        guard !historyFlushPending else { return }
        historyFlushPending = true
        DispatchQueue.main.async { [weak self] in self?.flushHistory() }
    }

    /// Records what changed since the last step, as one step. `name`/`author` name it; otherwise the difference does.
    func flushHistory(name: String? = nil, author: String? = nil) {
        historyFlushPending = false
        let now = authoredState
        guard now != historyBaseline else { return }
        let before = historyBaseline
        historyBaseline = now
        let step = BoardHistory.Step(name: name ?? BoardHistory.describe(before: before, after: now, islandName: islandDisplayName),
                                     author: author ?? AppEvents.shared.actingAgent, before: before, after: now)
        boardHistory.record(step)
    }

    @discardableResult
    func undoBoard() -> Bool {
        flushHistory()   // a change still settling is a step first
        guard let step = boardHistory.popUndo() else { return false }
        historyBaseline = step.before
        restoreAuthored(step.before)
        return true
    }

    @discardableResult
    func redoBoard() -> Bool {
        flushHistory()
        guard let step = boardHistory.popRedo() else { return false }
        historyBaseline = step.after
        restoreAuthored(step.after)
        return true
    }

    var undoMenuTitle: String { boardHistory.undoSteps.last.map { "Undo \($0.title)" } ?? "Undo" }
    var redoMenuTitle: String { boardHistory.redoSteps.last.map { "Redo \($0.title)" } ?? "Redo" }

    // AppEventListener: a load or a file pulled from disk is not a step; it clears the history.
    func appEvent(_ event: AppEvents.Event) {}
    func workWillChangeByApp() { flushHistory() }
    func workDidChangeByApp() {
        boardHistory.clear()
        historyBaseline = authoredState
        historyFlushPending = false
    }
}

// MARK: - the board's Edit menu (C1)

extension AppModel: BoardEditing {
    /// ⌘A: every glyph on the board in this view — files, or the functions in them.
    func selectAllOnBoard() {
        let files = (displayRepo ?? repo)?.files.map(\.path) ?? []
        selection = viewMode == .function
            ? Set(files.flatMap { (functionsByFile[$0] ?? []).map { NodeID.function($0.id) } })
            : Set(files.map(NodeID.file))
    }

    /// ⌘C: the selection as text — repo paths one per line, a function as `path:line name` — or the island in focus.
    func boardSelectionText() -> String? {
        let fns = Dictionary(functionsByFile.values.joined().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let lines = selection.sorted().compactMap { id -> String? in
            if let p = NodeID.filePath(id) { return p }
            if let f = NodeID.functionID(id).flatMap({ fns[$0] }) { return "\(f.filePath):\(f.startLine) \(f.name)" }
            return nil
        }
        if !lines.isEmpty { return lines.joined(separator: "\n") }
        return activePlateModule.map(islandDisplayName)
    }

    /// Delete removes the slab in focus from the layout — an undoable step. Files are never touched.
    var canDeleteOnBoard: Bool { activePlateModule?.isSlabKey == true }
    func deleteOnBoard() {
        guard let id = activePlateModule, id.isSlabKey else { return }
        deleteSlab(id)
    }
}
