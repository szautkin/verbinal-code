// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

/// Which layer the board shows (spec 06 §2): the planned parts alone, the code alone, or the two converged.
enum BlueprintLayer: String, CaseIterable, Sendable { case blueprint, both, code }

/// What a planned part looks like on its slab while no code stands there (R2/R16): its role's silhouette as a ghost.
struct BlueprintShell: Equatable {
    var shape: ShapeClass
    var color: SIMD3<Float>
    var building: Bool
}

/// The model's side of Blueprint Mode: the roles it can use, applying an edit (the graph, its slabs, its file — one
/// change), reading the file when the repository opens or the file changes on disk, and what the board draws.
extension AppModel {
    /// The roles this repository's blueprint can use — built in, the person's own, the project's.
    var shapeCatalog: ShapeCatalog {
        if let c = shapeCatalogCache, c.root == repo?.root { return c.catalog }
        let c = ShapeCatalog.load(root: repo?.root)
        shapeCatalogCache = (repo?.root, c)
        return c
    }
    func reloadShapeCatalog() { shapeCatalogCache = nil }

    var blueprintDiagnostics: [BlueprintDiagnostic] { blueprint.map { BlueprintLinter.lint($0, catalog: shapeCatalog) } ?? [] }

    /// One edit to the blueprint: the graph, then its slabs on the board (projected), then its file (by `blueprint`'s
    /// observer). Its parts are slabs, so the board shows islands.
    func applyBlueprint(_ g: BlueprintGraph?) {
        if g != nil, !basesMode { setBasesMode(true) }
        // A blueprint started in this repository: its compiled specs (spec/) are the plan's projection, not code — skipped
        // from the board as part of the same change, unless the person already decided about that folder.
        if blueprint == nil, g != nil, !overlay.excludedDirs.contains(SpecFiles.folder), !overlay.includedDirs.contains(SpecFiles.folder),
           !(repo?.files.contains { $0.path.hasPrefix(SpecFiles.folder + "/") && SpecFiles.state(of: (try? String(contentsOfFile: (repo!.root as NSString).appendingPathComponent($0.path), encoding: .utf8)) ?? "") == .notOurs } ?? false) {
            setDirExcluded(SpecFiles.folder, true)
        }
        blueprint = g?.canonical
        reprojectBlueprint()
    }

    func reprojectBlueprint() {
        let projected = BlueprintProjection.project(blueprint, catalog: shapeCatalog, onto: overlay)
        if projected != overlay { overlay = projected; overlayChanged() }
    }

    /// `blueprint` changed — by an edit, an undo, or the file: rebuild the board, and keep the file in step. A load
    /// never writes back (a hand-formatted file stays as it was written); a blueprint taken back whole removes the
    /// file only while it still holds exactly what this app wrote.
    func blueprintDidChange(from old: BlueprintGraph?) {
        sceneVersion += 1
        guard !blueprintLoading, let root = repo?.root else { return }
        if let g = blueprint {
            do { try BlueprintStore.save(g, root: root) }
            catch { flashInfo("Couldn’t write \(BlueprintStore.path) (\(error.localizedDescription)) — the blueprint stays in the app only.") }
        } else if let old, let ours = try? BlueprintStore.encode(old),
                  let url = RepoPaths.confined(root: root, path: BlueprintStore.path),
                  FileManager.default.contents(atPath: url.path) == ours {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// True when the repo holds at least one real file outside excluded dirs and root dotfiles (like `.gitignore`).
    /// Fresh architecture projects created by `GitInit` have only `.gitignore`, `.verbinal-code/`, and `spec/` — so
    /// defaulting to `.blueprint` keeps a stray `·root` slab from cluttering an empty architecture canvas.
    static func hasUserCodeFiles(_ files: [FileEntry], excludedDirs: Set<String>) -> Bool {
        files.contains { f in
            let p = f.path
            let parts = p.split(separator: "/")
            if parts.contains(where: { $0.hasPrefix(".") }) { return false }
            if excludedDirs.contains(where: { p == $0 || p.hasPrefix($0 + "/") }) { return false }
            return true
        }
    }

    /// Reads `.verbinal-code/architecture.json` (on load, and when it changes on disk): its blueprint is adopted and
    /// projected; a broken file is reported and the blueprint on the board kept (Norman: visible, not silent).
    func loadBlueprintFromRepo(announce: Bool = false) {
        guard let root = repo?.root else { return }
        reloadShapeCatalog()
        let file = BlueprintStore.load(root: root)
        blueprintProblem = file.problem
        if let p = file.problem { flashInfo("The blueprint file can’t be read: \(p)"); return }
        let graph = file.graph?.canonical
        let pickDefaultLayer = {
            guard !announce else { return }
            if graph != nil, let files = self.repo?.files {
                self.blueprintLayer = Self.hasUserCodeFiles(files, excludedDirs: self.overlay.excludedDirs) ? .both : .blueprint
            } else {
                self.blueprintLayer = .both
            }
        }
        guard graph != blueprint else { pickDefaultLayer(); reprojectBlueprint(); return }   // a role's file changed: its colour, its caption
        let adopt = {
            self.blueprintLoading = true
            self.blueprint = graph
            self.blueprintLoading = false
            if !announce {
                self.blueprintWiringFrom = nil
                self.blueprintLabelPrompt = nil
                self.blueprintEditingEdge = nil
                self.boardPointerPoint = nil
            }
            if graph != nil, !self.basesMode { self.setBasesMode(true) }
            pickDefaultLayer()
            self.reprojectBlueprint()
        }
        if announce {
            AppEvents.shared.appChanges("The blueprint (\(BlueprintStore.path)) changed on disk — adopted", tag: "blueprintFileChanged") { adopt() }
        } else {
            adopt()
        }
    }

    /// Each part's lifecycle, its code and its broken rules — the verifier over the live code (per board version).
    var blueprintStates: [String: BlueprintVerifier.State] {
        blueprintStatesMemo.value(at: sceneVersion) {
            guard let g = blueprint else { return [:] }
            let breaks = ruleBreaks().map { b in
                BlueprintVerifier.Break(from: BlueprintProjection.nodeID(ofSlab: b.from) ?? islandDisplayName(b.from),
                                        to: BlueprintProjection.nodeID(ofSlab: b.to) ?? islandDisplayName(b.to),
                                        why: b.rule.flatMap(\.why) ?? "no rule allows it",
                                        files: b.files.prefix(8).map { "\($0.from) → \($0.to)" })
            }
            let part = basesMode ? effectivePartition : nil
            let tests = part.map { BlueprintVerifier.testCounts(keyByFile: $0.keyByFile, edges: directedFileEdges) } ?? [:]
            return BlueprintVerifier.verify(g, fileCount: part?.slabFileCount ?? [:], testCount: tests, breaks: breaks,
                                            lint: BlueprintLinter.lint(g, catalog: shapeCatalog))
        }
    }

    /// Clears `building` on any part whose slab now holds code (Phase 6 / R3) — the ghost has landed.
    /// Runs at the end of live analysis and file-watcher updates, never during History time-travel.
    func clearLandedBlueprintBuilding() {
        guard var g = blueprint, basesMode else { return }
        let counts = effectivePartition.slabFileCount
        var changed = false
        for i in g.nodes.indices where g.nodes[i].building {
            if (counts[BlueprintProjection.slabID(g.nodes[i].id)] ?? 0) > 0 {
                g.nodes[i].building = false
                changed = true
            }
        }
        guard changed else { return }
        blueprint = g.canonical
    }

    /// The ghosts the board draws: a part still planned, or being built (it breathes) — code that stands there is the solid.
    var blueprintShellsForBuild: [String: BlueprintShell] {
        guard let g = blueprint, basesMode, blueprintLayer != .code else { return [:] }
        let catalog = shapeCatalog
        let states = blueprintStates
        var out: [String: BlueprintShell] = [:]
        for n in g.nodes {
            let key = BlueprintProjection.slabID(n.id)
            guard let life = states[n.id]?.lifecycle, life == .planned || life == .building, let role = catalog[n.shapeID] else { continue }
            out[key] = BlueprintShell(shape: role.shapeClass ?? .prism,
                                      color: BoardLayout.parseHexColor(role.color) ?? SIMD3(0.8, 0.8, 0.8),
                                      building: n.building)
        }
        return out
    }

    /// The wires the board draws between parts: from-slab → to-slab, with what travels and what kind of wire it is.
    var blueprintWires: [(edge: BlueprintEdge, kind: BlueprintEdge.Kind, color: String)] {
        guard let g = blueprint, blueprintLayer != .code else { return [] }
        let catalog = shapeCatalog
        return g.edges.compactMap { e in
            guard let from = g.node(e.from), g.node(e.to) != nil else { return nil }
            return (e, catalog.kind(of: e, in: g), catalog[from.shapeID]?.color ?? "#CBD5E1")
        }
    }
}

// MARK: - a new architecture project

extension AppModel {
    /// Creates a new architecture project at `url` and opens it — File ▸ New Architecture Project… and
    /// `init_architecture_project` both come here. `url` is a folder the person pointed at (the Save panel), so the
    /// sandbox lets the app create it; its bookmark is kept like an opened folder's.
    @discardableResult
    func createArchitectureProject(at url: URL, name: String, summary: String, example: Bool) -> Result<GitInit.Result, GitInit.Failure> {
        let result: GitInit.Result
        do {
            result = try GitInit.createProject(at: url.path, name: name, summary: summary,
                                               starter: example ? BlueprintExamples.signup : nil, catalog: ShapeCatalog.load(root: nil))
        } catch let f as GitInit.Failure {
            return .failure(f)
        } catch {
            return .failure(.cannotWrite(error.localizedDescription))
        }
        RepoAccess.rememberBookmark(for: url, root: result.root)
        load(root: result.root, interactive: false)
        AppEvents.shared.post("Started the architecture project \(name)", tag: "blueprintProjectCreated")
        if let w = result.warning { flashInfo("Created “\(name)” — \(w).") }
        return .success(result)
    }
}


// MARK: - authoring by hand (the dock, wiring, the card) — every edit through the same tool path an assistant uses

extension AppModel {
    var blueprintActions: AppActions { AppActions(model: self) }

    /// Next unused human name for a new part of role `shapeID` ("Entry", "Entry 2", …).
    func nextBlueprintPartName(for shapeID: String) -> String {
        let base = shapeCatalog[shapeID]?.displayName ?? shapeID
        let taken = Set(blueprint?.nodes.map(\.name) ?? [])
        var name = base, n = 2
        while taken.contains(name) { name = "\(base) \(n)"; n += 1 }
        return name
    }

    /// The dock: a new part of this role, named for it, its card opened so its intent is the next thing written.
    @discardableResult
    func addBlueprintPart(_ shapeID: String) -> String {
        let name = nextBlueprintPartName(for: shapeID)
        let before = Set(blueprint?.nodes.map(\.id) ?? [])
        let r = blueprintActions.addBlueprintNode(["shapeID": shapeID, "name": name])
        if let added = blueprint?.nodes.first(where: { !before.contains($0.id) }) { blueprintPinRequest = BlueprintProjection.slabID(added.id) }
        return r
    }

    /// 1-click chain building (from a part's `+` handle): add a new part of role `shapeID` directly to the right of
    /// `sourceID` and wire `sourceID → newPart` in one undoable turn, then prompt for what travels on the wire.
    @discardableResult
    func addAndConnectBlueprintPart(from sourceID: String, shapeID: String) -> String {
        guard blueprint?.node(sourceID) != nil else { return ToolOutcome.fail("no part “\(sourceID)”") }
        let name = nextBlueprintPartName(for: shapeID)
        let beforeNodes = Set(blueprint?.nodes.map(\.id) ?? [])
        let addResult = blueprintActions.addBlueprintNode(["shapeID": shapeID, "name": name])
        guard !ToolOutcome.isFailure(addResult),
              let added = blueprint?.nodes.first(where: { !beforeNodes.contains($0.id) }) else {
            if ToolOutcome.isFailure(addResult) { flashInfo(String(addResult.dropFirst(ToolOutcome.failureMark.count))) }
            return addResult
        }
        // Position the newly chained part neatly to the right of its source (nudging into the next lane if occupied).
        let srcSlabID = BlueprintProjection.slabID(sourceID)
        let newSlabID = BlueprintProjection.slabID(added.id)
        if let srcSlab = overlay.slabs.first(where: { $0.id == srcSlabID }),
           let sx = srcSlab.centerX,
           let idx = overlay.slabs.firstIndex(where: { $0.id == newSlabID }) {
            let sz = srcSlab.centerZ ?? 0
            var spot = SIMD2<Float>(sx + BlueprintProjection.spacing, sz)
            let others = overlay.slabs.filter { $0.id != newSlabID && $0.centerX != nil }
            while others.contains(where: { simd_distance(SIMD2($0.centerX!, $0.centerZ ?? 0), spot) < BlueprintProjection.spacing * 0.7 }) {
                spot.y += BlueprintProjection.laneGap
            }
            overlay.slabs[idx].centerX = spot.x
            overlay.slabs[idx].centerZ = spot.y
            overlay.slabs[idx].placed = true
            overlayChanged()
        }
        let wireResult = connectBlueprintPart(from: sourceID, to: added.id)
        selectPicked(.base(newSlabID), additive: false)
        return wireResult
    }

    func startWiring(from nodeID: String) {
        blueprintWiringFrom = nodeID
        blueprintLabelPrompt = nil
        blueprintEditingEdge = nil
    }
    func cancelWiring() { blueprintWiringFrom = nil }

    /// Direct connection between two blueprint parts — shared by click-to-wire, drag-to-wire, and the `+` quick menu
    /// (every path runs through `blueprintActions.connectBlueprintNodes`).
    @discardableResult
    func connectBlueprintPart(from: String, to: String, kind: BlueprintEdge.Kind? = nil) -> String {
        blueprintWiringFrom = nil
        blueprintEditingEdge = nil
        let before = Set(blueprint?.edges.map(\.id) ?? [])
        var args: [String: Any] = ["from": from, "to": to]
        if let kind { args["kind"] = kind.rawValue }
        let r = blueprintActions.connectBlueprintNodes(args)
        if ToolOutcome.isFailure(r) {
            flashInfo(String(r.dropFirst(ToolOutcome.failureMark.count)))
        } else if let e = blueprint?.edges.first(where: { !before.contains($0.id) }) {
            blueprintLabelPrompt = e.id
        }
        return r
    }

    /// The second click of a wire: connect, then ask what travels on it. A click on anything but a part cancels.
    @discardableResult
    func finishWiring(onSlab key: String?) -> String? {
        guard let from = blueprintWiringFrom else { return nil }
        blueprintWiringFrom = nil
        guard let key, let to = BlueprintProjection.nodeID(ofSlab: key) else { return nil }
        return connectBlueprintPart(from: from, to: to)
    }

    /// The part's lifecycle as the card and the list say it.
    func blueprintStatus(_ nodeID: String) -> String { blueprintStates[nodeID]?.lifecycle.label ?? "" }

    /// "Play as walk-through" (spec page 06 §3.3): the first flow that passes through this part, else the whole chain.
    func playBlueprintWalkThrough(through nodeID: String) -> String {
        guard let g = blueprint else { return ToolOutcome.fail("there is no blueprint") }
        let c = BlueprintCompileContext(g, catalog: shapeCatalog)
        let slab = BlueprintProjection.slabID(nodeID)
        let spec = FlowDeriver.flows(c).first { $0.spec.steps.contains { $0.focus == slab } }?.spec ?? FlowDeriver.wholeChain(c)
        guard let data = try? JSONEncoder().encode(spec), let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ToolOutcome.fail("the walk-through couldn't be made")
        }
        return blueprintActions.presentCodeFlow(dict)
    }
}
