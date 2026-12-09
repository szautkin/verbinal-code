// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

/// Everything that explains one island at a glance (D1, spec B): what it is, why it is one, how big, what is changing
/// in it, what it breaks, its landmark files and who it talks to. ONE function computes it; the island card, the name
/// pill's numbers and `list_islands(detail: true)` all read it (DRY — the person and an assistant see the same facts).
struct IslandSummary: Equatable {
    struct Link: Equatable {
        var island: String
        var name: String
        var weight: Int
        var verdict: DependencyRuleSet.Verdict?   // nil: no rules declared
    }
    struct Landmark: Equatable {
        var path: String
        var links: Int   // calls or imports touching it — the board's measure of a landmark
        var loc: Int
    }

    var key: String
    var name: String
    var kind: String            // "slab" | "base" | "plate"
    var hub: Bool
    var color: SIMD3<Float>
    var tags: [String]
    var purpose: String?        // its caption: the line the person (or an assistant) wrote about it
    var why: String             // why it is an island: a base's clustering reason, a slab's claim
    var files: Int
    var functions: Int
    var loc: Int
    var git: [GitChange: Int]   // its files by working-tree state
    var breaksOut: Int          // its links that break a rule
    var breaksIn: Int           // links into it that break one
    var cycles: Int             // file dependency cycles wholly inside it
    var landmarks: [Landmark]   // its three most connected files
    var inbound: [Link]
    var outbound: [Link]
}

/// What a summary depends on: the island, the board, the analysis and the working tree.
struct IslandSummaryKey: Equatable {
    var key: String
    // What the summary reads — not `sceneVersion`, which every look change bumps: on a 500k-file repo each bump re-walked
    // every file for a card that hadn't changed.
    var inputs: AppModel.LayoutInputs
    var partition: AppModel.PartitionKey
    var overlay: SceneOverlay
    var bases: Bool
    var layer: String
    var analysis: Int
    var git: GitWorkingState
}

extension AppModel {
    /// `islandSummary`, kept while nothing it reads has changed — the card asks every frame it follows the camera.
    func cachedIslandSummary(_ key: String) -> IslandSummary? {
        islandSummaryMemo.value(for: IslandSummaryKey(key: key, inputs: layoutInputs, partition: partitionKey(includeBlueprintSlabs: !isPureCodeMode),
                                                      overlay: overlay, bases: basesMode, layer: "\(blueprintLayer)",
                                                      analysis: analysisVersion, git: gitWorking)) {
            islandSummary(key)
        }
    }

    /// The summary of island `key`, or nil when it isn't on the board.
    func islandSummary(_ key: String) -> IslandSummary? {
        guard islandKeys.contains(key), let repo = displayRepo ?? self.repo else { return nil }
        let byFile = basesMode ? effectivePartition.keyByFile : [:]
        // Membership answered by the partition map, not a set of the island's paths (254,893 of them on Chromium).
        let bases = basesMode
        func inIsland(_ p: String) -> Bool { (bases ? byFile[p] : ParadigmClassifier.module(of: p)) == key }
        let mine = repo.files.filter { inIsland($0.path) }
        let slab = overlay.slabs.first { $0.id == key }
        let base = basePartition.bases.first { $0.id == key }

        // Links: the island's own, each way, with the rule's verdict.
        let links = basesMode ? effectivePartition.links.filter { $0.from != $0.to } : []
        let verdicts = islandLinkVerdicts()
        func link(_ other: String, _ w: Int, _ v: Int?) -> IslandSummary.Link {
            .init(island: other, name: islandDisplayName(other), weight: w, verdict: v.flatMap(DependencyRuleSet.Verdict.init(rawValue:)))
        }
        let outbound = links.filter { $0.from == key }.sorted { ($1.weight, $0.to) < ($0.weight, $1.to) }
            .map { link($0.to, $0.weight, verdicts[$0.from + "\t" + $0.to]) }
        let inbound = links.filter { $0.to == key }.sorted { ($1.weight, $0.from) < ($0.weight, $1.from) }
            .map { link($0.from, $0.weight, verdicts[$0.from + "\t" + $0.to]) }

        // Landmarks: the files the most calls or imports touch, then the biggest.
        var degree: [String: Int] = [:]
        for e in directedFileEdges {
            if inIsland(e.from) { degree[e.from, default: 0] += max(1, e.w) }
            if inIsland(e.to) { degree[e.to, default: 0] += max(1, e.w) }
        }
        // The first three by (most links, biggest, path) — one pass instead of sorting the whole island.
        func before(_ a: FileEntry, _ b: FileEntry) -> Bool {
            (-(degree[a.path] ?? 0), -a.loc, a.path) < (-(degree[b.path] ?? 0), -b.loc, b.path)
        }
        var top: [FileEntry] = []
        for f in mine where top.count < 3 || before(f, top[top.count - 1]) {
            let at = top.firstIndex { before(f, $0) } ?? top.count
            top.insert(f, at: at)
            if top.count > 3 { top.removeLast() }
        }
        let landmarks = top.map { IslandSummary.Landmark(path: $0.path, links: degree[$0.path] ?? 0, loc: $0.loc) }

        var git: [GitChange: Int] = [:]
        for (p, c) in gitWorking.files where inIsland(p) { git[c, default: 0] += 1 }
        let breaks = ruleBreaks()
        // Cycles among its OWN files: the call graph cut to the edges inside the island (a loop through a neighbour is
        // the links' business, not this island's).
        let inside = effectiveCallEdges.filter { e in
            SymbolID.file(of: e.fromID).map(inIsland) == true && SymbolID.file(of: e.toID).map(inIsland) == true
        }
        let cycles = CycleDetection.fileCycles(callEdges: inside).count

        let why: String
        if let slab {
            why = slab.claimText.map { "A slab — it claims \($0)." } ?? "A slab — files are placed on it by hand."
        } else if let base {
            why = base.whyText(inbound: inbound.count)
        } else {
            why = "A top-level folder — its own plate."
        }
        return IslandSummary(
            key: key, name: islandDisplayName(key), kind: slab != nil ? "slab" : base != nil ? "base" : "plate",
            hub: base?.isHub ?? false, color: slabColorsForBuild[key] ?? Glossary.districtColor(key), tags: islandTags(key),
            purpose: overlay.baseCaptions[key].flatMap { $0.isEmpty ? nil : $0 }, why: why,
            files: mine.count, functions: mine.reduce(0) { $0 + (functionsByFile[$1.path]?.count ?? 0) }, loc: mine.reduce(0) { $0 + $1.loc },
            git: git, breaksOut: breaks.filter { $0.from == key }.count, breaksIn: breaks.filter { $0.to == key }.count,
            cycles: cycles, landmarks: landmarks, inbound: inbound, outbound: outbound)
    }
}

extension Slab {
    /// What the slab claims, in words — "contains “x” · under “a” or “b” · 3 hand-placed"; nil when nothing.
    var claimText: String? {
        var parts: [String] = []
        if let q = rule?.query, !q.isEmpty { parts.append("files containing “\(q)”") }
        if let fs = rule?.folders, !fs.isEmpty { parts.append("everything under " + fs.map { "“\($0)”" }.joined(separator: " or ")) }
        if !members.isEmpty { parts.append("\(members.count) file\(members.count == 1 ? "" : "s") placed by hand") }
        return parts.isEmpty ? nil : parts.joined(separator: ", and ")
    }
}

extension Base {
    /// Why the clustering made this an island (from `BaseClustering`'s origin and the live inbound count).
    func whyText(inbound: Int) -> String {
        switch origin {
        case .hub:                    return "A hub — \(inbound) island\(inbound == 1 ? "" : "s") depend on it. Kept whole and placed central."
        case .topLevel:               return "A top-level folder — its own island by default."
        case .splitFromParent(let p): return "A big, cohesive part split out of \(p)."
        case .rootCatchAll:           return "Loose files at the repository's root (manifests, config)."
        }
    }
}
