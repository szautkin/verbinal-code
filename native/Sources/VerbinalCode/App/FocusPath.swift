// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import QuartzCore

/// A district's numbers, for the breadcrumb and the assistants: its files, its lines, its three biggest files (the
/// landmarks) and how many of them git says changed.
struct DistrictSummary: Equatable {
    let files: Int
    let loc: Int
    let landmarks: [String]
    let changed: Int
}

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
    var summary: DistrictSummary? = nil   // a district's numbers, counted once when it is focused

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
        // Another island's stage is taken down first — never left opened in detail behind the new focus (a connection
        // row, the Bases panel or `focus_base` while dissected replaced the path and kept the old island open).
        if dissectedIsland != id { takeDownStage() }
        if let p = pendingDissect, p.island != id { cancelPendingDissect() }
        let pose = boardCamera?.currentPose
        let worldPose = focusPath.first?.returnPose ?? pose   // focusing a neighbour keeps the way back to the world
        focusPlate(id, fit: true)
        selection = [id]
        selectedFunction = nil; selectedFocusID = id
        rightTab = .slabs
        focusPath = [FocusStep(level: .island, island: id, path: nil, name: islandDisplayName(id), returnPose: worldPose)]
    }

    /// The district focused now (the last level, when it is one), or nil.
    var focusedDistrict: String? { focusPath.last.flatMap { $0.level == .district ? $0.path : nil } }

    /// The island dissected now — the stage (the renderer recedes the rest) — or nil.
    var dissectedIsland: String? { focusPath.first.flatMap { $0.dissected ? $0.island : nil } }
    /// The island the build draws taken apart (Dissect ▸ Explode), or nil.
    var explodedIslandForBuild: String? { explodeDissection ? dissectedIsland : nil }
    /// The districts taken apart in turn, outermost first (each inside the one before).
    var explodeChainForBuild: [String] {
        explodedIslandForBuild == nil ? [] : focusPath.dropFirst().filter(\.dissected).compactMap(\.path)
    }
    /// Where the dissected island's districts are pickable as footprints: the island's own (`""`) while it is whole, a
    /// focused district's while that one is whole. Taken apart, the pieces' own plates pick instead.
    var districtPicksForBuild: (island: String, scope: String)? {
        guard let island = dissectedIsland, let last = focusPath.last else { return nil }
        if last.level == .island { return explodeDissection ? nil : (island, "") }
        return last.dissected ? nil : (island, last.path ?? "")
    }

    /// Focus a district of the dissected island — click a piece or a neighbourhood, `focus_district`: the camera fits
    /// it, its siblings recede with the rest, the breadcrumb gains it and says its numbers. A district inside the one
    /// focused goes one level deeper; any other replaces it.
    @discardableResult
    func focusDistrict(island: String, path: String) -> String {
        if dissectedIsland != island { dissectIsland(island) }
        let chainBefore = explodeChainForBuild
        while let last = focusPath.last, last.level == .district, let lp = last.path, lp != path, !path.hasPrefix(lp + "/") {
            focusPath.removeLast()
        }
        let name = DissectLayout.name(ofPiece: path, folders: 0)
        if focusPath.last?.path != path {
            let summary = districtSummary(island: island, path: path)
            focusPath.append(FocusStep(level: .district, island: island, path: path, name: name,
                                       returnPose: boardCamera?.currentPose, summary: summary))
        }
        selection = []; selectedFunction = nil
        readDistrictOnDemand(island: island, path: path)
        frameDistrict(path, afterRebuild: chainBefore != explodeChainForBuild)
        sceneVersion += 1   // its own neighbourhoods become pickable (and a sibling taken apart goes back)
        let n = focusPath.last?.summary?.files ?? 0
        return "focused \(name) (\(n.formatted()) files) on \(islandDisplayName(island)); step_out goes back"
    }

    /// Dissect a district — double-click it, `focus_district(dissect: true)`: it is taken apart into its own folders, each
    /// on its own plate (the island's districts are set apart too, if they weren't).
    @discardableResult
    func dissectDistrict(island: String, path: String) -> String {
        focusDistrict(island: island, path: path)
        let name = DissectLayout.name(ofPiece: path, folders: 0)
        guard let i = focusPath.lastIndex(where: { $0.path == path }), !focusPath[i].dissected else { return "\(name) is apart" }
        // Only what has folders of its own comes apart; say so rather than claim it did (and keep it whole).
        let pieces = Set(DissectLayout.districts(of: districtFiles(island: island, path: path).map(\.path)).values)
        guard pieces.count > 1 else {
            let n = focusPath[i].summary?.files ?? 0
            flashInfo("\(name) has no folders to take apart — its \(n.formatted()) files are all in it")
            return "\(name) has no folders to take apart — its \(n.formatted()) files are all in it; focused it"
        }
        focusPath[i].dissectPose = boardCamera?.currentPose
        focusPath[i].dissected = true
        explodeDissection = true
        sceneVersion += 1
        frameDistrict(path, afterRebuild: true)
        return "took \(focusPath[i].name) apart into its folders; step_out puts it back"
    }

    /// Fly to fit a district: now, from the board on screen — or, when the rebuild under way moves it, once it lands.
    private func frameDistrict(_ path: String, afterRebuild: Bool) {
        if afterRebuild { pendingDistrictFrame = path; return }
        pendingDistrictFrame = nil
        guard let box = boardRenderProxy?.focusBox(forID: NodeID.dir(path)), let cam = boardCamera else {
            pendingDistrictFrame = path; return
        }
        let vs = boardView?.bounds.size
        let aspect: Float = (vs.map { $0.height > 1 ? Float($0.width / $0.height) : 1.45 }) ?? 1.45
        let pose = cam.elementFramePose(boxMin: box.mn, boxMax: box.mx + SIMD3(0, 4, 0), aspect: aspect)
        cam.flyTo(target: pose.target, distance: pose.distance, duration: 0.55, now: CACurrentMediaTime())
    }

    /// A district's numbers (once, when it is focused): a pass over the repository's files.
    func districtSummary(island: String, path: String) -> DistrictSummary {
        let keyOf = baseKeyByFile
        var files = 0, loc = 0
        var top: [(String, Int)] = []
        for f in (displayRepo ?? repo)?.files ?? [] where f.path.hasPrefix(path + "/") && keyOf[f.path] == island {
            files += 1; loc += f.loc
            if top.count < 3 || f.loc > top[top.count - 1].1 {
                top.append((f.path, f.loc)); top.sort { $0.1 > $1.1 }
                if top.count > 3 { top.removeLast() }
            }
        }
        let changed = gitWorking.files.keys.reduce(0) { $1.hasPrefix(path + "/") && keyOf[$1] == island ? $0 + 1 : $0 }
        return DistrictSummary(files: files, loc: loc, landmarks: top.map(\.0), changed: changed)
    }

    /// The districts of a folder on an island (`path` nil: the island's own) — what `list_districts` answers.
    /// The files of `island` inside folder `path` (nil: all of it).
    func districtFiles(island: String, path: String?) -> [FileEntry] {
        let keyOf = baseKeyByFile
        return ((displayRepo ?? repo)?.files ?? []).filter { f in
            keyOf[f.path] == island && (path.map { f.path.hasPrefix($0 + "/") } ?? true)
        }
    }

    /// The districts of a folder on an island (`path` nil: the island's own) — what `list_districts` answers. Includes
    /// the groups that are not folders (`…/·files`, `…/·rest`): callers that offer them as places leave those out.
    func districts(island: String, path: String?) -> [(path: String, name: String, files: Int, loc: Int)] {
        let all = districtFiles(island: island, path: path)
        let of = DissectLayout.districts(of: all.map(\.path))
        var acc: [String: (Int, Int)] = [:]
        for f in all { if let d = of[f.path] { acc[d, default: (0, 0)].0 += 1; acc[d, default: (0, 0)].1 += f.loc } }
        return acc.map { ($0.key, DissectLayout.name(ofPiece: $0.key, folders: 0), $0.value.0, $0.value.1) }
            .sorted { $0.files != $1.files ? $0.files > $1.files : $0.path < $1.path }
    }

    /// Dissect an island — double-click it, its card's or context menu's Dissect, Return on a focused island,
    /// `dissect_island`: it becomes the stage. The rest of the world recedes, the island opens in place (in Optimized its
    /// super-shapes give way to buildings: the detail goes where you look), a federation reads its files on demand, and
    /// the camera fits it. `explode` takes it apart into its districts (or puts them back) — off until asked (D2).
    @discardableResult
    func dissectIsland(_ id: String, explode: Bool? = nil) -> String {
        if focusPath.first?.island != id { focusIsland(id) }
        // An island whose files aren't read yet is READ FIRST, with its progress on screen, and opens as the stage when
        // it is ready — drawn once, not half-drawn then redrawn while the analysis runs (the user, 2026-12-09).
        if needsReadBeforeStage(id) {
            pendingDissect = (id, explode)
            enterIsland(id)
            let n = onBoardIslandFileCounts[id] ?? 0
            return "reading \(islandDisplayName(id)) (\(n.formatted()) files) — it opens when it is read; step_out cancels"
        }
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

    /// Whether `id` must be read before it can be the stage: a federation's island nobody has read, small enough to read
    /// whole (a bigger one opens straight away — its districts are read when focused).
    func needsReadBeforeStage(_ id: String) -> Bool {
        guard usesStructuralPartition, callGraphOff, !analyzedIslands.contains(id) else { return false }
        let n = onBoardIslandFileCounts[id] ?? 0
        return n > 0 && !Analyzer.skipsCallGraph(fileCount: n, limit: callGraphFileLimit)
    }

    /// Put the dissected district at the end of the path back together (it stays focused).
    private func undissectDistrict() {
        guard let i = focusPath.indices.last, focusPath[i].level == .district, focusPath[i].dissected else { return }
        focusPath[i].dissected = false
        let pose = focusPath[i].dissectPose
        focusPath[i].dissectPose = nil
        sceneVersion += 1
        flyBack(to: pose)
    }

    /// Put a dissected island back together: the world returns, the island closes again if dissecting opened it, the
    /// pieces go back, and the camera flies back to where it was dissected. It stays focused.
    private func undissect() {
        guard var step = focusPath.first, step.dissected else { return }
        while focusPath.count > 1 { focusPath.removeLast() }
        step.dissected = false
        closeStage(step)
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
        for d in focusPath.dropFirst() {
            out.append(.init(kind: .district, name: d.name))
            if d.dissected { out.append(.init(kind: .dissected, name: "")) }   // a district apart: the scissors alone
        }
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
        if let p = pendingDissect {   // still reading: stepping out calls the dissect off (the read itself is kept)
            cancelPendingDissect()
            return "stopped opening \(islandDisplayName(p.island))"
        }
        if let last = focusPath.last, last.dissected {
            if last.level == .district { undissectDistrict() } else { undissect() }
            return "put \(last.name) back together"
        }
        guard let leaving = focusPath.popLast() else { return "already at the world" }
        if let outer = focusPath.last {
            if leaving.level == .district { sceneVersion += 1 }   // the outer level's neighbourhoods are pickable again
            selection = outer.level == .island ? [outer.island] : []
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

    /// Leave every level at once, back to the world — putting a dissected island back together on the way (closing what
    /// its dissect opened). Every reset goes through here: one that set the path to `[]` left the island opened in detail
    /// among the simplified world (the user, 2026-12-09, after a click on the water).
    func leaveFocus() {
        cancelPendingDissect()
        guard !focusPath.isEmpty else { return }
        takeDownStage()
        focusPath = []
    }

    /// Whether a stage is up, or on its way (being read): the water and a reset then deselect and cancel modes only —
    /// leaving it is the breadcrumb, Esc, a double-click on the water, or step out (NN/g: a clearly marked exit; a stray
    /// click is a slip, and must not throw away the stage).
    var onStage: Bool { dissectedIsland != nil || pendingDissect != nil }

    /// Put the dissected island back together where the camera is (a new focus, or leaving, frames for itself).
    private func takeDownStage() {
        guard let step = focusPath.first, step.dissected else { return }
        closeStage(step)
        focusPath[0].dissected = false; focusPath[0].openedForDissect = false; focusPath[0].dissectPose = nil
        sceneVersion += 1
    }

    /// What an island leaves behind when it stops being the stage: nothing open. Its pieces go back together, what its
    /// dissect opened closes — and, in the simplified world, every shape opened in place on the stage closes too
    /// (the user, 2026-12-09: android_webview stayed in detail among the simplified islands).
    private func closeStage(_ step: FocusStep) {
        explodeDissection = false
        if step.openedForDissect { closeIslandAfterDissect(step.island) }
        if worldIsSimplified, hasUngroupedClusters(inIsland: step.island) { regroupAllClusters(inIsland: step.island) }
    }

    private func cancelPendingDissect() {
        guard pendingDissect != nil else { return }
        pendingDissect = nil
        if buildProgress?.phase == .islandRead { buildProgress = nil }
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
            if s.dissected, s.level == .island {
                d["exploded"] = explodeDissection
                if islandsBeingRead.contains(s.island) { d["reading"] = true }
            }
            if let p = s.path, districtsBeingRead.contains(p) { d["reading"] = true }
            if let sum = s.summary {
                d["files"] = sum.files; d["loc"] = sum.loc; d["landmarks"] = sum.landmarks; d["changed"] = sum.changed
            }
            return d
        }
    }
}
