// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

/// Which layer the board shows (spec 06 §2): the planned parts alone, the code alone, or the two converged.
enum BlueprintLayer: String, CaseIterable, Sendable { case blueprint, both, code }

/// Target of the right-click Blueprint Customize popover (foundation group or individual architecture piece).
enum BlueprintCustomizeTarget: Equatable {
    case container(String)
    case node(String)
}

/// Curated architectural color palette shared by right-click menus and `BlueprintCustomizePopover`.
struct BlueprintColorSwatch: Identifiable {
    let name: String
    let hex: String
    var id: String { hex }

    static let all: [BlueprintColorSwatch] = [
        .init(name: "Violet",  hex: "#A855F7"),
        .init(name: "Indigo",  hex: "#6366F1"),
        .init(name: "Blue",    hex: "#3B82F6"),
        .init(name: "Cyan",    hex: "#06B6D4"),
        .init(name: "Emerald", hex: "#10B981"),
        .init(name: "Amber",   hex: "#F59E0B"),
        .init(name: "Rose",    hex: "#EC4899"),
        .init(name: "Coral",   hex: "#EF4444"),
        .init(name: "Slate",   hex: "#64748B"),
    ]
}

/// What a blueprint part looks like on its slab: rendered in the iconic shining holographic wireframe (`ghostBit`).
struct BlueprintShell: Equatable {
    var shape: ShapeClass
    var color: SIMD3<Float>
    var building: Bool
    var implemented: Bool = false
    var scale: Float = 1.0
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
        let wasEmpty = (blueprint?.nodes.isEmpty ?? true) && (blueprint?.containers.isEmpty ?? true)
        let startingFreshBlueprint = (blueprint == nil && g != nil)
        if g != nil, !basesMode { setBasesMode(true) }
        // Entering architecture authoring switches cleanly from Code mode to pure Blueprint mode (never messy Both by default).
        if startingFreshBlueprint { blueprintLayer = .blueprint }
        // A blueprint started in this repository: its compiled specs (spec/) are the plan's projection, not code — skipped
        // from the board as part of the same change, unless the person already decided about that folder.
        if blueprint == nil, g != nil, !overlay.excludedDirs.contains(SpecFiles.folder), !overlay.includedDirs.contains(SpecFiles.folder),
           !(repo?.files.contains { $0.path.hasPrefix(SpecFiles.folder + "/") && SpecFiles.state(of: (try? String(contentsOfFile: (repo!.root as NSString).appendingPathComponent($0.path), encoding: .utf8)) ?? "") == .notOurs } ?? false) {
            setDirExcluded(SpecFiles.folder, true)
        }
        blueprint = g?.canonical
        reprojectBlueprint()
        if let g, (!g.nodes.isEmpty || !g.containers.isEmpty) {
            if wasEmpty { pendingBlueprintAutoFit = true }
            else { pendingBlueprintEnsureVisible = true }
        }
    }

    func reprojectBlueprint(resetPositions: Bool = false) {
        let projected = BlueprintProjection.project(blueprint, catalog: shapeCatalog, onto: overlay,
                                                    resetPositions: resetPositions,
                                                    autoComposeContainers: !blueprintLayoutLocked)
        if projected != overlay { overlay = projected; overlayChanged() }
    }

    /// Re-composes all blueprint parts under `pattern` (or the blueprint's active pattern, defaulting to `.pipeline`)
    /// using the architectural spatial engine and frames the board in the gallery hero view.
    func arrangeBlueprint(pattern: BlueprintPattern? = nil) {
        guard var g = blueprint, (!g.nodes.isEmpty || !g.containers.isEmpty) else { return }
        if let pattern, g.project.pattern != pattern {
            g.project.pattern = pattern
            blueprint = g.canonical
        }
        // Reset any manual container platform offsets so Arrange restores a crisp architectural layout.
        for key in overlay.plateOffsets.keys where BlueprintProjection.containerID(ofKey: key) != nil {
            overlay.plateOffsets[key] = nil
        }
        reprojectBlueprint(resetPositions: true)
        blueprintLayoutLocked = true
        pendingBlueprintAutoFit = true
    }

    /// All member slab IDs belonging to blueprint container `containerID`.
    func blueprintContainerMemberSlabs(_ containerID: String) -> [String] {
        guard let g = blueprint else { return [] }
        return g.nodes.filter { $0.container == containerID }.map { BlueprintProjection.slabID($0.id) }
    }

    /// Toggles one container between C4 Level 1 (collapsed monolith) and C4 Level 2 (expanded platform + children).
    /// Strictly preserves every user-arranged piece and container position (never resets spatial layout).
    func toggleBlueprintContainer(_ id: String) {
        guard let c = blueprint?.container(id) else { return }
        setBlueprintContainerCollapsed(id, !c.collapsed)
    }

    /// Sets one container to C4 Level 1 (`collapsed = true`) or Level 2 (`collapsed = false`) without resetting
    /// any user-arranged slab or container positions.
    func setBlueprintContainerCollapsed(_ id: String, _ collapsed: Bool) {
        guard var g = blueprint, let idx = g.containers.firstIndex(where: { $0.id == id }) else { return }
        guard g.containers[idx].collapsed != collapsed else { return }
        blueprintLayoutLocked = true
        g.containers[idx].collapsed = collapsed
        blueprint = g.canonical
        reprojectBlueprint(resetPositions: false)
        pendingBlueprintAutoFit = true
    }

    /// Switches every blueprint container to C4 Level 1 (`collapsed = true`, overview) or Level 2 (`collapsed = false`, detailed)
    /// while preserving 100% of the user's spatial rearrangements, shapes, sizes, and colors.
    func setBlueprintContainersCollapsed(_ collapsed: Bool) {
        guard var g = blueprint, !g.containers.isEmpty else { return }
        var changed = false
        for i in g.containers.indices where g.containers[i].collapsed != collapsed {
            g.containers[i].collapsed = collapsed
            changed = true
        }
        guard changed else { return }
        blueprintLayoutLocked = true
        blueprint = g.canonical
        reprojectBlueprint(resetPositions: false)
        pendingBlueprintAutoFit = true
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
            guard !announce, !self.userExplicitBlueprintLayer else { return }
            // Pure Architecture mode by default whenever a blueprint exists — unless the user already picked Code/Both!
            self.setDefaultBlueprintLayer(graph != nil ? .blueprint : .code)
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
            if graph != nil, self.overlay.slabs.contains(where: { $0.blueprintNode != nil && $0.centerX != nil }) {
                self.blueprintLayoutLocked = true
            } else if graph == nil {
                self.blueprintLayoutLocked = false
            }
            pickDefaultLayer()
            self.reprojectBlueprint()
            if !announce, self.blueprintLayer != .code, let graph, (!graph.nodes.isEmpty || !graph.containers.isEmpty) { self.pendingBlueprintAutoFit = true }
        }
        if announce {
            AppEvents.shared.appChanges("The blueprint (\(BlueprintStore.path)) changed on disk — adopted", tag: "blueprintFileChanged") { adopt() }
        } else {
            adopt()
        }
    }

    /// Each part's lifecycle, its code and its broken rules — keyed on `BlueprintStatesKey` (with `testCounts`
    /// independently memoized on `PartitionKey`) so moving, styling, or collapsing never rescans 6,000+ repo files.
    var blueprintStates: [String: BlueprintVerifier.State] {
        guard let g = blueprint else { return [:] }
        let pKey = partitionKey(includeBlueprintSlabs: true)
        let rbKey = ruleBreaksKey()
        let key = BlueprintStatesKey(blueprint: g, basesMode: basesMode, partition: pKey, ruleBreaks: rbKey, analysisVersion: analysisVersion)
        return blueprintStatesMemo.value(for: key) {
            let breaks = ruleBreaks().map { b in
                BlueprintVerifier.Break(from: BlueprintProjection.nodeID(ofSlab: b.from) ?? islandDisplayName(b.from),
                                        to: BlueprintProjection.nodeID(ofSlab: b.to) ?? islandDisplayName(b.to),
                                        why: b.rule.flatMap(\.why) ?? "no rule allows it",
                                        files: b.files.prefix(8).map { "\($0.from) → \($0.to)" })
            }
            let part = basesMode ? blueprintFilePartition : nil
            let tests: [String: Int] = part.map { p in
                blueprintTestCountsMemo.value(for: pKey) {
                    BlueprintVerifier.testCounts(keyByFile: p.keyByFile, edges: directedFileEdges,
                                                 only: Set(g.nodes.map { BlueprintProjection.slabID($0.id) }))
                }
            } ?? [:]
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
        blueprintLayoutLocked = true
        blueprint = g.canonical
    }

    /// Architectural silhouettes for blueprint parts:
    /// - In pure `Blueprint` mode: EVERY part renders as its clean 3D archetype (translucent ghost when planned/building,
    ///   crisp solid satin archetype when implemented — zero raw code-file piles contaminating the architecture canvas).
    /// - In `Both` mode: planned/building parts render as ghosts while implemented parts show their real code buildings.
    /// - In `Code` mode: none (pure code only).
    var blueprintShellsForBuild: [String: BlueprintShell] {
        guard let g = blueprint, basesMode, blueprintLayer != .code else { return [:] }
        let catalog = shapeCatalog
        let states = blueprintStates
        let pureBP = isPureBlueprintMode
        var out: [String: BlueprintShell] = [:]
        for n in g.nodes {
            let key = BlueprintProjection.slabID(n.id)
            guard let life = states[n.id]?.lifecycle else { continue }
            let isBuilt = (life == .implemented || life == .verified)
            if isBuilt && !pureBP { continue }
            let role = catalog[n.shapeID]
            let colorHex = n.customColor ?? role?.color ?? "#94A3B8"
            out[key] = BlueprintShell(shape: n.customShape ?? role?.shapeClass ?? .prism,
                                      color: BoardLayout.parseHexColor(colorHex) ?? SIMD3(0.8, 0.8, 0.8),
                                      building: n.building,
                                      implemented: isBuilt,
                                      scale: min(max(n.customScale ?? 1.0, 0.5), 2.5))
        }
        return out
    }

    /// 3D architectural platforms (or Level-1 monoliths) for all declared `BlueprintContainer`s.
    var blueprintPlatformsForBuild: [BlueprintPlatform] {
        guard let g = blueprint, !g.containers.isEmpty, basesMode, blueprintLayer != .code else { return [] }
        return BlueprintLayout.livePlatforms(for: g, slabs: overlay.slabs, plateOffsets: overlay.plateOffsets,
                                             catalog: shapeCatalog).map { box in
            let col = BoardLayout.parseHexColor(box.colorHex) ?? SIMD3<Float>(0.35, 0.55, 0.95)
            return BlueprintPlatform(id: box.id, name: box.name, subtitle: box.subtitle, color: col,
                                     minX: box.minX, maxX: box.maxX, minZ: box.minZ, maxZ: box.maxZ,
                                     y: box.y, collapsed: box.collapsed, childCount: box.childCount,
                                     shape: box.shape, scale: box.scale)
        }
    }

    /// Customize a Blueprint Foundation container's shape, color, size scale, or elevation (persisted + undoable).
    func updateBlueprintContainerStyle(_ cid: String, shape: PlateShape? = nil, color: String? = nil,
                                       scale: Float? = nil, elevation: Float? = nil, applyShapeToAll: Bool = false) {
        guard var g = blueprint, let idx = g.containers.firstIndex(where: { $0.id == cid }) else { return }
        if let shape {
            if applyShapeToAll {
                for i in g.containers.indices { g.containers[i].shape = shape }
            } else {
                g.containers[idx].shape = shape
            }
        }
        if let color, CodeFlowSpec.isHex(color) { g.containers[idx].color = color }
        if let scale { g.containers[idx].scale = min(max(scale, 0.65), 2.0) }
        if let elevation {
            let dy = elevation - g.containers[idx].elevation
            g.containers[idx].elevation = elevation
            if abs(dy) > 1e-4 {
                for sid in blueprintContainerMemberSlabs(cid) {
                    overlay.plateOffsets[sid, default: .zero].y += dy
                }
            }
        }
        applyBlueprint(g)
    }

    /// Customize an individual Blueprint architecture piece's 3D shape, color, size scale, or role (persisted + undoable).
    /// Pass `.some(nil)` to reset an optional override back to the role archetype's default.
    func updateBlueprintNodeStyle(_ nid: String, customShape: ShapeClass?? = nil, customColor: String?? = nil,
                                  customScale: Float?? = nil, shapeID: String? = nil, applyToRole: Bool = false) {
        guard var g = blueprint, let idx = g.nodes.firstIndex(where: { $0.id == nid }) else { return }
        let targetRole = g.nodes[idx].shapeID
        let indices: [Int] = applyToRole ? g.nodes.indices.filter { g.nodes[$0].shapeID == targetRole } : [idx]
        for i in indices {
            if let shapeID, shapeCatalog[shapeID] != nil { g.nodes[i].shapeID = shapeID }
            if let customShape { g.nodes[i].customShape = customShape }
            if let customColor {
                if let hex = customColor {
                    if CodeFlowSpec.isHex(hex) { g.nodes[i].customColor = hex }
                } else {
                    g.nodes[i].customColor = nil
                }
            }
            if let customScale {
                if let s = customScale {
                    let clamped = min(max(s, 0.5), 2.5)
                    g.nodes[i].customScale = abs(clamped - 1.0) < 0.005 ? nil : clamped
                } else {
                    g.nodes[i].customScale = nil
                }
            }
        }
        applyBlueprint(g)
    }

    /// District header badges for every container — anchored cleanly above the back/top edge of each architectural platform.
    /// In C4 Level 1 (collapsed), trims overly long multi-token stack subtitles so all monolith headers stay crisp and visible.
    var blueprintContainerLabelAnchors: [BoardLabelAnchor] {
        blueprintPlatformsForBuild.map { p in
            let anchorPt = p.collapsed
                ? SIMD3<Float>(p.centerX, p.y + 10.5, p.centerZ)
                : SIMD3<Float>(p.centerX, p.y + 2.0, p.minZ - 3.5)
            let subtitleText: String
            if p.collapsed && p.subtitle.count > 22 {
                subtitleText = String(p.subtitle.prefix(20)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
            } else {
                subtitleText = p.subtitle
            }
            let countNote = p.collapsed && p.childCount > 0 ? "\(p.childCount) part\(p.childCount == 1 ? "" : "s")" : ""
            let joined = [subtitleText, countNote].filter { !$0.isEmpty }.joined(separator: " · ")
            let detail: String? = joined.isEmpty ? nil : joined
            return BoardLabelAnchor(id: BlueprintProjection.containerKey(p.id), text: p.name.uppercased(),
                                    kind: .container, point: anchorPt, size: max(p.width, p.depth),
                                    weight: 100, tint: p.color, detail: detail, alert: p.collapsed)
        }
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

// MARK: - an architecture for the open repository

extension AppModel {
    /// Why File ▸ Add Architecture to This Repository… cannot start one.
    enum AddArchitectureFailure: Error, Equatable, CustomStringConvertible {
        case noRepository
        case alreadyHasOne(problem: String?)

        var description: String {
            switch self {
            case .noRepository:
                return "Open a repository first."
            case .alreadyHasOne(nil):
                return "This repository already has an architecture (\(BlueprintStore.path))."
            case .alreadyHasOne(let problem?):
                return "This repository already has \(BlueprintStore.path), but it can’t be read: \(problem). Fix or remove that file first."
            }
        }
    }

    /// A repository is open and has no blueprint file yet, so File ▸ Add Architecture to This Repository… can run.
    var canAddArchitectureToRepository: Bool {
        guard let repo, blueprint == nil else { return false }
        return !FileManager.default.fileExists(atPath: (repo.root as NSString).appendingPathComponent(BlueprintStore.path))
    }

    /// Adds an architecture to the repository that is open: File ▸ Add Architecture to This Repository…. Unlike a new
    /// architecture project, nothing else is made: no folder, no git repository, no commit. The plan is the
    /// repository's own `.verbinal-code/architecture.json`, committed with the code it plans, and the board turns to
    /// its Blueprint layer with the shape dock. A blank start goes through `update_blueprint`, the tool an assistant
    /// starts a blueprint with. A file already there, even one that can't be read, is never replaced.
    @discardableResult
    func addArchitectureToRepository(name: String, summary: String, example: Bool) -> Result<Void, AddArchitectureFailure> {
        guard let repo else { return .failure(.noRepository) }
        let existing = BlueprintStore.load(root: repo.root)
        guard blueprint == nil, !existing.exists else { return .failure(.alreadyHasOne(problem: existing.problem)) }
        let folder = (repo.root as NSString).lastPathComponent
        let given = name.trimmingCharacters(in: .whitespaces)
        let projectName = given.isEmpty ? folder : given
        let purpose = summary.trimmingCharacters(in: .whitespaces)
        if example {
            var g = BlueprintExamples.signup
            g.project.name = projectName
            if !purpose.isEmpty { g.project.summary = purpose }
            applyBlueprint(g)
        } else {
            var args: [String: Any] = ["name": projectName]
            if !purpose.isEmpty { args["summary"] = purpose }
            _ = blueprintActions.updateBlueprint(args)
        }
        AppEvents.shared.post("Added an architecture to \(folder)", tag: "blueprintAddedToRepository")
        return .success(())
    }
}

// MARK: - clearing the architecture
extension AppModel {
    /// What Clear Architecture would take away: the parts, wires, foundations and flows.
    var blueprintContentsSummary: String? {
        guard let g = blueprint, !(g.nodes.isEmpty && g.containers.isEmpty && g.edges.isEmpty && g.flows.isEmpty) else { return nil }
        func n(_ count: Int, _ one: String, _ many: String) -> String? { count == 0 ? nil : "\(count) \(count == 1 ? one : many)" }
        return [n(g.nodes.count, "part", "parts"), n(g.edges.count, "wire", "wires"),
                n(g.containers.count, "foundation", "foundations"), n(g.flows.count, "flow", "flows")]
            .compactMap { $0 }.joined(separator: ", ")
    }

    var canClearBlueprint: Bool { blueprintContentsSummary != nil }

    /// Empties the blueprint: its parts, wires, foundations and flows go; its name and purpose stay, so the empty
    /// blueprint's cue offers to start again (the sign-up example, or a suggestion from the code). One change, so
    /// Edit ▸ Undo brings it all back. The file stays, holding the empty blueprint.
    @discardableResult
    func clearBlueprint() -> Bool {
        guard let g = blueprint, let what = blueprintContentsSummary else { return false }
        blueprintWiringFrom = nil
        blueprintLabelPrompt = nil
        blueprintEditingEdge = nil
        blueprintCustomizeTarget = nil
        applyBlueprint(BlueprintGraph(project: g.project))
        AppEvents.shared.post("Cleared the architecture (\(what))", tag: "blueprintCleared")
        return true
    }
}

// MARK: - an architecture suggested from the code

extension AppModel {
    /// The empty blueprint can offer a suggestion: the board has islands of the repository's own folders.
    var canSuggestBlueprint: Bool { repo != nil && basePartition.bases.contains { $0.rootPath != nil } }

    /// What "Suggest from This Repository's Code" offers: a draft from the islands on the board and their links.
    func suggestedBlueprintDraft() -> BlueprintSuggester.Draft { BlueprintSuggester.suggest(basePartition) }

    /// The reviewed draft into the blueprint: the parts the person kept, in the roles they chose, on their foundations
    /// when `grouped`. Only into an empty blueprint (or none yet), so a plan someone drew is never replaced; it is one
    /// step that Undo takes back.
    @discardableResult
    func applySuggestedBlueprint(_ draft: BlueprintSuggester.Draft, keeping kept: Set<String>, roles: [String: String],
                                 grouped: Bool = true) -> Bool {
        guard let repo, !kept.isEmpty else { return false }
        if let g = blueprint, !(g.nodes.isEmpty && g.containers.isEmpty) { return false }
        let project = blueprint?.project ?? BlueprintProjectMeta(name: (repo.root as NSString).lastPathComponent)
        applyBlueprint(BlueprintSuggester.graph(draft, keeping: kept, roles: roles, project: project, grouped: grouped))
        flashInfo("Added \(kept.count) suggested part\(kept.count == 1 ? "" : "s"). Edit ▸ Undo takes them back; Clear Architecture… starts again.")
        AppEvents.shared.post("Added a suggested architecture of \(kept.count) parts", tag: "blueprintSuggested")
        return true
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

    /// Resolves the currently active Foundation container (if a container or one of its member pieces is selected).
    var activeBlueprintContainerID: String? {
        guard let mod = activePlateModule, let g = blueprint else { return nil }
        if let cid = BlueprintProjection.containerID(ofKey: mod), g.container(cid) != nil { return cid }
        if let nid = BlueprintProjection.nodeID(ofSlab: mod), let cid = g.node(nid)?.container, g.container(cid) != nil { return cid }
        return nil
    }

    /// Detects if a piece dropped at world XZ `point` landed inside a DIFFERENT expanded foundation container
    /// (and outside its previous foundation's footprint) for seamless drag-and-drop attach/transfer.
    static func dropTargetContainer(at point: SIMD2<Float>, currentContainer: String?,
                                    platforms: [BlueprintPlatform]) -> BlueprintPlatform? {
        if let cur = currentContainer,
           let curPlat = platforms.first(where: { $0.id == cur && !$0.collapsed }) {
            let foot = curPlat.footprintScaleXZ
            if abs(point.x - curPlat.centerX) <= foot.x * 0.5 && abs(point.y - curPlat.centerZ) <= foot.z * 0.5 {
                return nil   // still inside its own foundation — just rearranging internally
            }
        }
        return platforms.first { p in
            guard !p.collapsed, p.id != currentContainer else { return false }
            let foot = p.footprintScaleXZ
            return abs(point.x - p.centerX) <= foot.x * 0.5 && abs(point.y - p.centerZ) <= foot.z * 0.5
        }
    }

    /// Attach, transfer, or detach an architecture piece to/from a Foundation Group — strictly preserving all other
    /// pieces' spatial positions. When `moveIntoContainer` is true (menu/picker action), repositions a far-away piece
    /// cleanly beside its new container's members; when false (drag-and-drop), keeps the exact drop `(x, z)` and aligns Y.
    func assignBlueprintNode(_ nodeID: String, toContainer cid: String?, moveIntoContainer: Bool = true) {
        guard var g = blueprint, let idx = g.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        if let cid { guard g.container(cid) != nil else { return } }
        guard g.nodes[idx].container != cid else { return }
        blueprintLayoutLocked = true
        let sid = BlueprintProjection.slabID(nodeID)
        let targetPlatforms = cid != nil ? blueprintPlatformsForBuild : []
        g.nodes[idx].container = cid
        if let cid, let c = g.container(cid) {
            let siblingIDs = Set(g.nodes.filter { $0.id != nodeID && $0.container == cid }.map { BlueprintProjection.slabID($0.id) })
            let siblingSlabs = overlay.slabs.filter { siblingIDs.contains($0.id) && $0.centerX != nil }
            let targetY = siblingSlabs.compactMap { overlay.plateOffsets[$0.id]?.y }.min() ?? (c.elevation + 0.5)
            overlay.plateOffsets[sid] = targetY != 0 ? SIMD3<Float>(0, targetY, 0) : nil
            if moveIntoContainer, let si = overlay.slabs.firstIndex(where: { $0.id == sid }) {
                let curX = overlay.slabs[si].centerX ?? 0, curZ = overlay.slabs[si].centerZ ?? 0
                let alreadyInside: Bool = {
                    guard let p = targetPlatforms.first(where: { $0.id == cid }) else { return false }
                    let foot = p.footprintScaleXZ
                    return abs(curX - p.centerX) <= foot.x * 0.55 && abs(curZ - p.centerZ) <= foot.z * 0.55
                }()
                if !alreadyInside {
                    if let spot = BlueprintProjection.clearSpotInContainer(cid, excludingNode: nodeID, in: g, overlay: overlay) {
                        overlay.slabs[si].centerX = spot.x
                        overlay.slabs[si].centerZ = spot.y
                        overlay.slabs[si].placed = true
                    } else if let p = targetPlatforms.first(where: { $0.id == cid }) {
                        overlay.slabs[si].centerX = p.centerX
                        overlay.slabs[si].centerZ = p.centerZ
                        overlay.slabs[si].placed = true
                    }
                }
            }
        }
        applyBlueprint(g)
        overlayChanged()
    }

    /// Creates a new Foundation Group container (optionally wrapping an existing piece right where it stands)
    /// without resetting any existing layout positions.
    @discardableResult
    func createBlueprintContainer(name: String? = nil, aroundNode nodeID: String? = nil) -> String? {
        guard var g = blueprint else { return nil }
        blueprintLayoutLocked = true
        let idx = g.containers.count + 1
        let title = name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? name! : "Foundation \(idx)"
        var slug = title.lowercased().map { ($0.isLetter || $0.isNumber) ? $0 : "_" }.reduce(into: "") { $0.append($1) }
        while slug.contains("__") { slug = slug.replacingOccurrences(of: "__", with: "_") }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if slug.isEmpty || !(slug.first?.isLetter ?? false) { slug = "foundation_\(idx)" }
        var id = slug, n = 2
        while g.container(id) != nil { id = "\(slug)_\(n)"; n += 1 }
        let palette = BlueprintColorSwatch.all
        let color = palette[(idx - 1) % palette.count].hex
        let elev: Float = {
            if let nodeID {
                let sid = BlueprintProjection.slabID(nodeID)
                return max(0, (overlay.plateOffsets[sid]?.y ?? 8) - 0.5)
            }
            return 8
        }()
        let container = BlueprintContainer(id: id, name: title, subtitle: "Group", color: color,
                                           elevation: elev, order: (g.containers.map(\.order).max() ?? -1) + 1)
        g.containers.append(container)
        if let nodeID, let ni = g.nodes.firstIndex(where: { $0.id == nodeID }) {
            g.nodes[ni].container = id
        }
        applyBlueprint(g)
        blueprintCustomizeTarget = .container(id)
        return id
    }

    /// Removes a Foundation Group while keeping all of its pieces right where the user placed them.
    /// A foundation goes; its parts stay, unassigned, or (`withParts`) go with it, their wires and flows too. Through
    /// `remove_blueprint_container`, the tool an assistant uses; one change, so Undo brings it all back.
    func removeBlueprintContainer(_ cid: String, withParts: Bool = false) {
        blueprintLayoutLocked = true
        let parts = Set(blueprint?.nodes.filter { $0.container == cid }.map(\.id) ?? [])
        let name = blueprint?.container(cid)?.name ?? cid
        var args: [String: Any] = ["id": cid]
        if withParts { args["removeParts"] = true }
        let r = blueprintActions.removeBlueprintContainer(args)
        if ToolOutcome.isFailure(r) { flashInfo(String(r.dropFirst(ToolOutcome.failureMark.count))); return }
        if blueprintCustomizeTarget == .container(cid) { blueprintCustomizeTarget = nil }
        if withParts {
            if case .node(let nid) = blueprintCustomizeTarget, parts.contains(nid) { blueprintCustomizeTarget = nil }
            if let w = blueprintWiringFrom, parts.contains(w) { blueprintWiringFrom = nil }
            flashInfo("Deleted “\(name)” and its \(parts.count) piece\(parts.count == 1 ? "" : "s"). Edit ▸ Undo brings them back.")
        }
    }

    /// How many parts stand on a foundation.
    func blueprintPartCount(onContainer cid: String) -> Int { blueprint?.nodes.filter { $0.container == cid }.count ?? 0 }

    /// The dock / context menu: adds a new part of this role. Attaches automatically to `explicitContainer` (or the
    /// currently selected Foundation / parent container when `inheritActiveContainer` is true) without resetting layout!
    @discardableResult
    func addBlueprintPart(_ shapeID: String, intoContainer explicitContainer: String? = nil,
                          inheritActiveContainer: Bool = true) -> String {
        blueprintLayoutLocked = true
        let name = nextBlueprintPartName(for: shapeID)
        let before = Set(blueprint?.nodes.map(\.id) ?? [])
        var args: [String: Any] = ["shapeID": shapeID, "name": name]
        if let targetContainer = explicitContainer ?? (inheritActiveContainer ? activeBlueprintContainerID : nil) {
            args["container"] = targetContainer
        }
        let r = blueprintActions.addBlueprintNode(args)
        if let added = blueprint?.nodes.first(where: { !before.contains($0.id) }) {
            let sid = BlueprintProjection.slabID(added.id)
            activePlateModule = sid
            blueprintPinRequest = sid
        }
        return r
    }

    /// 1-click chain building (from a part's `+` handle): add a new part of role `shapeID` directly to the right of
    /// `sourceID` (inheriting its Foundation container so chained pieces stay grouped!) and wire `sourceID → newPart`.
    @discardableResult
    func addAndConnectBlueprintPart(from sourceID: String, shapeID: String) -> String {
        guard let sourceNode = blueprint?.node(sourceID) else { return ToolOutcome.fail("no part “\(sourceID)”") }
        blueprintLayoutLocked = true
        let name = nextBlueprintPartName(for: shapeID)
        let beforeNodes = Set(blueprint?.nodes.map(\.id) ?? [])
        var addArgs: [String: Any] = ["shapeID": shapeID, "name": name]
        if let cid = sourceNode.container { addArgs["container"] = cid }
        let addResult = blueprintActions.addBlueprintNode(addArgs)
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
            let step: Float = sourceNode.container != nil ? 46 : BlueprintProjection.spacing
            var spot = SIMD2<Float>(sx + step, sz)
            let others = overlay.slabs.filter { $0.id != newSlabID && $0.centerX != nil }
            while others.contains(where: { simd_distance(SIMD2($0.centerX!, $0.centerZ ?? 0), spot) < step * 0.7 }) {
                spot.y += BlueprintProjection.laneGap
            }
            overlay.slabs[idx].centerX = spot.x
            overlay.slabs[idx].centerZ = spot.y
            overlay.slabs[idx].placed = true
            if let sy = overlay.plateOffsets[srcSlabID]?.y { overlay.plateOffsets[newSlabID] = SIMD3<Float>(0, sy, 0) }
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
        blueprintLayoutLocked = true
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
