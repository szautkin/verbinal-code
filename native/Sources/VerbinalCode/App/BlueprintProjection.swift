// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import simd

/// A blueprint part IS a slab (R2): the projection gives each part a slab of its own — named after it, in its role's
/// colour, captioned with its role, tagged `[<id>, bp-<role>, blueprint]` so dependency rules can name it, claiming
/// the folders its code lives in (`boundPaths`), and standing on its role's tier (or its container's terrace).
/// Everything islands already do — moving, the card, the name pill, selection, Center & Fit, walk-throughs, rules,
/// files landing on it — then works for a planned part with no code of its own. Pure: (blueprint, catalog, overlay) → overlay.
///
/// The projection owns what it writes on its own slabs (name, colour, caption, rule, its tags); WHERE a slab stands
/// is the person's once it is placed — the projection places a part only when its slab is new (or re-composes when
/// containers grow/arrange).
enum BlueprintProjection {
    static let tag = "blueprint"
    static let containerPrefix = "container:"
    static let spacing: Float = 34      // between neighbouring parts along the build order (x)
    static let laneGap: Float = 30      // between lanes (z), when a spot is taken
    static let partRadius: Float = 7     // a planned part's slab: room for its role's silhouette to read from overview

    static func slabID(_ nodeID: String) -> String { Slab.keyPrefix + "bp-" + nodeID }
    static func containerKey(_ containerID: String) -> String { containerPrefix + containerID }
    static func containerID(ofKey key: String) -> String? {
        key.hasPrefix(containerPrefix) ? String(key.dropFirst(containerPrefix.count)) : nil
    }
    static func roleTag(_ shapeID: String) -> String { "bp-\(shapeID)" }

    static func project(_ g: BlueprintGraph?, catalog: ShapeCatalog, onto overlay: SceneOverlay,
                        resetPositions: Bool = false, autoComposeContainers: Bool = false) -> SceneOverlay {
        var o = overlay
        let nodes = g?.nodes ?? []
        let wanted = Set(nodes.map { slabID($0.id) })
        // Parts that are gone: their slabs, and everything the overlay kept for those islands.
        let gone = o.slabs.filter { $0.blueprintNode != nil && !wanted.contains($0.id) }.map(\.id)
        if !gone.isEmpty {
            o.slabs.removeAll { gone.contains($0.id) }
            for id in gone {
                o.plateOffsets[id] = nil; o.plateRotations[id] = nil; o.plateShapes[id] = nil
                o.islandTags[id] = nil; o.baseCaptions[id] = nil; o.hiddenIslands.remove(id)
            }
        }
        guard let g, !nodes.isEmpty else { return o }

        let existingIDs = Set(o.slabs.map(\.id))
        let existingBPCount = o.slabs.filter { $0.blueprintNode != nil }.count
        let addedAnyNewNode = nodes.contains { !existingIDs.contains(slabID($0.id)) }
        let collapsedContainers = Set(g.containers.filter(\.collapsed).map(\.id))
        let freshComposition = resetPositions || existingBPCount == 0
        let composed = BlueprintLayout.compose(g, catalog: catalog)

        let order = g.topologicalOrder().order
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let ranked = nodes.sorted { (rank[$0.id] ?? Int.max, $0.id) < (rank[$1.id] ?? Int.max, $0.id) }
        var nextOrder = (o.slabs.map(\.order).max() ?? -1) + 1
        var rightmost: Float? = o.slabs.filter { $0.blueprintNode != nil }.compactMap(\.centerX).max()

        // Only overwrite existing placed positions when the user explicitly requests Arrange (`resetPositions == true`),
        // or during initial untouched container scaffolding (`autoComposeContainers && addedAnyNewNode`).
        // Once the user has arranged, loaded from disk, or authored in the UI, all existing placements stay locked.
        let syncContainerPositions = resetPositions || (autoComposeContainers && !g.containers.isEmpty && addedAnyNewNode)

        for n in ranked {
            let id = slabID(n.id)
            let role = catalog[n.shapeID]
            let rule: GroupRule? = n.boundPaths.isEmpty ? nil : GroupRule(folders: n.boundPaths)
            let target = composed[n.id]
            let inCollapsed = n.container.map { collapsedContainers.contains($0) } ?? false
            if inCollapsed {
                o.hiddenIslands.insert(id)
            } else if n.container != nil {
                o.hiddenIslands.remove(id)
            }
            if let at = o.slabs.firstIndex(where: { $0.id == id }) {
                o.slabs[at].name = n.name
                o.slabs[at].colorHex = n.customColor ?? role?.color
                o.slabs[at].rule = rule
                o.slabs[at].blueprintNode = n.id
                if syncContainerPositions, let target {
                    o.slabs[at].centerX = target.x
                    o.slabs[at].centerZ = target.z
                    o.slabs[at].placed = true
                    o.plateOffsets[id] = target.y != 0 ? SIMD3<Float>(0, target.y, 0) : nil
                    if resetPositions { o.plateRotations[id] = nil }
                }
            } else {
                var s = Slab(id: id, name: n.name, rule: rule, colorHex: n.customColor ?? role?.color, order: nextOrder)
                nextOrder += 1
                s.blueprintNode = n.id
                var spot: SIMD2<Float>
                var resolvedLift: Float? = nil
                let occupied: [SIMD2<Float>] = o.slabs.compactMap { s in
                    guard let cx = s.centerX else { return nil }
                    return SIMD2<Float>(cx, s.centerZ ?? 0)
                }
                func isClear(_ p: SIMD2<Float>, minDist: Float = BlueprintLayout.minClearance) -> Bool {
                    occupied.allSatisfy { simd_distance($0, p) >= minDist }
                }
                if !freshComposition, !syncContainerPositions, let cid = n.container {
                    // Adding a new piece to an existing container while preserving user layout: anchor beside its LIVE
                    // siblings (growing vertically first so middle containers never invade neighboring foundations!).
                    let siblingIDs = Set(g.nodes.filter { $0.id != n.id && $0.container == cid }.map { slabID($0.id) })
                    let siblingSlabs = o.slabs.filter { siblingIDs.contains($0.id) && $0.centerX != nil }
                    if let chosen = Self.clearSpotInContainer(cid, excludingNode: n.id, in: g, overlay: o) {
                        spot = chosen
                        let sibY = siblingSlabs.compactMap { o.plateOffsets[$0.id]?.y }.min()
                        resolvedLift = sibY ?? (g.container(cid).map { $0.elevation + 0.5 })
                    } else if let target, isClear(SIMD2<Float>(target.x, target.z), minDist: BlueprintLayout.minClearance) {
                        spot = SIMD2<Float>(target.x, target.z)
                        resolvedLift = target.y
                    } else {
                        var candidate = SIMD2<Float>(rightmost.map { $0 + 76 } ?? (target?.x ?? 0), target?.z ?? 0)
                        while !isClear(candidate, minDist: BlueprintLayout.minClearance) {
                            candidate.x += 46
                        }
                        spot = candidate
                        resolvedLift = target?.y ?? (g.container(cid).map { $0.elevation + 0.5 })
                    }
                } else if (freshComposition || syncContainerPositions), let target {
                    spot = SIMD2<Float>(target.x, target.z)
                } else {
                    if let lane = n.lane, !lane.isEmpty {
                        let peers = g.nodes.filter { $0.id != n.id && $0.lane?.lowercased() == lane.lowercased() }
                        let peerSlabs = peers.compactMap { p in o.slabs.first { $0.id == slabID(p.id) && $0.centerX != nil } }
                        if let anchor = peerSlabs.max(by: { ($0.centerX ?? 0) < ($1.centerX ?? 0) }) {
                            spot = SIMD2<Float>((anchor.centerX ?? 0) + BlueprintLayout.baseSpacingX, anchor.centerZ ?? (target?.z ?? 0))
                        } else {
                            let col0X = occupied.map(\.x).min() ?? 0
                            let maxZ = occupied.map(\.y).max()
                            spot = SIMD2<Float>(col0X, maxZ.map { $0 + BlueprintLayout.laneGapZ } ?? (target?.z ?? 0))
                        }
                    } else if let target, isClear(SIMD2<Float>(target.x, target.z)) {
                        spot = SIMD2<Float>(target.x, target.z)
                    } else {
                        let idealZ = target?.z ?? 0
                        spot = SIMD2<Float>(rightmost.map { $0 + BlueprintLayout.baseSpacingX } ?? (target?.x ?? 0), idealZ)
                    }
                    while !isClear(spot) {
                        spot.x += BlueprintLayout.baseSpacingX * 0.5
                        if !isClear(spot) { spot.y += BlueprintLayout.laneGapZ * 0.5 }
                    }
                }
                rightmost = max(rightmost ?? spot.x, spot.x)
                s.centerX = spot.x; s.centerZ = spot.y; s.placed = true; s.radius = partRadius
                o.slabs.append(s)
                let lift = resolvedLift ?? target?.y ?? Float(role?.defaultElevation ?? 0)
                if lift != 0 { o.plateOffsets[id] = SIMD3<Float>(0, lift, 0) }
            }
            // Its three tags (plus current container tag if any) lead; stale `container-*` tags are cleared on transfer/detach.
            var own = [n.id, roleTag(n.shapeID), tag]
            if let cid = n.container, !cid.isEmpty { own.append("container-\(cid)") }
            o.islandTags[id] = own + (o.islandTags[id] ?? []).filter { !own.contains($0) && !$0.hasPrefix("container-") }
            if let role { o.baseCaptions[id] = "\(role.glyph2D) \(role.displayName)" }
        }
        return o
    }

    /// Finds a clean world-XZ slot for a piece joining container `cid` next to its live placed siblings — preferring
    /// vertical (Z) growth beside the rightmost column first so middle containers never invade neighboring foundations,
    /// while clearing all existing slabs and other containers' live footprints. Single source of truth shared by
    /// `BlueprintProjection.project` and `AppModel.assignBlueprintNode`.
    static func clearSpotInContainer(_ cid: String, excludingNode nodeID: String,
                                     in g: BlueprintGraph, overlay o: SceneOverlay) -> SIMD2<Float>? {
        let excludeSlab = slabID(nodeID)
        let siblingIDs = Set(g.nodes.filter { $0.id != nodeID && $0.container == cid }.map { slabID($0.id) })
        let siblingSlabs = o.slabs.filter { siblingIDs.contains($0.id) && $0.centerX != nil }
        guard !siblingSlabs.isEmpty else { return nil }

        let occupied: [SIMD2<Float>] = o.slabs.compactMap { s in
            guard s.id != excludeSlab, let cx = s.centerX else { return nil }
            return SIMD2<Float>(cx, s.centerZ ?? 0)
        }
        // Live padded bounding boxes of all OTHER expanded containers so we never walk into a neighbor.
        var otherBoxes: [(minX: Float, maxX: Float, minZ: Float, maxZ: Float)] = []
        for other in g.containers where other.id != cid {
            let memberIDs = Set(g.nodes.filter { $0.id != nodeID && $0.container == other.id }.map { slabID($0.id) })
            let pts = o.slabs.compactMap { s -> SIMD2<Float>? in
                guard memberIDs.contains(s.id), let cx = s.centerX else { return nil }
                return SIMD2<Float>(cx, s.centerZ ?? 0)
            }
            guard !pts.isEmpty else { continue }
            let padX = BlueprintLayout.containerPadX + 18
            let padZ = BlueprintLayout.containerPadZ + 18
            otherBoxes.append((
                minX: pts.map(\.x).min()! - padX,
                maxX: pts.map(\.x).max()! + padX,
                minZ: pts.map(\.y).min()! - padZ,
                maxZ: pts.map(\.y).max()! + padZ
            ))
        }
        func clearOfOthers(_ p: SIMD2<Float>) -> Bool {
            !otherBoxes.contains { p.x >= $0.minX && p.x <= $0.maxX && p.y >= $0.minZ && p.y <= $0.maxZ }
        }
        func clearOfSlabs(_ p: SIMD2<Float>, minDist: Float) -> Bool {
            occupied.allSatisfy { simd_distance($0, p) >= minDist }
        }

        let xs = siblingSlabs.compactMap(\.centerX)
        let zs = siblingSlabs.map { $0.centerZ ?? 0 }
        let maxX = xs.max() ?? 0
        let minX = xs.min() ?? 0
        let minZ = zs.min() ?? 0
        let maxZ = zs.max() ?? 0
        let meanX = (minX + maxX) * 0.5
        let meanZ = zs.reduce(0, +) / Float(zs.count)

        var candidates: [SIMD2<Float>] = [
            SIMD2<Float>(maxX, maxZ + 46),
            SIMD2<Float>(maxX, minZ - 46),
            SIMD2<Float>(maxX + 46, meanZ),
            SIMD2<Float>(meanX, maxZ + 46),
            SIMD2<Float>(meanX, minZ - 46),
        ]
        for k in 1...6 {
            let dz = Float(k) * 46
            candidates.append(SIMD2<Float>(maxX, maxZ + 46 + dz))
            candidates.append(SIMD2<Float>(maxX, minZ - 46 - dz))
            candidates.append(SIMD2<Float>(maxX + 46, meanZ + dz))
            candidates.append(SIMD2<Float>(maxX + 46, meanZ - dz))
            candidates.append(SIMD2<Float>(meanX, maxZ + 46 + dz))
            candidates.append(SIMD2<Float>(meanX, minZ - 46 - dz))
        }
        if let best = candidates.first(where: { clearOfSlabs($0, minDist: 38) && clearOfOthers($0) }) {
            return best
        }
        if let fallback = candidates.first(where: { clearOfSlabs($0, minDist: 34) }) {
            return fallback
        }
        return SIMD2<Float>(maxX, maxZ + 46)
    }

    /// The part a slab stands for, if it is a blueprint slab.
    static func nodeID(ofSlab key: String) -> String? {
        key.hasPrefix(Slab.keyPrefix + "bp-") ? String(key.dropFirst(Slab.keyPrefix.count + 3)) : nil
    }
}
