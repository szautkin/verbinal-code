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

/// A drill-down's place, by folder, carried across a reload of the same repository (`carryFocus` / `restoreFocus`).
struct FocusCarry: Equatable {
    let anchor: String              // the deepest district's folder, or the folder the island's files are in
    let place: String               // its name, as the breadcrumb showed it
    let islandDissected: Bool
    let islandExploded: Bool
    let districtDissected: Bool?    // nil: the place was the island itself
    let districtExploded: Bool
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
    var dissected = false       // it is the stage: an island (Phase 4), or a district one level down (the rest folds away)
    var exploded = false        // a district's own folders apart (Explode); an island's is `explodeDissection`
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
    /// The district that is the stage now — the deepest one dissected — or nil (the island is, or nothing is).
    var stageDistrict: String? { focusPath.dropFirst().last(where: \.dissected)?.path }
    /// The island the build draws taken apart (Dissect ▸ Explode), or nil.
    var explodedIslandForBuild: String? { explodeDissection ? dissectedIsland : nil }
    /// The districts taken apart in turn, outermost first (each inside the one before).
    var explodeChainForBuild: [String] {
        explodedIslandForBuild == nil ? [] : focusPath.dropFirst().filter(\.exploded).compactMap(\.path)
    }
    /// Whether the stage — the dissected district, else the dissected island — is taken apart (the breadcrumb's Explode).
    var explodeAtStage: Bool { focusPath.dropFirst().last(where: \.dissected)?.exploded ?? explodeDissection }
    /// Where the dissected island's districts are pickable as footprints: the island's own (`""`) while it is whole, a
    /// focused district's while that one is whole. Taken apart, the pieces' own plates pick instead.
    var districtPicksForBuild: (island: String, scope: String)? {
        guard let island = dissectedIsland, let last = focusPath.last else { return nil }
        if last.level == .island { return explodeDissection ? nil : (island, "") }
        return last.exploded ? nil : (island, last.path ?? "")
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

    /// Dissect a district — double-click it, its menu's Dissect, Return, `focus_district(dissect: true)`: what dissecting an
    /// island does, one level down (the user, 2026-12-10: "why we cannot dissect and explode even deeper?"). It becomes
    /// the stage — the rest of the island folds away as the world did, and the camera fits it — standing on its own
    /// piece (every level around it is set apart). `explode` takes it apart into its own folders, as the breadcrumb's
    /// Explode does; inside it, the same again, as deep as there are folders.
    @discardableResult
    func dissectDistrict(island: String, path: String, explode: Bool? = nil) -> String {
        focusDistrict(island: island, path: path)
        guard let i = focusPath.lastIndex(where: { $0.path == path }) else { return "\(path) is not on \(islandDisplayName(island))" }
        let name = focusPath[i].name
        if focusPath[i].dissected {
            if let explode { return setExplodeAtStage(explode) }
            return focusPath[i].exploded ? "\(name) is dissected, its folders apart" : "\(name) is dissected"
        }
        let chainBefore = explodeChainForBuild
        // On its own piece: the island and every district around it apart — each a stage one step out, so stepping out
        // walks back through them, level by level.
        explodeDissection = true
        for j in 1..<i { focusPath[j].dissected = true; focusPath[j].exploded = true }
        focusPath[i].dissectPose = boardCamera?.currentPose
        focusPath[i].dissected = true
        var said = "dissected \(name) (\((focusPath[i].summary?.files ?? 0).formatted()) files) — the rest of "
            + "\(islandDisplayName(island)) is off the stage"
        if explode == true {
            if districtHasFolders(island: island, path: path) { focusPath[i].exploded = true; said += ", its folders apart" }
            else { said += "; it has no folders to take apart" }
        }
        sceneVersion += 1
        frameDistrict(path, afterRebuild: chainBefore != explodeChainForBuild)
        return said + "; step_out puts it back"
    }

    /// Explode at the stage — the breadcrumb's Explode / Apart, a district's menu, `focus_district(explode:)`: the dissected
    /// district's folders apart, each on its own plate, or back together; the island's districts when the island is the
    /// stage. Only what has folders comes apart: anything else says so rather than claim it did.
    @discardableResult
    func setExplodeAtStage(_ on: Bool) -> String {
        guard let i = focusPath.indices.dropFirst().last(where: { focusPath[$0].dissected }), let path = focusPath[i].path else {
            setExplodeDissection(on)
            let name = dissectedIsland.map(islandDisplayName) ?? "the island"
            return on ? "\(name) is dissected, its districts apart" : "\(name) is dissected, back together"
        }
        let name = focusPath[i].name
        guard focusPath[i].exploded != on else { return on ? "\(name)'s folders are apart" : "\(name) is together" }
        if on, !districtHasFolders(island: focusPath[i].island, path: path) {
            let n = focusPath[i].summary?.files ?? 0
            flashInfo("\(name) has no folders to take apart — its \(n.formatted()) files are all in it")
            return "\(name) has no folders to take apart — its \(n.formatted()) files are all in it"
        }
        while focusPath.count > i + 1 { focusPath.removeLast() }   // what was focused inside it goes with its pieces
        focusPath[i].exploded = on
        sceneVersion += 1
        frameDistrict(path, afterRebuild: true)
        return on ? "took \(name) apart into its folders; step_out puts it back" : "put \(name)'s folders back together"
    }

    /// Whether a district has folders of its own to come apart into.
    func districtHasFolders(island: String, path: String) -> Bool {
        Set(DissectLayout.districts(of: districtFiles(island: island, path: path).map(\.path)).values).count > 1
    }

    /// Fly to fit a district: now, from the board on screen — or, when the rebuild under way moves it, once it lands.
    /// All of it as drawn: taken apart, a district has no plate of its own — its pieces are it.
    private func frameDistrict(_ path: String, afterRebuild: Bool) {
        if afterRebuild { pendingDistrictFrame = path; return }
        pendingDistrictFrame = nil
        guard let box = boardRenderProxy?.districtExtent(path), let cam = boardCamera else {
            pendingDistrictFrame = path; return
        }
        let pose = stageFitPose(boxMin: box.min, boxMax: box.max, camera: cam)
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
        focusPath[i].exploded = false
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

    /// Return on the board: one level in — a focused island or district is dissected. false: nothing to go into (the key
    /// is free).
    func stepIn() -> Bool {
        guard let step = focusPath.last, !step.dissected, basesMode else { return false }
        if step.level == .district, let p = step.path { dissectDistrict(island: step.island, path: p) } else { dissectIsland(step.island) }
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
        pendingRestore = nil
        guard pendingDissect != nil else { return }
        pendingDissect = nil
        if buildProgress?.phase == .islandRead { buildProgress = nil }
    }

    // MARK: keeping the place across a reload

    /// The drill-down by FOLDER, not by island: an island's key belongs to one map (the 6,000-file map's `app_list` is a
    /// folder of `ash` on the whole repo's), a folder's path to every map.
    func carryFocus() -> FocusCarry? {
        guard let first = focusPath.first else { return nil }
        let district = focusPath.last { $0.level == .district }
        guard let anchor = district?.path ?? islandFolder(first.island) else { return nil }
        return FocusCarry(anchor: anchor, place: district?.name ?? first.name, islandDissected: first.dissected,
                          islandExploded: explodeDissection, districtDissected: district?.dissected,
                          districtExploded: district?.exploded ?? false)
    }

    /// The folder all of an island's files are in (nil: none — an island inferred from coupling spans folders).
    func islandFolder(_ id: String) -> String? {
        var prefix: [Substring]?
        for (path, key) in baseKeyByFile where key == id {
            let dirs = path.split(separator: "/").dropLast()
            prefix = prefix.map { p in Array(p.prefix(zip(p, dirs).prefix { $0 == $1 }.count)) } ?? Array(dirs)
            if prefix?.isEmpty == true { return nil }
        }
        return prefix.map { $0.joined(separator: "/") }
    }

    /// The island holding most of a folder's files now (ties by key: the same answer every time).
    func islandHolding(_ folder: String) -> String? {
        var n: [String: Int] = [:]
        let inner = folder + "/"
        for (path, key) in baseKeyByFile where path.hasPrefix(inner) { n[key, default: 0] += 1 }
        return n.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
    }

    /// Back to a carried place on the map as it is now: the island that holds its folder, then the districts from that
    /// island's root down to it — each the same level in as before (dissected, apart). Through the usual verbs, so an
    /// island still to read is read first and opens once (the rest follows when it does). A place that left the board
    /// (its files aren't among those shown) is the world, and the board says so.
    func restoreFocus(_ c: FocusCarry) {
        guard let island = islandHolding(c.anchor) else {
            flashInfo("\(c.place) isn't among the files shown now — back to the world")
            return
        }
        var chain: [String] = []
        var at: String?
        for _ in 0..<32 {   // the folders from the island's root down to the place (as deep as districts reach it)
            let next = districts(island: island, path: at).map(\.path).first { p in
                !p.hasSuffix("·rest") && !p.hasSuffix("·files") && (c.anchor == p || c.anchor.hasPrefix(p + "/"))
            }
            guard let next else { break }
            chain.append(next)
            if next == c.anchor { break }
            at = next
        }
        // How far in the place itself was: a district's own levels, or (its island now a district) the island's.
        let dissect = c.districtDissected ?? c.islandDissected
        let explode = c.districtDissected != nil ? c.districtExploded : c.islandExploded
        if chain.isEmpty {   // the place is an island here: as far in as the place was
            if dissect { dissectIsland(island, explode: explode) } else { focusIsland(island) }
        } else {
            dissectIsland(island, explode: c.districtDissected != nil ? c.islandExploded : false)
            let rest = (island: island, chain: chain, dissect: dissect, explode: explode)
            if pendingDissect?.island == island { pendingRestore = rest } else { continueRestore(rest) }
        }
        // Say where the place is now (its island may have changed: app_list's views are on ash with every file).
        if pendingDissect?.island == island {
            flashInfo("Reading \(islandDisplayName(island)), then back to \(c.place)")
        } else if !focusPath.isEmpty {
            flashInfo("Kept your place: " + focusPath.map(\.name).joined(separator: " › "))
        }
    }

    /// The districts of a carried place, once its island is the stage: in through each, the last as far as before.
    func continueRestore(_ r: (island: String, chain: [String], dissect: Bool, explode: Bool)) {
        guard dissectedIsland == r.island, let last = r.chain.last else { return }
        for p in r.chain.dropLast() { focusDistrict(island: r.island, path: p) }
        if r.dissect { dissectDistrict(island: r.island, path: last, explode: r.explode) } else { focusDistrict(island: r.island, path: last) }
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
            if s.dissected, s.level == .district { d["exploded"] = s.exploded }
            if let p = s.path, districtsBeingRead.contains(p) { d["reading"] = true }
            if let sum = s.summary {
                d["files"] = sum.files; d["loc"] = sum.loc; d["landmarks"] = sum.landmarks; d["changed"] = sum.changed
            }
            return d
        }
    }
}
