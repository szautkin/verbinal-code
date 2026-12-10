// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

/// Where an island is on the board: its plate's centre (x, z on the ground; y its lift) and its footprint.
struct IslandGeometry: Equatable {
    var center: SIMD3<Float>
    var minX, maxX, minZ, maxZ: Float
    var radius: Float { max(maxX - minX, maxZ - minZ) / 2 }
}

/// The board as a 3-D space of islands (C3): a base and a slab are the same kind of thing — each has a position, a
/// turn, a size, a look and tags — and every property has ONE model function, the same one a drag, a panel field
/// and a tool call reach (Norman: one conceptual model for the person and the assistant; DRY).
extension AppModel {
    /// The islands on the board now, in a stable order: slabs (by priority), then bases. Outside island mode, the
    /// plates of the plates / galaxy layouts (top-level folders). Empty when the board has no islands.
    var islandKeys: [String] {
        if basesMode {
            let slabs = slabsOrdered
                .filter { $0.enabled && (!isPureCodeMode || $0.blueprintNode == nil) && (!isPureBlueprintMode || $0.blueprintNode != nil) }
                .map(\.id)
            let bases = isPureBlueprintMode ? [] : onBoardIslandKeys.filter { !$0.isSlabKey }.sorted()
            return slabs + bases
        }
        guard platesEnabled || galaxyMode, let files = (displayRepo ?? repo)?.files else { return [] }
        return Set(files.map { ParadigmClassifier.module(of: $0.path) }).sorted()
    }

    /// The request the board would be built from, for geometry only (positions and footprints don't depend on the
    /// view mode or the look). The viewport builds the real one; this one answers `list_islands` without a window.
    func geometryBuildRequest() -> BoardBuildRequest? {
        guard let repo = displayRepo else { return nil }
        let pureBP = isPureBlueprintMode
        let allCollapsed = isAllCodeIslandsCollapsed
        let boardRepo = pureBP ? RepoModel(root: repo.root, files: []) : repo
        var r = BoardBuildRequest(repo: boardRepo, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [], mode: .file)
        r.offsets = (pureBP || allCollapsed) ? [:] : memberFileOffsets()
        r.elevations = pureBP ? [:] : memberFileElevations()
        r.platesActive = platesEnabled || galaxyMode || basesMode
        r.baseOf = pureBP ? [:] : baseKeyByFile; r.slabZones = slabZonesForBuild
        r.collapsedBases = pureBP ? [] : collapsedBasesForBuild
        r.collapsedPlateCenters = allCollapsed ? collapsedBaseCentersForBuild : [:]
        r.plateShape = plateShape; r.plateShapes = plateShapes; r.rotations = plateRotations
        return r
    }

    /// Every island's geometry now. It comes from the board the viewport drew (built off the main actor anyway) — and,
    /// in a streamed world, from the world's atlas for the islands that board left out (every island's place, O(islands)).
    /// Only a small repository with no drawn board yet builds one here: on a huge or streamed world that whole-repo build
    /// cost 1–3 s of main actor on EVERY dissect, explode and move while the island card was open (all of Chromium,
    /// Optimized — the brutal pass, 2026-12-09). Memoized per board version once the drawn board is the current one;
    /// until it lands, the last drawn board's islands answer (cheap, not memoized, so the landed board is picked up).
    func islandGeometry() -> [String: IslandGeometry] {
        let streamed = streamingSelection != nil
        let big = (displayRepo?.files.count ?? 0) > Self.asyncLayoutAboveFiles
        if let g = drawnBoardGeometry, g.version == sceneVersion || streamed || big {
            if g.version == sceneVersion {
                return islandGeometryMemo.value(at: sceneVersion) { islandGeometry(bounds: g.bounds, centers: g.centers, atlas: streamed) }
            }
            return islandGeometry(bounds: g.bounds, centers: g.centers, atlas: streamed)
        }
        if streamed || big { return islandGeometry(bounds: [:], centers: [:], atlas: streamed) }   // nothing drawn yet
        return islandGeometryMemo.value(at: sceneVersion) {
            guard let r = geometryBuildRequest() else { return [:] }
            let board = BoardScene.build(r)
            return islandGeometry(bounds: board.plateBounds, centers: board.plateCenters, atlas: false)
        }
    }

    private func islandGeometry(bounds drawn: [String: Rect], centers drawnCenters: [String: SIMD3<Float>], atlas: Bool) -> [String: IslandGeometry] {
        var bounds = drawn, centers = drawnCenters
        if atlas {   // the islands a streamed board left out, where the streamed world puts them
            for e in worldAtlasForBuild.entries where bounds[e.id] == nil {
                bounds[e.id] = e.rect; centers[e.id] = SIMD3(e.center.x, 0, e.center.y)
            }
        }
        var out: [String: IslandGeometry] = [:]
        for (key, b) in bounds {
            let c = centers[key] ?? SIMD3(b.centerX, 0, b.centerZ)
            out[key] = IslandGeometry(center: SIMD3(c.x, islandLift(key), c.z), minX: b.x, maxX: b.x + b.w, minZ: b.z, maxZ: b.z + b.d)
        }
        // A slab sits at its zone's centre exactly (its plate's bounds are its files').
        for (key, zone) in slabZonesForBuild {
            var g = out[key] ?? IslandGeometry(center: .zero, minX: zone.center.x - zone.radius, maxX: zone.center.x + zone.radius,
                                                minZ: zone.center.y - zone.radius, maxZ: zone.center.y + zone.radius)
            g.center = SIMD3(zone.center.x, islandLift(key), zone.center.y)
            out[key] = g
        }
        return out
    }

    /// An island's own lift above the water (its height).
    func islandLift(_ key: String) -> Float { overlay.plateOffsets[key]?.y ?? 0 }

    /// Places an island: absolute ground position and/or height. A slab's ground position is its centre (it becomes
    /// placed); a base is nudged from where it is now to the spot asked for. Returns false for an unknown island.
    @discardableResult
    func setIslandPosition(_ key: String, x: Float? = nil, y: Float? = nil, z: Float? = nil) -> Bool {
        guard isIslandKey(key) else { return false }
        let now = islandGeometry()[key]?.center ?? SIMD3<Float>(0, islandLift(key), 0)
        let dy = y.map { $0 - islandLift(key) } ?? 0
        return movePlate(key, dx: x.map { $0 - now.x } ?? 0, dy: dy, dz: z.map { $0 - now.z } ?? 0) != nil
    }

    /// An island's turn as yaw / pitch / roll, in degrees (the order `rotate_plate` composes: roll · pitch · yaw).
    func islandTurn(_ key: String) -> SIMD3<Float> {
        guard let stored = overlay.plateRotations[key] else { return .zero }
        return Self.eulerDegrees(simd_quatf(stored: stored))
    }

    /// Sets an island's turn outright (absolute degrees; nil keeps that angle).
    func setIslandTurn(_ key: String, yaw: Float? = nil, pitch: Float? = nil, roll: Float? = nil) {
        let cur = islandTurn(key)
        let q = Self.quaternion(yaw: yaw ?? cur.x, pitch: pitch ?? cur.y, roll: roll ?? cur.z)
        if q.isMeaningfulRotation { overlay.plateRotations[key] = q.stored } else { overlay.plateRotations[key] = nil }
        overlayChanged()
    }

    nonisolated static func quaternion(yaw: Float, pitch: Float, roll: Float) -> simd_quatf {
        let d = Float.pi / 180
        return simd_normalize(simd_quatf(angle: roll * d, axis: SIMD3(0, 0, 1)) * simd_quatf(angle: pitch * d, axis: SIMD3(1, 0, 0))
                              * simd_quatf(angle: yaw * d, axis: SIMD3(0, 1, 0)))
    }

    /// Yaw / pitch / roll (degrees) of R = Rz(roll)·Rx(pitch)·Ry(yaw).
    nonisolated static func eulerDegrees(_ q: simd_quatf) -> SIMD3<Float> {
        let m = simd_matrix3x3(q)
        let pitch = asin(max(-1, min(1, m.columns.1.z)))
        let yaw = atan2(-m.columns.0.z, m.columns.2.z)
        let roll = atan2(-m.columns.1.x, m.columns.1.y)
        return SIMD3(yaw, pitch, roll) * (180 / .pi)
    }

    /// An island's tags — trimmed, lowercased words, each once.
    func setIslandTags(_ key: String, _ tags: [String]) {
        let clean = Array(Set(tags.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })).sorted()
        overlay.islandTags[key] = clean.isEmpty ? nil : clean
        overlayChanged()
    }
    func islandTags(_ key: String) -> [String] { overlay.islandTags[key] ?? [] }
}

// MARK: - shown or hidden (C5)

extension AppModel {
    /// Blueprint parts folded inside a collapsed C4 Level-1 container. Excluded from `userHiddenIslands` so
    /// switching to C4 Overview never triggers a misleading "19 islands hidden · Show all" banner.
    var blueprintCollapsedContainerIslands: Set<String> {
        guard basesMode, let g = blueprint, !g.containers.isEmpty else { return [] }
        let collapsed = Set(g.containers.filter(\.collapsed).map(\.id))
        guard !collapsed.isEmpty else { return [] }
        return Set(g.nodes.compactMap { n in
            guard let cid = n.container, collapsed.contains(cid) else { return nil }
            return BlueprintProjection.slabID(n.id)
        })
    }
    /// Islands the person explicitly hid (one by one, or via "Show slabs only") — the exact set `showAllIslands()`
    /// restores, and what `HiddenIslandsPill` counts so neither the Blueprint layer toggle nor collapsed C4
    /// containers trigger a false "hidden islands" pill.
    var userHiddenIslands: Set<String> {
        guard basesMode else { return [] }
        let onBoard = onBoardIslandKeys
        var hidden = overlay.hiddenIslands.intersection(onBoard.union(overlay.slabs.map(\.id)))
        hidden.subtract(blueprintCollapsedContainerIslands)
        if overlay.slabsOnly { hidden.formUnion(onBoard.filter { !$0.isSlabKey }) }
        return hidden
    }
    /// Islands intentionally stepped aside by the active Blueprint / Code layer toggle:
    /// - In pure `Blueprint` mode: all non-blueprint code islands stay out of the architecture view.
    /// - In pure `Code` mode: all blueprint slabs stay out of the code view (zero pink Planned discs or blueprint lifts).
    var blueprintLayerHiddenIslands: Set<String> {
        guard basesMode, blueprint != nil else { return [] }
        let onBoard = onBoardIslandKeys
        let allSlabs = overlay.slabs.map(\.id)
        if blueprintLayer == .blueprint {
            return onBoard.union(allSlabs).filter { BlueprintProjection.nodeID(ofSlab: $0) == nil }
        }
        if blueprintLayer == .code {
            return Set(allSlabs.filter { BlueprintProjection.nodeID(ofSlab: $0) != nil })
        }
        return []
    }
    /// All islands off the board now: user-hidden islands, Blueprint-layer hidden islands, and collapsed C4 container children.
    var hiddenIslandsForBuild: Set<String> {
        userHiddenIslands.union(blueprintLayerHiddenIslands).union(blueprintCollapsedContainerIslands)
    }
    /// How many files are off the board in user-hidden islands — what `HiddenIslandsPill` says.
    var userHiddenFileCount: Int {
        let hidden = userHiddenIslands
        guard !hidden.isEmpty else { return 0 }
        return hidden.reduce(0) { $0 + (onBoardIslandFileCounts[$1] ?? 0) }
    }
    /// How many files are off the board in all hidden islands.
    var hiddenFileCount: Int {
        let hidden = hiddenIslandsForBuild
        guard !hidden.isEmpty else { return 0 }
        return hidden.reduce(0) { $0 + (onBoardIslandFileCounts[$1] ?? 0) }
    }

    func setIslandHidden(_ key: String, _ hidden: Bool) {
        if hidden { overlay.hiddenIslands.insert(key) } else { overlay.hiddenIslands.remove(key) }
        overlayChanged()
    }
    func setSlabsOnly(_ on: Bool) {
        guard overlay.slabsOnly != on else { return }
        overlay.slabsOnly = on
        overlayChanged()
    }
    /// The pill's one click: every island back on the board.
    func showAllIslands() {
        guard !overlay.hiddenIslands.isEmpty || overlay.slabsOnly else { return }
        overlay.hiddenIslands = []; overlay.slabsOnly = false
        overlayChanged()
    }
}

// MARK: - in hand (C6)

extension AppModel {
    /// The islands a hand-move carries: the one in focus and those ⇧-clicked onto it. When a Blueprint Container
    /// platform is in hand, automatically expand it to include its member slabs (while expanded) so the entire
    /// architectural district moves as one cohesive structure.
    var islandsInHand: [String] {
        var s = selectedIslands
        if let a = activePlateModule { s.insert(a) }
        var expanded = s
        for key in s {
            if let cid = BlueprintProjection.containerID(ofKey: key),
               let c = blueprint?.container(cid), !c.collapsed {
                expanded.formUnion(blueprintContainerMemberSlabs(cid))
            }
        }
        return expanded.sorted()
    }
    /// ⇧-click on a plate while one is in focus: add it to the hand, or take it out.
    func toggleIslandInHand(_ id: String) {
        guard isIslandKey(id) else { return }
        if activePlateModule == nil { activePlateModule = id; return }
        if id == activePlateModule { return }
        if selectedIslands.contains(id) { selectedIslands.remove(id) } else { selectedIslands.insert(id) }
    }
    /// Arrow keys with the Move tool: every island in hand, by `delta` — one step of history.
    func nudgeIslandsInHand(_ delta: SIMD3<Float>) {
        for key in islandsInHand { movePlate(key, dx: delta.x, dy: delta.y, dz: delta.z) }
    }
}

// MARK: - naming an island (QA3-01)

extension AppModel {
    enum IslandLookup: Equatable { case key(String), ambiguous([String]), unknown }

    /// The island `q` names: its id, or its name — a slab's, a base's folder name, or the name the person gave it.
    /// ONE way to name an island for every tool, every walk-through id and every hop end (QA3-01: flow ids had a second
    /// lookup that took the FIRST slab of a name — the one a walk-through had set aside — and aimed the step at an
    /// island not on the board). `slab:<name>` names a slab, `base:<name>` a base, a bare name either.
    /// The islands on the board answer first; a slab that is off (set aside by a walk-through, or turned off) answers
    /// only when nothing on the board has that name. An exact name beats one that differs only in case.
    func resolveIsland(_ q: String) -> IslandLookup {
        if overlay.slabs.contains(where: { $0.id == q }) || basePartition.bases.contains(where: { $0.id == q }) { return .key(q) }
        let onlySlabs = q.hasPrefix("slab:"), onlyBases = q.hasPrefix("base:")
        let name = onlySlabs || onlyBases ? String(q.dropFirst(5)) : q
        // A base whose files a slab took is no island any more (pass 2: an emptied base "domain" beside slab "Domain").
        let onBoard = basesMode ? Set(islandKeys) : nil
        let bases = onlySlabs ? [] : basePartition.bases.filter { onBoard?.contains($0.id) ?? true }
        let slabs = onlyBases ? [] : overlay.slabs
        let on = slabs.filter(\.enabled).map { (id: $0.id, names: [$0.name]) }
            + bases.map { (id: $0.id, names: [$0.name, islandDisplayName($0.id)]) }
        let off = slabs.filter { !$0.enabled }.map { (id: $0.id, names: [$0.name]) }
        for tier in [on, off] {
            let exact = tier.filter { $0.names.contains(name) }.map(\.id)
            if exact.count == 1 { return .key(exact[0]) }
            let loose = Array(Set(tier.filter { c in c.names.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }.map(\.id))).sorted()
            if loose.count == 1 { return .key(loose[0]) }
            if loose.count > 1 { return .ambiguous(loose) }
        }
        return .unknown
    }
}

// MARK: - a slab's folders (QA3-07)

extension AppModel {
    /// Why `folder` can't be a rule's folder — no file of the repository is under it — with the nearest folder that
    /// exists; nil when files are under it. Every way to set a folder asks this: a tool, the Slabs panel, a
    /// walk-through's slab (crash early: a typo made an empty island that looked like a working one).
    func folderProblem(_ folder: String) -> String? {
        guard let files = repo?.files, !files.isEmpty else { return nil }   // nothing loaded to check against
        if files.contains(where: { $0.path.hasPrefix(folder) }) { return nil }
        var dirs = Set<String>()
        for f in files {
            var p = (f.path as NSString).deletingLastPathComponent
            while !p.isEmpty, dirs.insert(p).inserted { p = (p as NSString).deletingLastPathComponent }
        }
        var msg = "no files under “\(folder)”"
        if let near = Suggest.nearest(folder, in: dirs.sorted()) { msg += " (did you mean “\(near)”?)" }
        return msg
    }
}

// MARK: - the name pill's words (B1)

extension AppModel {
    /// What each island on the board says on its name pill: its name as the person sees it, its files and lines, its
    /// plate's colour, and whether it depends on something a rule forbids.
    func islandPillInfo() -> [String: BoardLabels.IslandInfo] {
        let keys = islandKeys
        guard !keys.isEmpty, let files = (displayRepo ?? repo)?.files else { return [:] }
        var count: [String: Int] = [:], loc: [String: Int] = [:]
        if !isPureBlueprintMode, basesMode, files.count > AppModel.clusterAboveFiles {
            // O(islands) fast path from cached WorldAtlas: avoids scanning 507,000 files on the main thread every rebuild!
            for e in worldAtlasForBuild.entries {
                count[e.id] = e.fileCount
                loc[e.id] = e.loc
            }
        } else {
            let part = isPureBlueprintMode ? blueprintFilePartition : effectivePartition
            let byFile = basesMode ? part.keyByFile : [:]
            for f in files {
                guard let k = basesMode ? byFile[f.path] : ParadigmClassifier.module(of: f.path) else { continue }
                count[k, default: 0] += 1; loc[k, default: 0] += f.loc
            }
        }
        let colors = slabColorsForBuild
        let breaking = isPureBlueprintMode ? Set<String>() : Set(ruleBreaks().map(\.from))
        let bp = isPureCodeMode ? nil : blueprint
        let catalog = bp != nil ? shapeCatalog : nil
        // Maximize data-ink ratio: when 3+ blueprint parts are ALL uniform Planned (none building, none with code),
        // drop the repeated "· Planned" suffix so pills stay compact and avoid overlapping neighbours.
        let uniformPlanned = bp.map { g in
            g.nodes.count >= 3 && g.nodes.allSatisfy { !$0.building && (count[BlueprintProjection.slabID($0.id)] ?? 0) == 0 }
        } ?? false
        var out: [String: BoardLabels.IslandInfo] = [:]
        for key in keys {
            let fileCount = count[key] ?? 0
            if let nodeID = BlueprintProjection.nodeID(ofSlab: key), let n = bp?.node(nodeID) {
                let glyph = catalog?[n.shapeID]?.glyph2D
                let label = glyph.map { "\($0) \(n.name)" } ?? n.name
                let status: String?
                if isPureBlueprintMode {
                    // Pure Architecture mode: compact architectural badge (no noisy "36 files · 7.4k LOC" code stats).
                    status = fileCount > 0 ? "Built" : (n.building ? "Building…" : (uniformPlanned ? "" : "Planned"))
                } else {
                    status = fileCount == 0 ? (n.building ? "Building…" : (uniformPlanned ? "" : "Planned")) : nil
                }
                out[key] = .init(name: label, files: fileCount, loc: loc[key] ?? 0,
                                 color: colors[key] ?? Glossary.districtColor(key), breaks: breaking.contains(key),
                                 statusDetail: status)
            } else {
                out[key] = .init(name: islandDisplayName(key), files: fileCount, loc: loc[key] ?? 0,
                                 color: colors[key] ?? Glossary.districtColor(key), breaks: breaking.contains(key))
            }
        }
        return out
    }
}
