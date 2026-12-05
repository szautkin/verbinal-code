// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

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

    /// Reads `.verbinal-code/architecture.json` (on load, and when it changes on disk): its blueprint is adopted and
    /// projected; a broken file is reported and the blueprint on the board kept (Norman: visible, not silent).
    func loadBlueprintFromRepo(announce: Bool = false) {
        guard let root = repo?.root else { return }
        reloadShapeCatalog()
        let file = BlueprintStore.load(root: root)
        blueprintProblem = file.problem
        if let p = file.problem { flashInfo("The blueprint file can’t be read: \(p)"); return }
        let graph = file.graph?.canonical
        guard graph != blueprint else { reprojectBlueprint(); return }   // a role's file changed: its colour, its caption
        let adopt = {
            self.blueprintLoading = true
            self.blueprint = graph
            self.blueprintLoading = false
            if graph != nil, !self.basesMode { self.setBasesMode(true) }
            self.reprojectBlueprint()
        }
        if announce {
            AppEvents.shared.appChanges("The blueprint (\(BlueprintStore.path)) changed on disk — adopted", tag: "blueprintFileChanged") { adopt() }
        } else {
            adopt()
        }
    }

    /// The ghosts the board draws: one per planned part whose slab holds no code yet.
    var blueprintShellsForBuild: [String: BlueprintShell] {
        guard let g = blueprint, basesMode else { return [:] }
        let catalog = shapeCatalog
        let counts = effectivePartition.slabFileCount
        var out: [String: BlueprintShell] = [:]
        for n in g.nodes {
            let key = BlueprintProjection.slabID(n.id)
            guard (counts[key] ?? 0) == 0, let role = catalog[n.shapeID] else { continue }
            out[key] = BlueprintShell(shape: role.shapeClass ?? .prism,
                                      color: BoardLayout.parseHexColor(role.color) ?? SIMD3(0.8, 0.8, 0.8),
                                      building: n.building)
        }
        return out
    }

    /// The wires the board draws between parts: from-slab → to-slab, with what travels and what kind of wire it is.
    var blueprintWires: [(edge: BlueprintEdge, kind: BlueprintEdge.Kind, color: String)] {
        guard let g = blueprint else { return [] }
        let catalog = shapeCatalog
        return g.edges.compactMap { e in
            guard let from = g.node(e.from), g.node(e.to) != nil else { return nil }
            return (e, catalog.kind(of: e, in: g), catalog[from.shapeID]?.color ?? "#CBD5E1")
        }
    }
}
