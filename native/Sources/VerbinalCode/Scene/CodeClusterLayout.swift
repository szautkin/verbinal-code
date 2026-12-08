// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import simd

/// Configuration enabling hierarchical Semantic Cluster Super-Shapes on large repositories (> 1,500 files).
/// When nil (small repos & golden layout tests), `BoardScene` renders individual files/functions unchanged.
struct CodeClusterConfig: Equatable {
    /// Folder cluster paths the user has explicitly ungrouped (e.g. `"android_webview/browser"` or `"third_party/blink"`).
    /// A cluster with `> leafFileLimit` files subdivides into its child folders; one with `≤ leafFileLimit` files
    /// reveals its individual files & functions.
    var ungroupedPaths: Set<String> = []
    /// Maximum files in a leaf cluster before ungrouping subdivides one folder level deeper instead of emitting every file.
    var leafFileLimit: Int = 250
    /// Maximum Super-Shape buildings emitted per island (keeps 507k-file Chromium to ~300–450 crisp GPU solids total).
    var maxClustersPerIsland: Int = 12
}

/// One sculpted architectural Super-Shape representing a coherent folder/subsystem cluster of many files on an island slab.
struct CodeCluster: Equatable {
    let islandID: String
    let path: String          // repo-relative folder path (or "<prefix>/·other" for rolled-up tail)
    let name: String          // short display name (e.g. "browser", "blink", "javatests")
    let fileCount: Int
    let loc: Int
    let shape: ShapeClass
    let roleLabel: String
    let color: SIMD3<Float>
    let canSubdivide: Bool    // true when ungrouping splits into sub-clusters; false when ungrouping shows individual files
}

/// Pure, deterministic hierarchical clustering engine that converts hundreds or hundreds-of-thousands of files on an
/// island slab into 4–12 sculptural Super-Shapes shaped by semantic role and sized by LOC/file count.
enum CodeClusterLayout {

    /// Semantic 3D silhouette + role label + tint inferred from folder/subsystem name so every island reads as an
    /// expressive architectural skyline rather than uniform boxes or bare flat slabs.
    static func classify(folderName: String) -> (shape: ShapeClass, role: String, color: SIMD3<Float>) {
        let lower = folderName.lowercased()
        let tokens = lower.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        func hasAny(_ words: Set<String>) -> Bool {
            tokens.contains(where: words.contains) || words.contains { lower.contains($0) }
        }
        if hasAny(["test", "tests", "javatests", "junit", "spec", "specs", "mock", "mocks", "fuzz", "bench", "testing"]) {
            return (.capsule, "Tests & Verification", SIMD3<Float>(0.52, 0.56, 0.78))
        }
        if hasAny(["proto", "data", "store", "db", "sql", "constants", "strings", "grd", "resources", "assets", "locales", "config", "schema", "migrations", "prefs", "cache"]) {
            return (.cylinder, "Data & Resources", SIMD3<Float>(0.18, 0.74, 0.56))
        }
        if hasAny(["net", "ipc", "mojo", "dbus", "glue", "api", "router", "routes", "proxy", "bridge", "middleware", "support", "service", "services", "rpc", "protocol", "sync"]) {
            return (.octahedron, "IPC & Interfaces", SIMD3<Float>(0.14, 0.76, 0.88))
        }
        if hasAny(["app", "apps", "main", "cli", "browser", "shell", "launcher", "prompts", "entry", "booting", "chrome", "ios", "android"]) {
            return (.cone, "Entry & Host Shell", SIMD3<Float>(0.94, 0.66, 0.22))
        }
        if hasAny(["ui", "view", "views", "component", "components", "renderer", "render", "gpu", "display", "capture", "ambient", "widget", "widgets", "controls", "layout", "style", "blink", "skia", "angle", "dawn", "media", "gfx", "compositor"]) {
            return (.strata, "UI & Rendering", SIMD3<Float>(0.62, 0.44, 0.96))
        }
        return (.cappedPrism, "Core Subsystem", SIMD3<Float>(0.34, 0.58, 0.94))
    }

    /// Derives the repo-relative root prefix of an auto-base island key (`"base:third_party"` → `"third_party"`).
    static func islandRootPrefix(for islandKey: String) -> String {
        if islandKey == BaseClustering.rootBaseID { return "" }
        if islandKey.hasPrefix("base:") { return String(islandKey.dropFirst("base:".count)) }
        return ""
    }

    /// Partitions an island's files into sculpted `CodeCluster` Super-Shapes plus any `looseFiles` inside leaf clusters
    /// the user explicitly ungrouped (`ungroupedPaths`). Pure & deterministic.
    static func partitionIsland(islandKey: String, files: [FileEntry],
                                config: CodeClusterConfig) -> (clusters: [CodeCluster], looseFiles: [FileEntry]) {
        guard !files.isEmpty else { return ([], []) }
        let rootPrefix = islandRootPrefix(for: islandKey)
        // If the island itself is small enough AND explicitly ungrouped (or small overall), emit real files directly.
        if !rootPrefix.isEmpty, config.ungroupedPaths.contains(rootPrefix), files.count <= config.leafFileLimit {
            return ([], files)
        }
        var clusters: [CodeCluster] = []
        var loose: [FileEntry] = []

        func split(prefix: String, subset: [FileEntry], budget: Int) {
            let stripLen = prefix.isEmpty ? 0 : (prefix.count + 1)
            var buckets: [String: [FileEntry]] = [:]
            for f in subset {
                let rel: Substring
                if stripLen > 0, f.path.count > stripLen, f.path.hasPrefix(prefix + "/") {
                    rel = f.path.dropFirst(stripLen)
                } else {
                    rel = f.path[...]
                }
                let seg: String
                if let slash = rel.firstIndex(of: "/") {
                    seg = String(rel[..<slash])
                } else {
                    seg = ""   // direct files in this directory
                }
                buckets[seg, default: []].append(f)
            }

            // If every file sits directly in `prefix` (no subfolders), either emit one cluster or loose files if ungrouped.
            if buckets.count == 1, let direct = buckets[""] {
                let clusterPath = prefix.isEmpty ? "·root" : prefix
                if config.ungroupedPaths.contains(clusterPath) || direct.count <= 8 {
                    loose.append(contentsOf: direct)
                } else {
                    let name = prefix.isEmpty ? "root" : (prefix as NSString).lastPathComponent
                    let totalLOC = direct.reduce(0) { $0 + $1.loc }
                    let style = classify(folderName: name)
                    clusters.append(CodeCluster(islandID: islandKey, path: clusterPath, name: name,
                                                fileCount: direct.count, loc: totalLOC, shape: style.shape,
                                                roleLabel: style.role, color: style.color, canSubdivide: false))
                }
                return
            }

            // Separate explicit ungrouped sub-paths from grouped child folders.
            var groupedEntries: [(seg: String, path: String, files: [FileEntry], loc: Int)] = []
            for (seg, bucket) in buckets.sorted(by: { $0.key < $1.key }) {
                let childPath: String
                if seg.isEmpty {
                    childPath = prefix.isEmpty ? "·root" : "\(prefix)/·files"
                } else {
                    childPath = prefix.isEmpty ? seg : "\(prefix)/\(seg)"
                }
                if config.ungroupedPaths.contains(childPath) {
                    let hasSubfolders = !seg.isEmpty && bucket.contains { f in
                        let drop = childPath.count + 1
                        return f.path.count > drop && f.path.dropFirst(drop).contains("/")
                    }
                    if bucket.count <= config.leafFileLimit || !hasSubfolders {
                        loose.append(contentsOf: bucket)
                    } else {
                        split(prefix: childPath, subset: bucket, budget: max(6, config.maxClustersPerIsland))
                    }
                } else {
                    let totalLOC = bucket.reduce(0) { $0 + $1.loc }
                    groupedEntries.append((seg: seg, path: childPath, files: bucket, loc: totalLOC))
                }
            }

            // Sort descending by LOC (tie-break by path) and roll long tails past `budget` into one compact `·other` cluster.
            groupedEntries.sort { $0.loc != $1.loc ? $0.loc > $1.loc : $0.path < $1.path }
            let cap = max(2, budget)
            let head: ArraySlice<(seg: String, path: String, files: [FileEntry], loc: Int)>
            let tail: ArraySlice<(seg: String, path: String, files: [FileEntry], loc: Int)>
            if groupedEntries.count > cap {
                head = groupedEntries.prefix(cap - 1)
                tail = groupedEntries.dropFirst(cap - 1)
            } else {
                head = groupedEntries[...]
                tail = []
            }
            for e in head {
                let name = e.seg.isEmpty ? "files" : e.seg
                let style = classify(folderName: name)
                let hasSub = !e.seg.isEmpty && e.files.count > config.leafFileLimit && e.files.contains { f in
                    let drop = e.path.count + 1
                    return f.path.count > drop && f.path.dropFirst(drop).contains("/")
                }
                clusters.append(CodeCluster(islandID: islandKey, path: e.path, name: name,
                                            fileCount: e.files.count, loc: e.loc, shape: style.shape,
                                            roleLabel: style.role, color: style.color, canSubdivide: hasSub))
            }
            if !tail.isEmpty {
                let tailPath = prefix.isEmpty ? "·other" : "\(prefix)/·other"
                if config.ungroupedPaths.contains(tailPath) {
                    // User ungrouped the rolled-up tail: promote its folders (capped cleanly) into individual Super-Shapes.
                    for e in tail.prefix(24) {
                        let name = e.seg.isEmpty ? "files" : e.seg
                        let style = classify(folderName: name)
                        let hasSub = !e.seg.isEmpty && e.files.count > config.leafFileLimit && e.files.contains { f in
                            let drop = e.path.count + 1
                            return f.path.count > drop && f.path.dropFirst(drop).contains("/")
                        }
                        clusters.append(CodeCluster(islandID: islandKey, path: e.path, name: name,
                                                    fileCount: e.files.count, loc: e.loc, shape: style.shape,
                                                    roleLabel: style.role, color: style.color, canSubdivide: hasSub))
                    }
                } else {
                    let tailFiles = tail.reduce(0) { $0 + $1.files.count }
                    let tailLOC = tail.reduce(0) { $0 + $1.loc }
                    clusters.append(CodeCluster(islandID: islandKey, path: tailPath,
                                                name: "+\(tail.count) folders",
                                                fileCount: tailFiles, loc: tailLOC, shape: .cappedPrism,
                                                roleLabel: "Other Subsystems",
                                                color: SIMD3<Float>(0.48, 0.54, 0.64), canSubdivide: tail.count > 1))
                }
            }
        }

        split(prefix: rootPrefix, subset: files, budget: config.maxClustersPerIsland)
        return (clusters, loose)
    }

    /// Sunflower disc placement for an island's Super-Shape buildings: largest near center, guaranteed inside `plateRadius`,
    /// with height proportional to `log10(fileCount)` so every district forms a distinct, readable 3D skyline.
    static func packClusters(_ clusters: [CodeCluster], center: SIMD2<Float>,
                             plateRadius: Float) -> [(cluster: CodeCluster, rect: Rect, height: Float)] {
        let n = clusters.count
        guard n > 0, plateRadius > 0 else { return [] }
        let sorted = clusters.sorted { $0.loc != $1.loc ? $0.loc > $1.loc : $0.path < $1.path }
        let totalLOC = max(1, sorted.reduce(0) { $0 + max(1, $1.loc) })
        let usableR = max(plateRadius - BoardScene.platePad - 0.6, 1.0)
        if n == 1 {
            let c = sorted[0]
            let side = min(max(usableR * 0.95, 1.4), usableR * 1.35)
            let baseH = 1.8 + log10(Float(c.fileCount) + 1) * 2.2
            let h = min(max(baseH, side * 0.55), max(10.0, usableR * 0.65))
            return [(c, Rect(x: center.x - side * 0.5, z: center.y - side * 0.5, w: side, d: side), h)]
        }
        let golden: Float = 2.39996323
        let maxSide = max(usableR * 0.58 / sqrt(Float(n) * 0.45), 1.2)
        var out: [(CodeCluster, Rect, Float)] = []
        out.reserveCapacity(n)
        for (i, c) in sorted.enumerated() {
            let share = Float(max(1, c.loc)) / Float(totalLOC)
            let side = min(max(usableR * sqrt(share) * 0.92, usableR * 0.14), maxSide)
            let t = (Float(i) + 0.5) / Float(n)
            let ringR = max(0, (usableR - side * 0.55)) * sqrt(t) * 0.88
            let ang = Float(i) * golden
            let cx = center.x + ringR * cos(ang)
            let cz = center.y + ringR * sin(ang)
            let baseH = 1.4 + log10(Float(c.fileCount) + 1) * 2.1
            let h = min(max(baseH, side * 0.52), max(10.0, usableR * 0.62))
            out.append((c, Rect(x: cx - side * 0.5, z: cz - side * 0.5, w: side, d: side), h))
        }
        return out
    }
}
