// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

/// `list_islands` / `set_island` (C3): read and set any island, one property or many — what lets an assistant COMPUTE
/// an arrangement (rows, rings, stacks, a hexagon of ports round a core) instead of guessing, and place it exactly.
/// The same model functions a drag and the panel use (IslandModel.swift).
extension AppActions {
    /// Every island with where it is, how it is turned, how it looks and what it is tagged; and the world's extents.
    /// `list_islands`. `ids`: only these islands (ids or names); `detail`: each with its summary (D1) — the island card's facts.
    func listIslands(ids: [String]? = nil, detail: Bool = false) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        var keys = m.islandKeys
        guard !keys.isEmpty else { return fail("no islands on this board — set_bases(on: true) shows the repository as islands") }
        if let ids {
            var picked: [String] = [], bad: [String] = []
            for id in ids {
                switch resolveIslandKey(id) {
                case .key(let k): if !picked.contains(k) { picked.append(k) }
                case .error: bad.append(id)
                }
            }
            guard bad.isEmpty else { return fail("no island \(bad.map { "“\($0)”" }.joined(separator: ", ")) on this board — list_islands names them") }
            keys = picked
        }
        let geo = m.islandGeometry()
        let hidden = m.hiddenIslandsForBuild
        let counts = m.basesMode ? Dictionary(m.effectivePartition.keyByFile.map { ($0.value, 1) }, uniquingKeysWith: +) : [:]
        var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        let reaches = m.islandReaches()
        let collisions = m.placedCollisions()
        let islands = keys.map { key -> [String: Any] in
            let g = geo[key]
            let turn = m.islandTurn(key)
            let slab = m.overlay.slabs.first { $0.id == key }
            var d: [String: Any] = [
                "id": key, "kind": key.isSlabKey ? "slab" : (key.hasPrefix("base:") ? "base" : "plate"),
                "name": m.islandDisplayName(key), "tags": m.islandTags(key), "files": counts[key] ?? 0,
                "x": r1(g?.center.x), "y": r1(m.islandLift(key)), "z": r1(g?.center.z),
                "yaw": r1(turn.x), "pitch": r1(turn.y), "roll": r1(turn.z),
                "size": r1(slab.map { m.slabZonesForBuild[$0.id]?.radius ?? 0 } ?? g?.radius),
                "shape": m.plateShape(for: key).rawValue,
                "placed": slab?.placed ?? false,
                "collapsed": m.collapsedBases.contains(key),
                "shown": hidden.contains(key) ? "hidden" : (m.collapsedBases.contains(key) ? "collapsed" : "shown"),
            ]
            // C4: how far it reaches below (packages, or its plate) and above (its tallest building) — what an island
            // stacked over or under it must clear — and the placed islands it collides with, in words.
            if let r = reaches[key] {
                let y = m.islandLift(key)
                d["reach"] = ["bottom": r1(y - r.below), "top": r1(y + r.above), "below": r.packages ? "packages" : "plate"]
            }
            let mine = collisions.filter { $0.a == key || $0.b == key }
            if !mine.isEmpty { d["collisions"] = mine.map(m.collisionText) }
            if detail, let sum = m.islandSummary(key) { d["detail"] = Self.summaryJSON(sum) }
            if let c = slab?.colorHex ?? m.overlay.baseColors[key] { d["color"] = c }
            if let cap = m.overlay.baseCaptions[key], !cap.isEmpty { d["caption"] = cap }
            if let g {
                d["bounds"] = ["minX": r1(g.minX), "maxX": r1(g.maxX), "minZ": r1(g.minZ), "maxZ": r1(g.maxZ)]
                lo = simd_min(lo, SIMD2(g.minX, g.minZ)); hi = simd_max(hi, SIMD2(g.maxX, g.maxZ))
            }
            return d
        }
        var out: [String: Any] = ["islands": islands, "count": islands.count, "slabsOnly": m.overlay.slabsOnly]
        if lo.x <= hi.x { out["extents"] = ["minX": r1(lo.x), "maxX": r1(hi.x), "minZ": r1(lo.y), "maxZ": r1(hi.y)] }
        return json(out)
    }

    private func r1(_ v: Float?) -> Double { Double(((v ?? 0) * 10).rounded() / 10) }

    /// The islands a call names: `id` (an id or a unique name), `ids`, or `match: {kind, tag, name}`.
    func islandTargets(_ a: [String: Any]) -> (keys: [String], problem: String?) {
        let all = m.islandKeys
        var keys: [String] = []
        var unknown: [String] = []
        for ref in ([a["id"] as? String].compactMap { $0 } + ((a["ids"] as? [String]) ?? [])) {
            switch resolveIslandKey(ref) {
            case .key(let k): keys.append(k)
            case .error(let why): unknown.append(ToolOutcome.isFailure(why) ? String(why.dropFirst(ToolOutcome.failureMark.count)) : why)
            }
        }
        if let match = a["match"] as? [String: Any] {
            let kind = match["kind"] as? String, tag = (match["tag"] as? String)?.lowercased(), name = match["name"] as? String
            if let kind, !["slab", "base"].contains(kind) { return ([], "match.kind is “\(kind)” — use slab or base") }
            keys += all.filter { k in
                (kind == nil || (kind == "slab") == k.isSlabKey)
                    && (tag == nil || m.islandTags(k).contains(tag!))
                    && (name == nil || m.islandDisplayName(k).localizedCaseInsensitiveContains(name!))
            }
        }
        if !unknown.isEmpty { return ([], "nothing changed — " + unknown.joined(separator: "; ")) }
        var seen = Set<String>()
        keys = keys.filter { seen.insert($0).inserted }
        if keys.isEmpty { return ([], "nothing changed — no island matches (give id, ids or match; list_islands)") }
        return (keys, nil)
    }

    /// `set_island`: any subset of an island's properties — absolute (x, y, z, yaw, pitch, roll, size) or relative
    /// (dx, dy, dz, dyaw) — plus its look (shape, color, name, caption), its tags and whether it is collapsed. Every
    /// value is checked first and all of it is applied as ONE change (one undo step); a bad one changes nothing.
    func setIsland(_ a: [String: Any]) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        let (keys, problem) = islandTargets(a)
        if let problem { return fail(problem) }
        var bad: [String] = []
        func num(_ k: String) -> Float? {
            guard let v = a[k] else { return nil }
            guard let d = (v as? Double) ?? (v as? Int).map(Double.init), d.isFinite, abs(d) <= 100_000 else { bad.append("\(k) must be a number"); return nil }
            return Float(d)
        }
        let x = num("x"), y = num("y"), z = num("z"), dx = num("dx"), dy = num("dy"), dz = num("dz")
        let yaw = num("yaw"), pitch = num("pitch"), roll = num("roll"), dyaw = num("dyaw"), size = num("size")
        let shape = (a["shape"] as? String).map { s -> PlateShape? in
            if let p = PlateShape(rawValue: s) { return p }
            bad.append("shape is “\(s)” — use \(PlateShape.allCases.map(\.rawValue).joined(separator: ", "))"); return nil
        } ?? nil
        let color = a["color"] as? String
        if let c = color, !c.isEmpty, !CodeFlowSpec.isHex(c) { bad.append("color is “\(c)” — use #RRGGBB, or \"\" for the automatic colour") }
        let tags = a["tags"] as? [String]
        if a["tags"] != nil, tags == nil { bad.append("tags is a list of words") }
        if keys.count > 1, x != nil || z != nil { bad.append("x/z place ONE island — give one id, or move several together with dx/dz") }
        if let size, size <= 0 { bad.append("size must be above 0") }
        if size != nil, let base = keys.first(where: { !$0.isSlabKey }) { bad.append("\(m.islandDisplayName(base)) is a base: its size follows its files (slabs have a size)") }
        if a["collapsed"] != nil, let slab = keys.first(where: { $0.isSlabKey }) { bad.append("\(m.islandDisplayName(slab)) is a slab: only bases collapse") }
        if a["hidden"] != nil, !m.basesMode { bad.append("islands are hidden in island mode (set_bases on)") }
        if let name = a["name"] as? String, keys.count > 1, !name.isEmpty { bad.append("one name for several islands — name them one at a time") }
        guard bad.isEmpty else { return fail("nothing changed — " + bad.joined(separator: "; ")) }

        var did: [String] = []
        for key in keys {
            if x != nil || y != nil || z != nil { m.setIslandPosition(key, x: x, y: y, z: z) }
            if dx != nil || dy != nil || dz != nil { m.movePlate(key, dx: dx ?? 0, dy: dy ?? 0, dz: dz ?? 0) }
            if yaw != nil || pitch != nil || roll != nil { m.setIslandTurn(key, yaw: yaw, pitch: pitch, roll: roll) }
            if let dyaw { m.rotatePlate(key, by: dyaw * .pi / 180) }
            if let size { m.setSlabRadius(key, size) }
            if let shape { m.setPlateShape(shape, for: key) }
            if let color { m.setIslandColor(key, color) }
            if let name = a["name"] as? String { m.setIslandName(key, name) }
            if let caption = a["caption"] as? String { m.setIslandCaption(key, caption) }
            if let tags { m.setIslandTags(key, tags) }
            if let c = a["collapsed"] as? Bool { m.setBaseCollapsed(key, c) }
            if let h = a["hidden"] as? Bool { m.setIslandHidden(key, h) }
            noteReading(key)
        }
        if x != nil || y != nil || z != nil { did.append("placed") }
        if dx != nil || dy != nil || dz != nil { did.append("moved") }
        if yaw != nil || pitch != nil || roll != nil || dyaw != nil { did.append("turned") }
        if size != nil { did.append("resized") }
        if shape != nil || color != nil || a["name"] != nil || a["caption"] != nil { did.append("restyled") }
        if tags != nil { did.append("tagged") }
        if a["collapsed"] != nil { did.append((a["collapsed"] as? Bool) == true ? "collapsed" : "expanded") }
        if a["hidden"] != nil { did.append((a["hidden"] as? Bool) == true ? "hid" : "showed") }
        guard !did.isEmpty else { return fail("nothing to change — pass a position, turn, size, look, tags or collapsed (list_islands shows them)") }
        let hits = m.placedCollisions().filter { keys.contains($0.a) || keys.contains($0.b) }
        let warn = hits.isEmpty ? "" : " — overlaps: " + hits.map(m.collisionText).joined(separator: "; ")
        let names = keys.count <= 3 ? keys.map { "“\(m.islandDisplayName($0))”" }.joined(separator: ", ") : "\(keys.count) islands"
        return "\(did.joined(separator: ", ")) \(names)\(warn)"
    }
}

extension AppActions {
    /// `set_slabs_only`: every island no slab claims off the board (on), or back (off).
    func setSlabsOnly(_ on: Bool) -> String {
        guard m.basesMode else { return fail("slabs show in island mode — set_bases(on: true) first") }
        m.setSlabsOnly(on)
        let n = m.hiddenIslandsForBuild.count
        return on ? "slabs only — \(n) island\(n == 1 ? "" : "s") off the board (\(m.hiddenFileCount) files); set_slabs_only(false) brings them back"
                  : "every island is on the board again" + (n > 0 ? " except \(n) hidden one by one (set_island hidden: false)" : "")
    }
}

extension AppActions {
    /// An island's summary as `list_islands(detail: true)` gives it — the card's facts, the same function's.
    static func summaryJSON(_ s: IslandSummary) -> [String: Any] {
        func link(_ l: IslandSummary.Link) -> [String: Any] {
            var d: [String: Any] = ["id": l.island, "name": l.name, "weight": l.weight]
            if let v = l.verdict { d["rule"] = v == .breaks ? "breaks" : v == .allowed ? "allowed" : "no rule" }
            return d
        }
        var d: [String: Any] = [
            "why": s.why, "functions": s.functions, "loc": s.loc, "cycles": s.cycles,
            "ruleBreaks": ["out": s.breaksOut, "in": s.breaksIn],
            "landmarks": s.landmarks.map { ["path": $0.path, "links": $0.links, "loc": $0.loc] },
            "dependsOn": s.outbound.map(link), "dependedOnBy": s.inbound.map(link),
        ]
        if let p = s.purpose { d["purpose"] = p }
        if s.hub { d["hub"] = true }
        if !s.git.isEmpty { d["git"] = Dictionary(uniqueKeysWithValues: s.git.map { ($0.key.rawValue, $0.value) }) }
        return d
    }
}
