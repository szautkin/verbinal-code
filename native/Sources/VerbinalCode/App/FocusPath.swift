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
    var dissectPose: Camera.Pose? = nil   // where the camera was when it was dissected (putting it back flies there)
    var openedForDissect = false          // dissecting opened it (a super-shape / bare slab): putting it back closes it

    /// What the breadcrumb shows, outermost first — the world, the island, "Dissected" while it is, then each district.
    /// Every crumb is one step out from the one after it, so clicking crumb `i` of `n` steps out `n - 1 - i` times.
    struct Crumb: Equatable { enum Kind { case world, island, dissected, district }; let kind: Kind; let name: String }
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

    /// The island dissected now — the stage (the renderer recedes the rest) — or nil.
    var dissectedIsland: String? { focusPath.first.flatMap { $0.dissected ? $0.island : nil } }
    /// The island the build draws taken apart (Dissect ▸ Explode), or nil.
    var explodedIslandForBuild: String? { explodeDissection ? dissectedIsland : nil }

    /// Dissect an island — double-click it, its card's or context menu's Dissect, Return on a focused island,
    /// `dissect_island`: it becomes the stage. The rest of the world recedes, the island opens in place (in Optimized its
    /// super-shapes give way to buildings: the detail goes where you look), a federation reads its files on demand, and
    /// the camera fits it. `explode` takes it apart into its districts (or puts them back) — off until asked (D2).
    @discardableResult
    func dissectIsland(_ id: String, explode: Bool? = nil) -> String {
        if focusPath.first?.island != id { focusIsland(id) }
        while focusPath.count > 1 { focusPath.removeLast() }   // from a district: the island is the stage again
        let name = islandDisplayName(id)
        if focusPath[0].dissected {
            if let explode { setExplodeDissection(explode) }
            return explodeDissection ? "\(name) is dissected, its districts apart" : "\(name) is dissected"
        }
        focusPath[0].dissectPose = boardCamera?.currentPose
        focusPath[0].dissected = true
        focusPath[0].openedForDissect = openIslandForDissect(id)
        explodeDissection = explode ?? false
        enterIsland(id)                 // a federation reads this island's files now (its functions, its calls)
        focusPlate(id, fit: true)       // fit it — and rebuild, so the stage, the detail and the pieces land together
        let files = onBoardIslandFileCounts[id] ?? 0   // memoized per board version
        var said = "dissected \(name) (\(files.formatted()) files)"
        if islandsBeingRead.contains(id) { said += " — reading its files" }
        if explodeDissection { said += ", its districts apart" }
        return said + "; step_out puts it back together"
    }

    /// Put a dissected island back together: the world returns, the island closes again if dissecting opened it, the
    /// pieces go back, and the camera flies back to where it was dissected. It stays focused.
    private func undissect() {
        guard var step = focusPath.first, step.dissected else { return }
        while focusPath.count > 1 { focusPath.removeLast() }
        step.dissected = false
        explodeDissection = false
        if step.openedForDissect { closeIslandAfterDissect(step.island) }
        step.openedForDissect = false
        let pose = step.dissectPose
        step.dissectPose = nil
        focusPath[0] = step
        sceneVersion += 1
        flyBack(to: pose)
    }

    /// Return on the board: one level in — a focused island is dissected. false: nothing to go into (the key is free).
    func stepIn() -> Bool {
        guard let step = focusPath.last, step.level == .island, !step.dissected, basesMode else { return false }
        dissectIsland(step.island)
        return true
    }

    /// The breadcrumb's crumbs (FocusStep.Crumb).
    var focusCrumbs: [FocusStep.Crumb] {
        guard let first = focusPath.first else { return [] }
        var out: [FocusStep.Crumb] = [.init(kind: .world, name: "World"), .init(kind: .island, name: first.name)]
        if first.dissected { out.append(.init(kind: .dissected, name: "Dissected")) }
        for d in focusPath.dropFirst() { out.append(.init(kind: .district, name: d.name)) }
        return out
    }
    /// Go to crumb `i`: step out until it is the last one.
    func goToCrumb(_ i: Int) {
        let n = focusCrumbs.count
        guard i >= 0, i < n - 1 else { return }
        for _ in 0..<(n - 1 - i) { stepOut() }
    }

    /// Step out one level (Esc, `step_out`): back to the island from a district, back together from dissected, back to
    /// the world from an island — the camera flies to where that level was entered. Returns what happened, in words.
    @discardableResult
    func stepOut() -> String {
        if focusPath.count == 1, focusPath[0].dissected {
            undissect()
            return "put \(focusPath[0].name) back together"
        }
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

    /// Step out all the way to the world.
    func stepOutToWorld() { while !focusPath.isEmpty { stepOut() } }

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
            if s.dissected {
                d["exploded"] = explodeDissection
                if islandsBeingRead.contains(s.island) { d["reading"] = true }
            }
            return d
        }
    }
}
