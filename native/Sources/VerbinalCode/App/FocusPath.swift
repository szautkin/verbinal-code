// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import QuartzCore

/// One level of the drill-down into the board — the world, then an island, then (by later phases) the island dissected
/// and a district inside it. Each level remembers the camera pose it was entered from, so stepping out flies back there
/// (Norman: a way back from every place you can go; NN/g #3, user control and freedom).
struct FocusStep: Equatable {
    enum Level: String { case island, district }
    let level: Level
    let island: String          // the island's key (base:… / slab:…)
    let path: String?           // a district's folder (`.district`)
    let name: String
    var dissected = false       // the island is the stage (Phase 4)
    let returnPose: Camera.Pose?
}

extension AppModel {
    /// Focus an island — the island click, its card's Focus, `focus_base`: the camera FITS it, the other islands dim, its
    /// row opens in the Slabs panel and the breadcrumb reads "World › name". The island itself is selected (its plate is
    /// lit), not its files: selecting 254,893 files to say "this one" painted the island over (D4) — "Show files" in its
    /// card, ⇧-click, or `focus_base(files: true)` select them when that is what's wanted.
    func focusIsland(_ id: String) {
        let pose = boardCamera?.currentPose
        let worldPose = focusPath.first?.returnPose ?? pose   // focusing a neighbour keeps the way back to the world
        focusPlate(id, fit: true)
        selection = [id]
        selectedFunction = nil; selectedFocusID = id
        rightTab = .slabs
        focusPath = [FocusStep(level: .island, island: id, path: nil, name: islandDisplayName(id), returnPose: worldPose)]
    }

    /// Step out one level (Esc, `step_out`): back to the island from a district, back to the world from an island — the
    /// camera flies to where that level was entered. Returns what happened, in words.
    @discardableResult
    func stepOut() -> String {
        guard let leaving = focusPath.popLast() else { return "already at the world" }
        if let outer = focusPath.last {
            focusPlate(outer.island, fit: false)
            selection = [outer.path.map { "dir:" + $0 } ?? outer.island]
            flyBack(to: leaving.returnPose)
            return "back to \(outer.name)"
        }
        activePlateModule = nil
        selection = []; selectedFocusID = nil
        flyBack(to: leaving.returnPose)
        return "back to the world"
    }

    /// Fly to where a level was entered. When that is the camera's own last remembered spot (the focus flight pushed
    /// it), take it off the history too, so a later B doesn't fly to the same place a second time.
    private func flyBack(to pose: Camera.Pose?) {
        guard let pose, let cam = boardCamera else { return }
        let now = CACurrentMediaTime()
        if cam.backStack.last == pose { cam.goBack(now: now) } else { cam.flyTo(pose, now: now) }
    }

    /// Step out to the breadcrumb segment at `depth` (0 = the world).
    func stepOut(toDepth depth: Int) {
        while focusPath.count > max(0, depth) { stepOut() }
    }

    /// Esc on the board: a tool mode or a gesture in progress is cancelled first, as always; otherwise a focus steps out
    /// one level; at the world it clears the selection.
    func escapePressed() {
        let busy = moveMode || rotateMode || resizeMode || fileDragActive || blueprintWiringFrom != nil
            || blueprintEditingEdge != nil || blueprintCustomizeTarget != nil || blueprintLabelPrompt != nil
        if !busy, !focusPath.isEmpty { stepOut(); return }
        clearAllInteraction()
    }

    /// The breadcrumb, for get_current_view and the MCP answers: each level, outermost first.
    var focusDescription: [[String: Any]] {
        focusPath.map { s in
            var d: [String: Any] = ["level": s.level.rawValue, "island": s.island, "name": s.name, "dissected": s.dissected]
            if let p = s.path { d["path"] = p }
            return d
        }
    }
}
