// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

/// Deterministic 3D architectural spatial composition engine for Blueprint Mode.
///
/// Combines **explicit software architecture patterns** (`BlueprintPattern`: `pipeline`, `vertical_slices`, `layered`,
/// `hexagonal`, `hub_and_spoke`) with **baked-in spatial art rules** so every blueprint reads like an intentional
/// architectural diagram — never an overlapping pile of shapes:
///
/// 1. **Gallery 3/4 Hero View (`-8°` azimuth, `44.7°` elevation)** — eliminates the `~30°` vertical-tier sightline
///    eclipse where a tier-20 shape in one lane hides a tier-0 store behind it, and opens generous vertical canvas
///    for parallel swimlanes.
/// 2. **Architecture-Pattern Grammar** — places components according to the chosen pattern (`vertical_slices`,
///    `layered`, `hexagonal`, `hub_and_spoke`, or Sugiyama `pipeline`).
/// 3. **Generous Negative-Space Rhythm** — ample horizontal (`64–78`) and lane (`60`) corridors so floating component
///    names and wire labels breathe cleanly without culling.
/// 4. **Sightline Anti-Eclipse Pass** — checks every pair of 3D placements projected onto the hero camera's orthogonal
///    image plane and nudges colliding sightlines apart so no tall shape ever eclipses a shorter shape behind it.
/// 5. **Balanced Origin Centering** — centers the final bounding frame around `(0, 0)` for balanced gallery framing.
enum BlueprintLayout {
    /// Gallery 3/4 architectural hero view (`-8°` azimuth, `44.7°` elevation): crisp depth separation across all 3 tiers.
    static let heroDirection: (azimuth: Float, elevation: Float) = (azimuth: -0.14, elevation: 0.78)

    static let baseSpacingX: Float = 64
    static let maxSpacingX: Float = 78
    static let laneGapZ: Float = 60
    static let minClearance: Float = 40
    /// Minimum separation in the hero camera's orthogonal image plane (world-equivalent units) so shapes never overlap visually.
    static let minSightlineSeparation: Float = 30

    struct Placement: Equatable {
        var x: Float
        var y: Float
        var z: Float
        var column: Int
    }

    /// World-space architectural platform box for one `BlueprintContainer` (expanded floor plinth or collapsed monolith).
    struct PlatformBox: Equatable {
        var id: String
        var name: String
        var subtitle: String
        var colorHex: String
        var minX: Float
        var maxX: Float
        var minZ: Float
        var maxZ: Float
        var y: Float
        var collapsed: Bool
        var childCount: Int
        var shape: PlateShape = .rect
        var scale: Float = 1.0
        var centerX: Float { (minX + maxX) * 0.5 }
        var centerZ: Float { (minZ + maxZ) * 0.5 }
        var width: Float { maxX - minX }
        var depth: Float { maxZ - minZ }
    }

    struct ContainerLayout: Equatable {
        var placements: [String: Placement]
        var platforms: [PlatformBox]
    }

    static let containerGapX: Float = 54
    static let monolithGapX: Float = 84
    static let containerPadX: Float = 26
    static let containerPadZ: Float = 28
    static let containerInternalX: Float = 62
    static let containerInternalZ: Float = 62
    static let monolithHalfW: Float = 24
    static let monolithHalfD: Float = 20

    /// Composes both part placements and architectural container platforms when `graph.containers` is non-empty;
    /// falls back to flat pattern composition (`platforms: []`) when no containers are declared. Pure & deterministic.
    static func composeWithContainers(_ graph: BlueprintGraph, catalog: ShapeCatalog,
                                      pattern explicit: BlueprintPattern? = nil) -> ContainerLayout {
        guard !graph.containers.isEmpty else {
            return ContainerLayout(placements: composeFlat(graph, catalog: catalog, pattern: explicit), platforms: [])
        }

        let orderedContainers = graph.containers.sorted { ($0.order, $0.id) < ($1.order, $1.id) }
        let nodes = graph.nodes
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let forwardEdges = graph.edges.filter { $0.kind != .feedback && byID[$0.from] != nil && byID[$0.to] != nil }
        let (parents, children) = adjacency(forwardEdges)

        var placements: [String: Placement] = [:]
        var platforms: [PlatformBox] = []
        var cursorX: Float = 0
        var globalCol = 0

        // Pre-pass: compute rough per-container column groupings so cross-container barycenters can align lanes cleanly.
        var colsByContainer: [String: [[String]]] = [:]
        for c in orderedContainers {
            let members = nodes.filter { $0.container == c.id }
            guard !c.collapsed, !members.isEmpty else {
                colsByContainer[c.id] = []
                continue
            }
            colsByContainer[c.id] = internalColumns(for: members, forwardEdges: forwardEdges)
        }
        // Build combined column list across expanded containers for 2-pass barycenter crossing minimization.
        var allCols: [(containerID: String, colIdx: Int, ids: [String])] = []
        for c in orderedContainers {
            for (ci, ids) in (colsByContainer[c.id] ?? []).enumerated() {
                allCols.append((c.id, ci, ids))
            }
        }
        if allCols.count > 1 {
            func ranks() -> [String: Float] {
                var r: [String: Float] = [:]
                for entry in allCols {
                    let n = Float(max(entry.ids.count - 1, 1))
                    for (i, id) in entry.ids.enumerated() {
                        r[id] = entry.ids.count == 1 ? 0.5 : Float(i) / n
                    }
                }
                return r
            }
            func roleTie(_ id: String) -> Float { Float(10 - roleLayerIndex(byID[id]?.shapeID ?? "")) }
            for _ in 0..<2 {
                for i in 1..<allCols.count {
                    allCols[i].ids = sortByBarycenter(allCols[i].ids, neighborsOf: { parents[$0] ?? [] },
                                                      rankInAll: ranks(), elev: roleTie)
                }
                for i in (0..<(allCols.count - 1)).reversed() {
                    allCols[i].ids = sortByBarycenter(allCols[i].ids, neighborsOf: { children[$0] ?? [] },
                                                      rankInAll: ranks(), elev: roleTie)
                }
            }
            for entry in allCols {
                colsByContainer[entry.containerID]?[entry.colIdx] = entry.ids
            }
        }

        // Lay out each container platform cleanly left → right with generous boulevard gaps.
        for c in orderedContainers {
            let members = nodes.filter { $0.container == c.id }
            let cols = colsByContainer[c.id] ?? []
            if c.collapsed || members.isEmpty {
                let cx = cursorX + monolithHalfW
                let box = PlatformBox(id: c.id, name: c.name, subtitle: c.subtitle, colorHex: c.color,
                                      minX: cx - monolithHalfW, maxX: cx + monolithHalfW,
                                      minZ: -monolithHalfD, maxZ: monolithHalfD,
                                      y: c.elevation, collapsed: true, childCount: members.count,
                                      shape: c.shape, scale: c.scale)
                platforms.append(box)
                for m in members {
                    placements[m.id] = Placement(x: cx, y: c.elevation + 0.5, z: 0, column: globalCol)
                }
                cursorX = box.maxX + monolithGapX
                globalCol += 1
            } else {
                let colCount = max(cols.count, 1)
                let maxRows = cols.map(\.count).max() ?? 1
                let contentW = Float(max(colCount - 1, 0)) * containerInternalX
                let contentD = Float(max(maxRows - 1, 0)) * containerInternalZ
                let minX = cursorX
                let firstColX = minX + containerPadX
                let maxX = firstColX + contentW + containerPadX
                let halfD = contentD * 0.5 + containerPadZ

                for (ci, col) in cols.enumerated() {
                    let x = firstColX + Float(ci) * containerInternalX
                    for (ri, id) in col.enumerated() {
                        let z = (Float(ri) - Float(col.count - 1) * 0.5) * containerInternalZ
                        placements[id] = Placement(x: x, y: c.elevation + 0.5, z: z, column: globalCol + ci)
                    }
                }
                let box = PlatformBox(id: c.id, name: c.name, subtitle: c.subtitle, colorHex: c.color,
                                      minX: minX, maxX: maxX, minZ: -halfD, maxZ: halfD,
                                      y: c.elevation, collapsed: false, childCount: members.count,
                                      shape: c.shape, scale: c.scale)
                platforms.append(box)
                cursorX = maxX + containerGapX
                globalCol += colCount
            }
        }

        // Any nodes not assigned to a container trail cleanly on the east side.
        let containerIDs = Set(orderedContainers.map(\.id))
        let loose = nodes.filter { n in n.container.map { !containerIDs.contains($0) } ?? true }.sorted { $0.id < $1.id }
        if !loose.isEmpty {
            let x = cursorX + containerPadX
            for (i, n) in loose.enumerated() {
                let z = (Float(i) - Float(loose.count - 1) * 0.5) * containerInternalZ
                let y = Float(catalog[n.shapeID]?.defaultElevation ?? 0)
                placements[n.id] = Placement(x: x, y: y, z: z, column: globalCol)
            }
        }

        // Re-center the entire multi-container composition cleanly around (0, 0).
        let allMinX = min(platforms.map(\.minX).min() ?? .greatestFiniteMagnitude,
                          placements.values.map(\.x).min() ?? .greatestFiniteMagnitude)
        let allMaxX = max(platforms.map(\.maxX).max() ?? -.greatestFiniteMagnitude,
                          placements.values.map(\.x).max() ?? -.greatestFiniteMagnitude)
        let allMinZ = min(platforms.map(\.minZ).min() ?? .greatestFiniteMagnitude,
                          placements.values.map(\.z).min() ?? .greatestFiniteMagnitude)
        let allMaxZ = max(platforms.map(\.maxZ).max() ?? -.greatestFiniteMagnitude,
                          placements.values.map(\.z).max() ?? -.greatestFiniteMagnitude)
        let midX = allMinX.isFinite && allMaxX.isFinite ? (allMinX + allMaxX) * 0.5 : 0
        let midZ = allMinZ.isFinite && allMaxZ.isFinite ? (allMinZ + allMaxZ) * 0.5 : 0

        for id in placements.keys {
            placements[id]!.x -= midX
            placements[id]!.z -= midZ
        }
        for i in platforms.indices {
            platforms[i].minX -= midX; platforms[i].maxX -= midX
            platforms[i].minZ -= midZ; platforms[i].maxZ -= midZ
        }
        return ContainerLayout(placements: placements, platforms: platforms)
    }

    /// Computes live world-space `PlatformBox`es wrapping actual slab coordinates on the board (so if a person drags a
    /// part inside a container, its architectural floor stays cleanly wrapped around its members).
    static func livePlatforms(for graph: BlueprintGraph, slabs: [Slab], plateOffsets: [String: SIMD3<Float>],
                              catalog: ShapeCatalog) -> [PlatformBox] {
        guard !graph.containers.isEmpty else { return [] }
        let ideal = composeWithContainers(graph, catalog: catalog).platforms
        let idealByID = Dictionary(uniqueKeysWithValues: ideal.map { ($0.id, $0) })
        let slabByID = Dictionary(uniqueKeysWithValues: slabs.map { ($0.id, $0) })
        return graph.containers.sorted { ($0.order, $0.id) < ($1.order, $1.id) }.compactMap { c in
            guard var box = idealByID[c.id] else { return nil }
            let members = graph.nodes.filter { $0.container == c.id }
            let s = min(max(c.scale, 0.65), 2.0)
            box.shape = c.shape
            box.scale = s
            let pts: [SIMD3<Float>] = members.compactMap { n in
                let sid = BlueprintProjection.slabID(n.id)
                guard let slab = slabByID[sid], let cx = slab.centerX else { return nil }
                let y = plateOffsets[sid]?.y ?? (c.elevation + 0.5)
                return SIMD3<Float>(cx, y, slab.centerZ ?? 0)
            }
            if c.collapsed {
                let halfW = monolithHalfW * s, halfD = monolithHalfD * s
                if !pts.isEmpty {
                    // Anchor the collapsed monolith right at the live centroid of its member slabs so user spatial
                    // rearrangements survive Detailed → Overview → Detailed (and dragging in Overview shifts members
                    // via movePlate in lockstep without double-offsetting).
                    let cx = (pts.map(\.x).min()! + pts.map(\.x).max()!) * 0.5
                    let cz = (pts.map(\.z).min()! + pts.map(\.z).max()!) * 0.5
                    let y = (pts.map(\.y).min() ?? (c.elevation + 0.5)) - 0.5
                    box.minX = cx - halfW; box.maxX = cx + halfW
                    box.minZ = cz - halfD; box.maxZ = cz + halfD
                    box.y = y
                } else {
                    if let off = plateOffsets[BlueprintProjection.containerKey(c.id)] {
                        box.minX += off.x; box.maxX += off.x
                        box.minZ += off.z; box.maxZ += off.z
                        box.y += off.y
                    }
                    let cx = box.centerX, cz = box.centerZ
                    box.minX = cx - halfW; box.maxX = cx + halfW
                    box.minZ = cz - halfD; box.maxZ = cz + halfD
                }
                return box
            }
            if pts.isEmpty {
                if let off = plateOffsets[BlueprintProjection.containerKey(c.id)] {
                    box.minX += off.x; box.maxX += off.x
                    box.minZ += off.z; box.maxZ += off.z
                    box.y += off.y
                }
                if abs(s - 1.0) > 0.001 {
                    let cx = box.centerX, cz = box.centerZ
                    let hw = box.width * 0.5 * s, hd = box.depth * 0.5 * s
                    box.minX = cx - hw; box.maxX = cx + hw
                    box.minZ = cz - hd; box.maxZ = cz + hd
                }
                return box
            }
            let rawMinX = pts.map(\.x).min()!, rawMaxX = pts.map(\.x).max()!
            let rawMinZ = pts.map(\.z).min()!, rawMaxZ = pts.map(\.z).max()!
            let baseHalfW = (rawMaxX - rawMinX) * 0.5 + containerPadX
            let baseHalfD = (rawMaxZ - rawMinZ) * 0.5 + containerPadZ
            let minHalfW = (rawMaxX - rawMinX) * 0.5 + 12
            let minHalfD = (rawMaxZ - rawMinZ) * 0.5 + 12
            let cx = (rawMinX + rawMaxX) * 0.5, cz = (rawMinZ + rawMaxZ) * 0.5
            let halfW = max(minHalfW, baseHalfW * s)
            let halfD = max(minHalfD, baseHalfD * s)
            box.minX = cx - halfW; box.maxX = cx + halfW
            box.minZ = cz - halfD; box.maxZ = cz + halfD
            box.y = (pts.map(\.y).min() ?? c.elevation) - 0.5
            return box
        }
    }

    private static func internalColumns(for members: [BlueprintNode], forwardEdges: [BlueprintEdge]) -> [[String]] {
        let memberIDs = Set(members.map(\.id))
        let byID = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0) })
        let internalEdges = forwardEdges.filter { memberIDs.contains($0.from) && memberIDs.contains($0.to) && $0.from != $0.to }

        // Start from role-strata rank so Routes → ClientState, Middleware → Endpoints → Services align naturally even
        // before every wire is drawn, then advance any downstream node strictly right of its internal upstream callers.
        var col: [String: Int] = Dictionary(uniqueKeysWithValues: members.map { ($0.id, roleLayerIndex($0.shapeID)) })
        for _ in 0..<members.count {
            var changed = false
            for e in internalEdges {
                let cu = col[e.from] ?? 0
                if (col[e.to] ?? 0) <= cu {
                    col[e.to] = cu + 1
                    changed = true
                }
            }
            if !changed { break }
        }
        // Collapse empty rank indices to tight consecutive columns 0..<k.
        let used = Set(col.values).sorted()
        return used.map { rank in
            members.filter { col[$0.id] == rank }.map(\.id).sorted { a, b in
                let la = byID[a]?.lane ?? "", lb = byID[b]?.lane ?? ""
                if la != lb { return la < lb }
                return a < b
            }
        }
    }

    /// Composes every part in `graph` into balanced 3D `(x, y, z)` placements using `pattern` (defaulting to
    /// `graph.project.pattern ?? .pipeline`, or container-terrace layout when `graph.containers` is non-empty).
    static func compose(_ graph: BlueprintGraph, catalog: ShapeCatalog, pattern explicit: BlueprintPattern? = nil) -> [String: Placement] {
        if !graph.containers.isEmpty {
            return composeWithContainers(graph, catalog: catalog, pattern: explicit).placements
        }
        return composeFlat(graph, catalog: catalog, pattern: explicit)
    }

    private static func composeFlat(_ graph: BlueprintGraph, catalog: ShapeCatalog, pattern explicit: BlueprintPattern? = nil) -> [String: Placement] {
        let nodes = graph.nodes
        guard !nodes.isEmpty else { return [:] }
        let activePattern = explicit ?? graph.project.pattern ?? .pipeline

        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let forwardEdges = graph.edges.filter { $0.kind != .feedback && byID[$0.from] != nil && byID[$0.to] != nil }
        func elev(_ id: String) -> Float { Float(catalog[byID[id]?.shapeID ?? ""]?.defaultElevation ?? 0) }
        let maxNameLen = nodes.map(\.name.count).max() ?? 12
        let spacingX = min(maxSpacingX, max(baseSpacingX, baseSpacingX + Float(max(0, maxNameLen - 18)) * 0.65))

        var placements: [String: Placement]
        switch activePattern {
        case .pipeline:
            placements = composePipeline(nodes: nodes, forwardEdges: forwardEdges, graph: graph,
                                         catalog: catalog, elev: elev, spacingX: spacingX)
        case .verticalSlices:
            placements = composeVerticalSlices(nodes: nodes, forwardEdges: forwardEdges, graph: graph,
                                               catalog: catalog, elev: elev, spacingX: spacingX)
        case .layered:
            placements = composeLayered(nodes: nodes, forwardEdges: forwardEdges, byID: byID,
                                        elev: elev, spacingX: spacingX)
        case .hexagonal:
            placements = composeHexagonal(nodes: nodes, forwardEdges: forwardEdges, byID: byID,
                                          elev: elev, spacingX: spacingX)
        case .hubAndSpoke:
            placements = composeHubAndSpoke(nodes: nodes, forwardEdges: forwardEdges, byID: byID,
                                            elev: elev, spacingX: spacingX)
        }

        // Spatial Art Pass 1: Subtle amphitheater depth stagger (keep subtle so it enhances depth without creating eclipses).
        for id in placements.keys.sorted() {
            let y = placements[id]!.y
            placements[id]!.z += (y >= 15 ? -4 : (y <= 0 ? 4 : 0))
        }

        // Spatial Art Pass 2: Enforce minimum XZ clearance AND hero-camera sightline separation (zero eclipsed shapes).
        enforceClearanceAndSightlines(&placements, orderedIDs: nodes.map(\.id).sorted())

        // Spatial Art Pass 3: Re-center composition around the origin for balanced gallery framing.
        let xs = placements.values.map(\.x), zs = placements.values.map(\.z)
        let midX = ((xs.min() ?? 0) + (xs.max() ?? 0)) * 0.5
        let midZ = ((zs.min() ?? 0) + (zs.max() ?? 0)) * 0.5
        for id in placements.keys {
            placements[id]!.x -= midX
            placements[id]!.z -= midZ
        }
        return placements
    }

    // MARK: - Pattern 1: Pipeline / Sugiyama Flow

    private static func composePipeline(nodes: [BlueprintNode], forwardEdges: [BlueprintEdge], graph: BlueprintGraph,
                                        catalog: ShapeCatalog, elev: (String) -> Float, spacingX: Float) -> [String: Placement] {
        let colByID = assignColumns(nodes: nodes, edges: forwardEdges, graph: graph, catalog: catalog)
        let maxCol = colByID.values.max() ?? 0
        var columns = Array(repeating: [String](), count: maxCol + 1)
        for n in nodes { columns[colByID[n.id] ?? 0].append(n.id) }
        for c in columns.indices {
            columns[c].sort { (elev($0), $1) > (elev($1), $0) }
        }
        let (parents, children) = adjacency(forwardEdges)
        if maxCol > 0 {
            for _ in 0..<2 {
                for c in 1...maxCol {
                    columns[c] = sortByBarycenter(columns[c], neighborsOf: { parents[$0] ?? [] },
                                                  rankInAll: laneRanks(columns), elev: elev)
                }
                for c in (0..<maxCol).reversed() {
                    columns[c] = sortByBarycenter(columns[c], neighborsOf: { children[$0] ?? [] },
                                                  rankInAll: laneRanks(columns), elev: elev)
                }
            }
        }
        return gridPlacements(columns: columns, parents: parents, children: children,
                              elev: elev, spacingX: spacingX, laneGap: laneGapZ, pullNarrowColumns: true)
    }

    // MARK: - Pattern 2: Vertical Slices / CQRS

    private static func composeVerticalSlices(nodes: [BlueprintNode], forwardEdges: [BlueprintEdge], graph: BlueprintGraph,
                                              catalog: ShapeCatalog, elev: (String) -> Float, spacingX: Float) -> [String: Placement] {
        // Assign each node to a named horizontal swimlane: explicit `node.lane` wins, otherwise infer from root/flow.
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        let (parents, children) = adjacency(forwardEdges)
        var laneKeyOf: [String: String] = [:]
        var laneOrder: [String] = []
        func registerLane(_ key: String) {
            if !laneOrder.contains(key) { laneOrder.append(key) }
        }

        // First honor explicit lanes (preserving stable alphabetical/role order).
        for n in nodes.sorted(by: { $0.id < $1.id }) {
            if let l = n.lane?.trimmingCharacters(in: .whitespacesAndNewlines), !l.isEmpty {
                let normalized = l.lowercased()
                laneKeyOf[n.id] = normalized
                registerLane(normalized)
            }
        }
        // Next propagate from named flows (in flow id order) for nodes without an explicit lane.
        for flow in graph.flows.sorted(by: { $0.id < $1.id }) {
            let steps = graph.steps(of: flow)
            var assignedAny = false
            for id in steps where laneKeyOf[id] == nil {
                laneKeyOf[id] = flow.id
                assignedAny = true
            }
            if assignedAny { registerLane(flow.id) }
        }
        // Finally, assign remaining nodes by their earliest upstream root (or own id for isolated nodes).
        let topo = graph.topologicalOrder().order
        for id in topo where laneKeyOf[id] == nil {
            if let inherited = (parents[id] ?? []).compactMap({ laneKeyOf[$0] }).first {
                laneKeyOf[id] = inherited
            } else {
                let fallback = "slice_\(id)"
                laneKeyOf[id] = fallback
                registerLane(fallback)
            }
        }
        for n in nodes where laneKeyOf[n.id] == nil {
            let fallback = "slice_\(n.id)"
            laneKeyOf[n.id] = fallback
            registerLane(fallback)
        }

        // Column = topological stage inside the slice (or role rank if unwired).
        let colByID: [String: Int]
        if forwardEdges.isEmpty {
            colByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, roleLayerIndex($0.shapeID)) })
        } else {
            colByID = assignColumns(nodes: nodes, edges: forwardEdges, graph: graph, catalog: catalog)
        }

        // Order lanes to minimize cross-lane wire span (exact optimal permutation for <= 6 lanes, greedy otherwise)
        // so slices sharing cross-lane calls (e.g. Read↔Write via PostStore, Write↔Auth via Crypto) sit adjacent with 0 crossings.
        laneOrder = orderLanesForMinCrossings(laneOrder, laneKeyOf: laneKeyOf, forwardEdges: forwardEdges)

        // Place lanes symmetrically in Z with generous spacing.
        let sliceGap = laneGapZ + 4
        let laneIndex = Dictionary(uniqueKeysWithValues: laneOrder.enumerated().map { ($1, $0) })
        let laneCount = max(laneOrder.count, 1)

        var out: [String: Placement] = [:]
        // Track nodes sharing the same (lane, column) and order them by parent-lane barycenter so any node with a
        // cross-lane caller sits on the side of the cell facing that caller (eliminating intra-cell wire crossings).
        var cellGroups: [String: [String]] = [:]
        for n in nodes {
            let l = laneKeyOf[n.id] ?? ""
            let c = colByID[n.id] ?? 0
            cellGroups["\(l)#\(c)", default: []].append(n.id)
        }
        func neighborLaneMean(_ id: String) -> Float {
            let nbrs = (parents[id] ?? []) + (children[id] ?? [])
            let vals = nbrs.compactMap { laneKeyOf[$0].flatMap { laneIndex[$0] } }.map(Float.init)
            if vals.isEmpty { return Float(laneKeyOf[id].flatMap { laneIndex[$0] } ?? 0) }
            return vals.reduce(0, +) / Float(vals.count)
        }
        for (key, ids) in cellGroups {
            cellGroups[key] = ids.sorted { a, b in
                let ma = neighborLaneMean(a), mb = neighborLaneMean(b)
                if abs(ma - mb) > 1e-4 { return ma < mb }
                let ea = elev(a), eb = elev(b)
                if ea != eb { return ea > eb }
                return a < b
            }
        }

        let maxCol = colByID.values.max() ?? 0
        for n in nodes {
            let c = colByID[n.id] ?? 0
            let l = laneKeyOf[n.id] ?? ""
            let li = laneIndex[l] ?? 0
            var z = (Float(li) - Float(laneCount - 1) * 0.5) * sliceGap
            // Shared sink/adapter whose parents span multiple lanes (and with no explicit lane): center between its parents.
            let pLanes = Set((parents[n.id] ?? []).compactMap { laneKeyOf[$0] })
            if (n.lane ?? "").isEmpty, pLanes.count > 1, (children[n.id] ?? []).isEmpty {
                let meanIdx = pLanes.compactMap { laneIndex[$0] }.map(Float.init).reduce(0, +) / Float(pLanes.count)
                z = (meanIdx - Float(laneCount - 1) * 0.5) * sliceGap
            }
            let cell = cellGroups["\(l)#\(c)"] ?? [n.id]
            if cell.count > 1, let sub = cell.firstIndex(of: n.id) {
                z += (Float(sub) - Float(cell.count - 1) * 0.5) * (minClearance + 6)
            }
            let x = (Float(c) - Float(maxCol) * 0.5) * spacingX
            out[n.id] = Placement(x: x, y: elev(n.id), z: z, column: c)
        }
        _ = byID
        return out
    }

    // MARK: - Pattern 3: Layered / N-Tier

    private static func composeLayered(nodes: [BlueprintNode], forwardEdges: [BlueprintEdge],
                                       byID: [String: BlueprintNode], elev: (String) -> Float,
                                       spacingX: Float) -> [String: Placement] {
        // Strict architectural strata: View (0) → Entry (1) → Decision (2) → Process (3) → Store/External (4).
        var rawBuckets: [Int: [String]] = [:]
        for n in nodes {
            rawBuckets[roleLayerIndex(n.shapeID), default: []].append(n.id)
        }
        let usedStrata = rawBuckets.keys.sorted()
        var columns: [[String]] = usedStrata.map { stratum in
            (rawBuckets[stratum] ?? []).sorted { a, b in
                let la = byID[a]?.lane ?? "", lb = byID[b]?.lane ?? ""
                if la != lb { return la < lb }
                let ea = elev(a), eb = elev(b)
                if ea != eb { return ea > eb }
                return a < b
            }
        }
        let (parents, children) = adjacency(forwardEdges)
        if columns.count > 1 {
            for _ in 0..<2 {
                for c in 1..<columns.count {
                    columns[c] = sortByBarycenter(columns[c], neighborsOf: { parents[$0] ?? [] },
                                                  rankInAll: laneRanks(columns), elev: elev)
                }
                for c in (0..<(columns.count - 1)).reversed() {
                    columns[c] = sortByBarycenter(columns[c], neighborsOf: { children[$0] ?? [] },
                                                  rankInAll: laneRanks(columns), elev: elev)
                }
            }
        }
        return gridPlacements(columns: columns, parents: parents, children: children,
                              elev: elev, spacingX: spacingX + 4, laneGap: laneGapZ, pullNarrowColumns: false)
    }

    // MARK: - Pattern 4: Hexagonal / Ports & Adapters

    private static func composeHexagonal(nodes: [BlueprintNode], forwardEdges: [BlueprintEdge],
                                         byID: [String: BlueprintNode], elev: (String) -> Float,
                                         spacingX: Float) -> [String: Placement] {
        // Core = process / decision (or explicit lane "core"); Driving = view / entry (west arc); Driven = store / external (east arc).
        var views: [String] = [], entries: [String] = [], core: [String] = [], driven: [String] = []
        for n in nodes.sorted(by: { $0.id < $1.id }) {
            let lane = n.lane?.lowercased()
            if lane == "core" { core.append(n.id); continue }
            switch n.shapeID {
            case "view":              views.append(n.id)
            case "entry":             entries.append(n.id)
            case "store", "external": driven.append(n.id)
            default:                  core.append(n.id)
            }
        }
        // Order core nodes to minimize wire crossings between driving ports, core, and driven adapters
        // (exact optimal permutation for <= 6 core parts), then order outer arcs by barycenter against core.
        let (parents, children) = adjacency(forwardEdges)
        func neighborScore(_ id: String, against list: [String]) -> Float {
            let idx = Dictionary(uniqueKeysWithValues: list.enumerated().map { ($1, Float($0)) })
            let nbrs = ((parents[id] ?? []) + (children[id] ?? [])).compactMap { idx[$0] }
            return nbrs.isEmpty ? Float(list.count) * 0.5 : nbrs.reduce(0, +) / Float(nbrs.count)
        }
        if core.count > 1, core.count <= 6 {
            let coreSet = Set(core)
            // Build an optimal permutation of `core` that keeps connected core peers adjacent and places
            // shared-adapter hubs (e.g. a Decision gate connected to both core & crypto) in the center.
            func coreCost(_ order: [String]) -> Int {
                let cIdx = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
                let dSorted = driven.sorted { (neighborScore($0, against: order), $0) < (neighborScore($1, against: order), $1) }
                let eSorted = entries.sorted { (neighborScore($0, against: order), $0) < (neighborScore($1, against: order), $1) }
                var pts: [String: SIMD2<Float>] = [:]
                for (i, id) in order.enumerated() { pts[id] = SIMD2(0, Float(i) * 60) }
                for (i, id) in eSorted.enumerated() { pts[id] = SIMD2(-80, (Float(i) - Float(eSorted.count - 1) * 0.5) * 60 + Float(order.count - 1) * 30) }
                for (i, id) in dSorted.enumerated() { pts[id] = SIMD2(80, (Float(i) - Float(dSorted.count - 1) * 0.5) * 60 + Float(order.count - 1) * 30) }
                let cross = forwardWireCrossings(edges: forwardEdges, positions: pts)
                var span = 0
                for e in forwardEdges where coreSet.contains(e.from) && coreSet.contains(e.to) {
                    if let a = cIdx[e.from], let b = cIdx[e.to] { span += abs(a - b) }
                }
                return cross * 100 + span
            }
            var best = core, bestCost = coreCost(core), perm = core
            func heap(_ k: Int) {
                if k == 1 {
                    let c = coreCost(perm)
                    if c < bestCost || (c == bestCost && perm.lexicographicallyPrecedes(best)) {
                        bestCost = c; best = perm
                    }
                    return
                }
                heap(k - 1)
                for i in 0..<(k - 1) {
                    perm.swapAt(k % 2 == 0 ? i : 0, k - 1)
                    heap(k - 1)
                }
            }
            heap(perm.count)
            core = best
        }
        if !core.isEmpty {
            entries.sort { (neighborScore($0, against: core), $0) < (neighborScore($1, against: core), $1) }
            driven.sort { (neighborScore($0, against: core), $0) < (neighborScore($1, against: core), $1) }
            if !entries.isEmpty {
                views.sort { (neighborScore($0, against: entries), $0) < (neighborScore($1, against: entries), $1) }
            }
        }

        var out: [String: Placement] = [:]
        // Center Core: vertical or diamond cluster around x = 0.
        let coreSpacingZ = max(laneGapZ, 56)
        for (i, id) in core.enumerated() {
            let z = (Float(i) - Float(core.count - 1) * 0.5) * coreSpacingZ
            let x: Float = (core.count >= 4 && i % 2 == 1) ? 26 : (core.count >= 4 ? -26 : 0)
            out[id] = Placement(x: x, y: elev(id), z: z, column: 2)
        }
        // Driving Adapters (West inner arc = Entry ports, West outer arc = Views).
        placeArc(entries, radiusX: spacingX * 1.15, radiusZ: max(Float(entries.count) * 32, 64),
                 side: -1, column: 1, elev: elev, into: &out)
        placeArc(views, radiusX: spacingX * 2.15, radiusZ: max(Float(views.count) * 36, 72),
                 side: -1, column: 0, elev: elev, into: &out)
        // Driven Adapters (East arc = Stores & Externals).
        placeArc(driven, radiusX: spacingX * 1.35, radiusZ: max(Float(driven.count) * 34, 68),
                 side: 1, column: 3, elev: elev, into: &out)
        _ = byID
        return out
    }

    // MARK: - Pattern 5: Hub & Spoke / Gateway

    private static func composeHubAndSpoke(nodes: [BlueprintNode], forwardEdges: [BlueprintEdge],
                                           byID: [String: BlueprintNode], elev: (String) -> Float,
                                           spacingX: Float) -> [String: Placement] {
        let (parents, children) = adjacency(forwardEdges)
        func degree(_ id: String) -> Int { (parents[id]?.count ?? 0) + (children[id]?.count ?? 0) }
        // Focal hub: explicit lane == "hub", else highest-degree non-store node (preferring decision / entry).
        let hubID: String = nodes.first(where: { $0.lane?.lowercased() == "hub" })?.id
            ?? nodes.sorted { a, b in
                let aStore = a.shapeID == "store" ? 1 : 0, bStore = b.shapeID == "store" ? 1 : 0
                if aStore != bStore { return aStore < bStore }
                let da = degree(a.id), db = degree(b.id)
                if da != db { return da > db }
                return a.id < b.id
            }.first!.id

        var out: [String: Placement] = [hubID: Placement(x: 0, y: elev(hubID), z: 0, column: 1)]
        // Partition remaining nodes into upstream callers (west crescent) and downstream targets (east crescent).
        var ancestors = Set<String>(), frontier = parents[hubID] ?? []
        while let cur = frontier.popLast() {
            if ancestors.insert(cur).inserted { frontier += parents[cur] ?? [] }
        }
        var callers: [String] = [], downstream: [String] = []
        for n in nodes where n.id != hubID {
            if ancestors.contains(n.id) || n.shapeID == "view" {
                callers.append(n.id)
            } else {
                downstream.append(n.id)
            }
        }
        callers.sort { (roleLayerIndex(byID[$0]?.shapeID ?? ""), $0) < (roleLayerIndex(byID[$1]?.shapeID ?? ""), $1) }
        downstream.sort { (roleLayerIndex(byID[$0]?.shapeID ?? ""), $0) < (roleLayerIndex(byID[$1]?.shapeID ?? ""), $1) }

        // Separate inner/outer crescents if a side has many nodes so spokes fan cleanly without bunching.
        let directCallers = callers.filter { (children[$0] ?? []).contains(hubID) }
        let outerCallers = callers.filter { !(children[$0] ?? []).contains(hubID) }
        if !directCallers.isEmpty && !outerCallers.isEmpty {
            placeArc(directCallers, radiusX: spacingX * 1.15, radiusZ: max(Float(directCallers.count) * 34, 62),
                     side: -1, column: 1, elev: elev, into: &out)
            placeArc(outerCallers, radiusX: spacingX * 2.15, radiusZ: max(Float(outerCallers.count) * 36, 70),
                     side: -1, column: 0, elev: elev, into: &out)
        } else {
            placeArc(callers, radiusX: spacingX * 1.35, radiusZ: max(Float(callers.count) * 34, 68),
                     side: -1, column: 0, elev: elev, into: &out)
        }

        let directDown = downstream.filter { (parents[$0] ?? []).contains(hubID) }
        let outerDown = downstream.filter { !(parents[$0] ?? []).contains(hubID) }
        if !directDown.isEmpty && !outerDown.isEmpty {
            placeArc(directDown, radiusX: spacingX * 1.15, radiusZ: max(Float(directDown.count) * 34, 62),
                     side: 1, column: 2, elev: elev, into: &out)
            placeArc(outerDown, radiusX: spacingX * 2.15, radiusZ: max(Float(outerDown.count) * 36, 70),
                     side: 1, column: 3, elev: elev, into: &out)
        } else {
            placeArc(downstream, radiusX: spacingX * 1.35, radiusZ: max(Float(downstream.count) * 34, 68),
                     side: 1, column: 2, elev: elev, into: &out)
        }
        return out
    }

    // MARK: - Spatial Art Rules (sightline anti-eclipse + clearance + metrics)

    /// Projects a 3D world point onto the orthogonal `(right, up)` plane of `heroDirection` (world-equivalent units).
    static func heroScreenProjection(_ p: SIMD3<Float>) -> SIMD2<Float> {
        let az = heroDirection.azimuth, el = heroDirection.elevation
        // Eye looks from `dir` toward origin; `right` points +X-ish, `up` points +Y/-Z-ish.
        let eyeDir = SIMD3<Float>(sin(az) * cos(el), sin(el), cos(az) * cos(el))
        let fwd = -eyeDir
        let right = simd_normalize(simd_cross(fwd, SIMD3<Float>(0, 1, 0)))
        let up = simd_cross(right, fwd)
        return SIMD2<Float>(simd_dot(p, right), simd_dot(p, up))
    }

    /// Ensures no two parts collide in XZ (`>= minClearance`) OR eclipse one another along the hero camera sightline
    /// (`>= minSightlineSeparation` in the hero image plane). Pure & deterministic.
    private static func enforceClearanceAndSightlines(_ placements: inout [String: Placement], orderedIDs: [String]) {
        guard orderedIDs.count > 1 else { return }
        for _ in 0..<8 {
            var movedAny = false
            for i in 0..<orderedIDs.count {
                for j in (i + 1)..<orderedIDs.count {
                    let aID = orderedIDs[i], bID = orderedIDs[j]
                    guard var a = placements[aID], var b = placements[bID] else { continue }

                    // 1. World XZ clearance check.
                    let dx = b.x - a.x, dz = b.z - a.z
                    let distXZ = hypot(dx, dz)
                    if distXZ < minClearance {
                        let push = (minClearance - distXZ) * 0.52 + 1
                        let nx: Float = distXZ > 0.01 ? dx / distXZ : 0
                        let nz: Float = distXZ > 0.01 ? dz / distXZ : 1
                        a.x -= nx * push; a.z -= nz * push
                        b.x += nx * push; b.z += nz * push
                        placements[aID] = a; placements[bID] = b
                        movedAny = true
                        continue
                    }

                    // 2. Hero-camera sightline occlusion check (catches a tall y=20 shape eclipsing a y=0 store behind it).
                    let pa = heroScreenProjection(SIMD3(a.x, a.y, a.z))
                    let pb = heroScreenProjection(SIMD3(b.x, b.y, b.z))
                    let sDist = simd_distance(pa, pb)
                    if sDist < minSightlineSeparation {
                        // Separate cleanly: nudge the back/lower node further back in Z (and slight X if collinear).
                        let delta = (minSightlineSeparation - sDist) + 4
                        let lowerIsA = a.y < b.y || (a.y == b.y && a.z < b.z)
                        if lowerIsA {
                            a.z -= delta * 0.85
                            if abs(a.x - b.x) < 16 { a.x += (a.x >= 0 ? 12 : -12) }
                            placements[aID] = a
                        } else {
                            b.z -= delta * 0.85
                            if abs(a.x - b.x) < 16 { b.x += (b.x >= 0 ? 12 : -12) }
                            placements[bID] = b
                        }
                        movedAny = true
                    }
                }
            }
            if !movedAny { break }
        }
    }

    /// Counts how many pairs of non-feedback wires cross each other in the XZ plane (excluding shared endpoints).
    static func forwardWireCrossings(edges: [BlueprintEdge], positions: [String: SIMD2<Float>]) -> Int {
        let segs: [(from: String, to: String, a: SIMD2<Float>, b: SIMD2<Float>)] = edges.compactMap { e in
            guard e.kind != .feedback, let a = positions[e.from], let b = positions[e.to] else { return nil }
            return (e.from, e.to, a, b)
        }
        guard segs.count > 1 else { return 0 }
        func cross(_ o: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var count = 0
        for i in 0..<segs.count {
            for j in (i + 1)..<segs.count {
                let s1 = segs[i], s2 = segs[j]
                if s1.from == s2.from || s1.from == s2.to || s1.to == s2.from || s1.to == s2.to { continue }
                let d1 = cross(s1.a, s1.b, s2.a), d2 = cross(s1.a, s1.b, s2.b)
                let d3 = cross(s2.a, s2.b, s1.a), d4 = cross(s2.a, s2.b, s1.b)
                if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) {
                    count += 1
                }
            }
        }
        return count
    }

    // MARK: - Shared Helpers

    private static func orderLanesForMinCrossings(_ lanes: [String], laneKeyOf: [String: String],
                                                  forwardEdges: [BlueprintEdge]) -> [String] {
        guard lanes.count > 2 else { return lanes }
        var pairWeight: [String: Int] = [:]
        for e in forwardEdges {
            guard let la = laneKeyOf[e.from], let lb = laneKeyOf[e.to], la != lb else { continue }
            let key = la < lb ? "\(la)|\(lb)" : "\(lb)|\(la)"
            pairWeight[key, default: 0] += 1
        }
        guard !pairWeight.isEmpty else { return lanes }
        func cost(_ order: [String]) -> Int {
            let idx = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
            var total = 0
            for (k, w) in pairWeight {
                let parts = k.split(separator: "|", maxSplits: 1)
                guard parts.count == 2, let ia = idx[String(parts[0])], let ib = idx[String(parts[1])] else { continue }
                let span = abs(ia - ib)
                total += w * span * span   // penalize jumping across intermediate lanes heavily
            }
            return total
        }
        if lanes.count <= 6 {
            var best = lanes, bestCost = cost(lanes)
            var perm = lanes
            func heap(_ k: Int) {
                if k == 1 {
                    let c = cost(perm)
                    if c < bestCost || (c == bestCost && perm.lexicographicallyPrecedes(best)) {
                        bestCost = c; best = perm
                    }
                    return
                }
                heap(k - 1)
                for i in 0..<(k - 1) {
                    perm.swapAt(k % 2 == 0 ? i : 0, k - 1)
                    heap(k - 1)
                }
            }
            heap(perm.count)
            return best
        }
        return lanes
    }

    private static func roleLayerIndex(_ shapeID: String) -> Int {
        switch shapeID {
        case "route", "view":     return 0
        case "client_state":      return 1
        case "middleware":        return 2
        case "endpoint", "entry": return 3
        case "decision":          return 4
        case "process":           return 5
        case "store", "external": return 6
        default:                  return 5
        }
    }

    private static func adjacency(_ edges: [BlueprintEdge]) -> (parents: [String: [String]], children: [String: [String]]) {
        var parents: [String: [String]] = [:], children: [String: [String]] = [:]
        for e in edges {
            parents[e.to, default: []].append(e.from)
            children[e.from, default: []].append(e.to)
        }
        return (parents, children)
    }

    private static func gridPlacements(columns: [[String]], parents: [String: [String]], children: [String: [String]],
                                       elev: (String) -> Float, spacingX: Float, laneGap: Float,
                                       pullNarrowColumns: Bool) -> [String: Placement] {
        let maxCol = max(columns.count - 1, 0)
        let maxLaneCount = columns.map(\.count).max() ?? 1
        var xOf: [String: Float] = [:], zOf: [String: Float] = [:], colOf: [String: Int] = [:]
        for c in columns.indices {
            let x = (Float(c) - Float(maxCol) * 0.5) * spacingX
            let col = columns[c]
            for (idx, id) in col.enumerated() {
                xOf[id] = x
                zOf[id] = (Float(idx) - Float(col.count - 1) * 0.5) * laneGap
                colOf[id] = c
            }
        }
        if pullNarrowColumns, maxLaneCount > 1, maxCol > 0 {
            for _ in 0..<2 {
                for c in columns.indices {
                    let col = columns[c]
                    guard col.count < maxLaneCount else { continue }
                    var desired: [Float] = col.map { id in
                        let nbrs = (parents[id] ?? []) + (children[id] ?? [])
                        guard !nbrs.isEmpty else { return zOf[id] ?? 0 }
                        let mean = nbrs.compactMap { zOf[$0] }.reduce(0, +) / Float(nbrs.count)
                        return (zOf[id] ?? 0) * 0.25 + mean * 0.75
                    }
                    if desired.count > 1 {
                        for i in 1..<desired.count where desired[i] - desired[i - 1] < laneGap {
                            desired[i] = desired[i - 1] + laneGap
                        }
                    }
                    for (id, z) in zip(col, desired) { zOf[id] = z }
                }
            }
        }
        var out: [String: Placement] = [:]
        for id in xOf.keys {
            out[id] = Placement(x: xOf[id] ?? 0, y: elev(id), z: zOf[id] ?? 0, column: colOf[id] ?? 0)
        }
        return out
    }

    private static func placeArc(_ ids: [String], radiusX: Float, radiusZ: Float, side: Float, column: Int,
                                 elev: (String) -> Float, into out: inout [String: Placement]) {
        guard !ids.isEmpty else { return }
        if ids.count == 1 {
            out[ids[0]] = Placement(x: side * radiusX, y: elev(ids[0]), z: 0, column: column)
            return
        }
        let maxAngle: Float = min(0.95, 0.35 + Float(ids.count - 1) * 0.16)
        for (i, id) in ids.enumerated() {
            let t = Float(i) / Float(ids.count - 1) * 2 - 1   // -1 ... +1
            let theta = t * maxAngle
            let x = side * radiusX * (0.72 + 0.28 * cos(theta))
            let z = radiusZ * sin(theta)
            out[id] = Placement(x: x, y: elev(id), z: z, column: column)
        }
    }

    private static func assignColumns(nodes: [BlueprintNode], edges: [BlueprintEdge],
                                      graph: BlueprintGraph, catalog: ShapeCatalog) -> [String: Int] {
        guard !edges.isEmpty else {
            let ordered = nodes.sorted {
                let ea = catalog[$0.shapeID]?.defaultElevation ?? 0
                let eb = catalog[$1.shapeID]?.defaultElevation ?? 0
                return ea != eb ? ea > eb : $0.id < $1.id
            }
            return Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($1.id, $0) })
        }

        var connected = Set<String>()
        for e in edges { connected.insert(e.from); connected.insert(e.to) }

        var col: [String: Int] = [:]
        for n in nodes where connected.contains(n.id) { col[n.id] = 0 }

        let topo = graph.topologicalOrder().order
        var outMap: [String: [String]] = [:]
        for e in edges { outMap[e.from, default: []].append(e.to) }
        for u in topo where connected.contains(u) {
            let cu = col[u] ?? 0
            for v in outMap[u] ?? [] where connected.contains(v) {
                col[v] = max(col[v] ?? 0, cu + 1)
            }
        }
        let isolated = nodes.filter { !connected.contains($0.id) }.sorted { $0.id < $1.id }
        if !isolated.isEmpty {
            let trail = (col.values.max() ?? -1) + 1
            for n in isolated { col[n.id] = trail }
        }
        return col
    }

    private static func laneRanks(_ columns: [[String]]) -> [String: Float] {
        var r: [String: Float] = [:]
        for col in columns {
            let n = Float(max(col.count - 1, 1))
            for (i, id) in col.enumerated() {
                r[id] = col.count == 1 ? 0.5 : Float(i) / n
            }
        }
        return r
    }

    private static func sortByBarycenter(_ col: [String], neighborsOf: (String) -> [String],
                                         rankInAll: [String: Float], elev: (String) -> Float) -> [String] {
        guard col.count > 1 else { return col }
        var score: [String: Float] = [:]
        for id in col {
            let nbrRanks = neighborsOf(id).compactMap { rankInAll[$0] }
            score[id] = nbrRanks.isEmpty ? (rankInAll[id] ?? 0.5) : nbrRanks.reduce(0, +) / Float(nbrRanks.count)
        }
        return col.sorted { a, b in
            let sa = score[a] ?? 0.5, sb = score[b] ?? 0.5
            if abs(sa - sb) > 1e-4 { return sa < sb }
            let ea = elev(a), eb = elev(b)
            if ea != eb { return ea > eb }
            return a < b
        }
    }
}
