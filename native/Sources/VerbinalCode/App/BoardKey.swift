// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

/// One line of the board's key (E4, spec D): a mark and what it means here, now.
struct BoardKeyEntry: Equatable, Identifiable {
    enum Mark: Hashable {
        case dot, line, ring, faded
        /// A height in use: `level` of `of` from the top (0 = the highest) — a stepped mark (QA4-03: all the heights wore
        /// one pale dot).
        case tier(level: Int, of: Int)
    }
    var id: String
    var mark: Mark
    var color: SIMD3<Float>
    var label: String
    var means: String
}

extension AppModel {
    /// What the board's colours and marks mean RIGHT NOW — only what is on (NN/g #8: a key of everything is noise): the
    /// heights in use and what stands at each, the island links' colours (by the declared rules, or the inferred
    /// layering), a walk-through's hop and fade, the collision rings. Git keeps its own pill, which already is its key
    /// (decision 8). The person reads it in the corner of the board; an assistant reads the same lines in
    /// get_current_view.
    func boardKeyEntries() -> [BoardKeyEntry] {
        var out: [BoardKeyEntry] = []
        // Heights: each height in use, by what stands there — the tags its islands share, or their names.
        if basesMode {
            let hidden = hiddenIslandsForBuild
            let shown = islandKeys.filter { !hidden.contains($0) }
            let byHeight = Dictionary(grouping: shown) { (islandLift($0) * 2).rounded() / 2 }
            if byHeight.count > 1 {
                let tiers = byHeight.sorted(by: { $0.key > $1.key })
                for (i, (y, keys)) in tiers.enumerated() {
                    let what = heightTierDescription(for: keys)
                    out.append(.init(id: "height:\(y)", mark: .tier(level: i, of: tiers.count), color: SIMD3(0.75, 0.8, 1.0),
                                     label: "height \(y == y.rounded() ? String(Int(y)) : String(y))", means: what))
                }
            }
        }
        // Blueprint: every architectural part renders in the iconic glowing holographic wireframe (`ghostBit`);
        // one that breathes is being built now.
        let shells = blueprintShellsForBuild
        if !shells.isEmpty {
            if isPureBlueprintMode {
                out.append(.init(id: "blueprint:ghost", mark: .faded, color: SIMD3(0.55, 0.85, 1.0), label: "part", means: "an architectural blueprint shape"))
            } else if shells.values.contains(where: { !$0.implemented }) {
                out.append(.init(id: "blueprint:ghost", mark: .faded, color: SIMD3(0.55, 0.85, 1.0), label: "ghost", means: "a planned part, no code yet"))
            }
            if shells.values.contains(where: \.building) {
                out.append(.init(id: "blueprint:building", mark: .ring, color: SIMD3(0.55, 0.85, 1.0), label: "breathing ghost", means: "being built now"))
            }
        }
        if !blueprintWires.isEmpty {
            out.append(.init(id: "blueprint:wire", mark: .line, color: SIMD3(0.95, 0.75, 0.30), label: "wire", means: "solid: a call · pale: a result handed on · broken: a loop"))
        }
        // Island links: suppressed in pure Blueprint mode (zero raw code import noise); shown in Code and Both modes.
        if basesMode, !isPureBlueprintMode, showLinks, !flowOnlyLinks, !effectivePartition.links.filter({ $0.from != $0.to }).isEmpty {
            if !overlay.dependencyRules.isEmpty {
                out += [.init(id: "link:break", mark: .line, color: SIMD3(0.96, 0.26, 0.22), label: "red link", means: "breaks a dependency rule"),
                        .init(id: "link:allowed", mark: .line, color: SIMD3(0.30, 0.85, 0.88), label: "cool link", means: "a rule allows it"),
                        .init(id: "link:none", mark: .line, color: SIMD3(0.62, 0.64, 0.68) * 0.8, label: "grey link", means: "no rule covers it")]
            } else {
                out += [.init(id: "link:core", mark: .line, color: SIMD3(0.30, 0.85, 0.88), label: "cool link", means: "toward the core"),
                        .init(id: "link:out", mark: .line, color: SIMD3(0.96, 0.26, 0.22), label: "red link", means: "outward, against the layering"),
                        .init(id: "link:side", mark: .line, color: SIMD3(0.85, 0.70, 0.42), label: "amber link", means: "sideways, between peers")]
            }
        }
        // A walk-through: its hops, and what the step isn't about.
        if let step = codeFlow?.step {
            if !(step.flow ?? []).isEmpty {
                out.append(.init(id: "flow:hop", mark: .line, color: SIMD3(0.25, 0.55, 1.0), label: "beaded arc", means: "what travels in this step"))
            }
            if codeFlow?.spotlight != nil, codeFlow?.spec.lens?.spotlight != false {
                out.append(.init(id: "flow:faded", mark: .faded, color: SIMD3(0.45, 0.45, 0.45), label: "faded", means: "not what this step is about"))
            }
        }
        // Collisions between placed islands (C2, C4): allowed, and ringed.
        if !placedCollisions().isEmpty {
            out.append(.init(id: "collision", mark: .ring, color: SIMD3(1.0, 0.62, 0.12), label: "amber ring", means: "placed islands that collide"))
        }
        return out
    }

    /// Human-readable label for a height tier in `KEY`: hides internal blueprint projection tags (`blueprint`, `bp-*`,
    /// `container-*`, raw node IDs) and summarizes blueprint-only tiers by their Container names (e.g. `Science Portal`)
    /// or role display names (e.g. `Entry`, `Process, Decision`).
    private func heightTierDescription(for keys: [String]) -> String {
        func publicTags(_ key: String) -> Set<String> {
            let bpNode = BlueprintProjection.nodeID(ofSlab: key)
            return Set(islandTags(key).filter { tag in
                tag != BlueprintProjection.tag && !tag.hasPrefix("bp-") && !tag.hasPrefix("container-") && tag != bpNode
            })
        }
        if let bp = blueprint, keys.allSatisfy({ BlueprintProjection.nodeID(ofSlab: $0) != nil }) {
            // Prefer human-readable Container names when these parts belong to declared C4 containers.
            if !bp.containers.isEmpty {
                var seenC = Set<String>(), cNames: [String] = []
                for key in keys.sorted() {
                    guard let nodeID = BlueprintProjection.nodeID(ofSlab: key),
                          let cid = bp.node(nodeID)?.container,
                          let c = bp.container(cid) else { continue }
                    if seenC.insert(c.id).inserted { cNames.append(c.name) }
                }
                if !cNames.isEmpty {
                    return cNames.prefix(3).joined(separator: ", ") + (cNames.count > 3 ? " +\(cNames.count - 3)" : "")
                }
            }
            let sharedCustom = keys.map(publicTags).reduce(publicTags(keys[0])) { $0.intersection($1) }
            if !sharedCustom.isEmpty { return sharedCustom.sorted().joined(separator: ", ") }
            let catalog = shapeCatalog
            var seen = Set<String>(), roles: [String] = []
            for key in keys.sorted() {
                guard let nodeID = BlueprintProjection.nodeID(ofSlab: key), let n = bp.node(nodeID) else { continue }
                let roleName = catalog[n.shapeID]?.displayName ?? n.shapeID.capitalized
                if seen.insert(roleName).inserted { roles.append(roleName) }
            }
            if !roles.isEmpty {
                return roles.prefix(3).joined(separator: ", ") + (roles.count > 3 ? " +\(roles.count - 3)" : "")
            }
        }
        let shared = keys.map(publicTags).reduce(publicTags(keys[0])) { $0.intersection($1) }
        if !shared.isEmpty { return shared.sorted().joined(separator: ", ") }
        let names = keys.map(islandDisplayName).sorted()
        return names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " +\(names.count - 3)" : "")
    }
}

extension AppModel {
    /// E3: with "Slabs only", the slabs on the board and the files on them.
    var shownSlabCounts: (slabs: Int, files: Int) {
        let hidden = hiddenIslandsForBuild
        let shown = overlay.slabs.filter { $0.enabled && !hidden.contains($0.id) }.map(\.id)
        let counts = effectivePartition.slabFileCount
        return (shown.count, shown.reduce(0) { $0 + (counts[$1] ?? 0) })
    }
}

extension BoardKeyEntry {
    /// Where a height sits in the stack, in words — "top of 3", "2nd of 3", "bottom of 3"; nil for other marks.
    var tierWords: String? {
        guard case .tier(let level, let n) = mark else { return nil }
        if level == 0 { return "top of \(n)" }
        if level == n - 1 { return "bottom of \(n)" }
        let k = level + 1
        let suffix = k % 100 / 10 == 1 ? "th" : [1: "st", 2: "nd", 3: "rd"][k % 10] ?? "th"
        return "\(k)\(suffix) of \(n) from the top"
    }
}
