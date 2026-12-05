// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import simd

/// A blueprint part IS a slab (R2): the projection gives each part a slab of its own — named after it, in its role's
/// colour, captioned with its role, tagged `[<id>, bp-<role>, blueprint]` so dependency rules can name it, claiming
/// the folders its code lives in (`boundPaths`), and standing on its role's tier. Everything islands already do —
/// moving, the card, the name pill, selection, Center & Fit, walk-throughs, rules, files landing on it — then works
/// for a planned part with no code of its own. Pure: (blueprint, catalog, overlay) → overlay.
///
/// The projection owns what it writes on its own slabs (name, colour, caption, rule, its three tags); WHERE a slab
/// stands is the person's once it is placed — the projection places a part only when its slab is new.
enum BlueprintProjection {
    static let tag = "blueprint"
    static let spacing: Float = 34      // between neighbouring parts along the build order (x)
    static let laneGap: Float = 30      // between lanes (z), when a spot is taken
    static let partRadius: Float = 7     // a planned part's slab: room for its role's silhouette to read from overview

    static func slabID(_ nodeID: String) -> String { Slab.keyPrefix + "bp-" + nodeID }
    static func roleTag(_ shapeID: String) -> String { "bp-\(shapeID)" }

    static func project(_ g: BlueprintGraph?, catalog: ShapeCatalog, onto overlay: SceneOverlay) -> SceneOverlay {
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

        let order = g.topologicalOrder().order
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let ranked = nodes.sorted { (rank[$0.id] ?? Int.max, $0.id) < (rank[$1.id] ?? Int.max, $1.id) }
        var nextOrder = (o.slabs.map(\.order).max() ?? -1) + 1
        // A new part goes right of the rightmost part already planned (parts arrive one by one, in the order they are
        // thought of); several new at once (a file with no layout yet) go left → right in build order.
        var rightmost: Float? = o.slabs.filter { $0.blueprintNode != nil }.compactMap(\.centerX).max()

        for n in ranked {
            let id = slabID(n.id)
            let role = catalog[n.shapeID]
            let rule: GroupRule? = n.boundPaths.isEmpty ? nil : GroupRule(folders: n.boundPaths)
            if let at = o.slabs.firstIndex(where: { $0.id == id }) {
                o.slabs[at].name = n.name
                o.slabs[at].colorHex = role?.color
                o.slabs[at].rule = rule
                o.slabs[at].blueprintNode = n.id
            } else {
                var s = Slab(id: id, name: n.name, rule: rule, colorHex: role?.color, order: nextOrder)
                nextOrder += 1
                s.blueprintNode = n.id
                // Natural mapping (spec 01 §1.3): left → right is the build order, height is the role's tier. A spot
                // another island already holds moves the part to the next lane.
                var spot = SIMD2<Float>(rightmost.map { $0 + spacing } ?? 0, 0)
                rightmost = spot.x
                while o.slabs.contains(where: { $0.centerX != nil && simd_distance(SIMD2($0.centerX!, $0.centerZ ?? 0), spot) < spacing * 0.7 }) {
                    spot.y += laneGap
                }
                s.centerX = spot.x; s.centerZ = spot.y; s.placed = true; s.radius = partRadius
                o.slabs.append(s)
                let lift = Float(role?.defaultElevation ?? 0)
                if lift != 0 { o.plateOffsets[id] = SIMD3<Float>(0, lift, 0) }
            }
            // Its three tags lead; any the person added stay after them.
            let own = [n.id, roleTag(n.shapeID), tag]
            o.islandTags[id] = own + (o.islandTags[id] ?? []).filter { !own.contains($0) }
            if let role { o.baseCaptions[id] = "\(role.glyph2D) \(role.displayName)" }
        }
        return o
    }

    /// The part a slab stands for, if it is a blueprint slab.
    static func nodeID(ofSlab key: String) -> String? {
        key.hasPrefix(Slab.keyPrefix + "bp-") ? String(key.dropFirst(Slab.keyPrefix.count + 3)) : nil
    }
}
