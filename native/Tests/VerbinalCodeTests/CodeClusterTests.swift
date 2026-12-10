// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import simd
import TestSupport
@testable import VerbinalCode

final class CodeClusterTests: XCTestCase {

    func testSemanticClassificationMapsRolesToDistinctShapes() {
        XCTAssertEqual(CodeClusterLayout.classify(folderName: "javatests").shape, .capsule)
        XCTAssertEqual(CodeClusterLayout.classify(folderName: "resources").shape, .cylinder)
        XCTAssertEqual(CodeClusterLayout.classify(folderName: "mojo").shape, .octahedron)
        XCTAssertEqual(CodeClusterLayout.classify(folderName: "browser").shape, .cone)
        XCTAssertEqual(CodeClusterLayout.classify(folderName: "blink").shape, .strata)
        XCTAssertEqual(CodeClusterLayout.classify(folderName: "base_core").shape, .cappedPrism)
    }

    func testPartitionIslandRollsUpTailSubdividesLargeAndUngroupsLeaf() {
        var files: [FileEntry] = []
        // One huge folder with subfolders (> 250 files → subdivides when ungrouped)
        for sub in ["renderer", "core", "platform"] {
            for i in 0..<110 {
                files.append(FileEntry(path: "third_party/blink/\(sub)/f\(i).cc", loc: 120, bytes: 4800))
            }
        }
        // One small leaf folder (≤ 250 files → reveals real files when ungrouped)
        for i in 0..<24 {
            files.append(FileEntry(path: "third_party/skia/draw\(i).cc", loc: 90, bytes: 3600))
        }
        // 16 smaller sibling folders to trigger `·other` tail rollup past maxClustersPerIsland = 10
        for d in 0..<16 {
            for i in 0..<4 {
                files.append(FileEntry(path: "third_party/lib\(String(format: "%02d", d))/src\(i).cc", loc: 30, bytes: 1200))
            }
        }

        // Default grouped state: ≤ 10 Super-Shapes, 0 loose files, `·other` tail present, blink is subdividable.
        let baseCfg = CodeClusterConfig(ungroupedPaths: [], leafFileLimit: 250, maxClustersPerIsland: 10)
        let grouped = CodeClusterLayout.partitionIsland(islandKey: "base:third_party", files: files, config: baseCfg)
        XCTAssertEqual(grouped.clusters.count, 10)
        XCTAssertTrue(grouped.looseFiles.isEmpty)
        XCTAssertEqual(grouped.clusters.first(where: { $0.path == "third_party/blink" })?.canSubdivide, true)
        XCTAssertEqual(grouped.clusters.first(where: { $0.path == "third_party/skia" })?.canSubdivide, false)
        XCTAssertNotNil(grouped.clusters.first(where: { $0.path == "third_party/·other" }))

        // Ungrouping `third_party/blink` (> 250 files) subdivides into renderer/core/platform sub-clusters, 0 loose files.
        let subCfg = CodeClusterConfig(ungroupedPaths: ["third_party/blink"], leafFileLimit: 250, maxClustersPerIsland: 10)
        let subdivided = CodeClusterLayout.partitionIsland(islandKey: "base:third_party", files: files, config: subCfg)
        XCTAssertTrue(subdivided.looseFiles.isEmpty)
        let subPaths = Set(subdivided.clusters.map(\.path))
        XCTAssertFalse(subPaths.contains("third_party/blink"))
        XCTAssertTrue(subPaths.contains("third_party/blink/renderer"))
        XCTAssertTrue(subPaths.contains("third_party/blink/core"))
        XCTAssertTrue(subPaths.contains("third_party/blink/platform"))

        // Ungrouping leaf `third_party/skia` (24 files) reveals all 24 individual files.
        let leafCfg = CodeClusterConfig(ungroupedPaths: ["third_party/skia"], leafFileLimit: 250, maxClustersPerIsland: 10)
        let ungroupedLeaf = CodeClusterLayout.partitionIsland(islandKey: "base:third_party", files: files, config: leafCfg)
        XCTAssertEqual(ungroupedLeaf.looseFiles.count, 24)
        XCTAssertFalse(ungroupedLeaf.clusters.contains { $0.path == "third_party/skia" })

        // Ungrouping `third_party/·other` promotes the rolled-up folders into individual Super-Shapes.
        let tailCfg = CodeClusterConfig(ungroupedPaths: ["third_party/·other"], leafFileLimit: 250, maxClustersPerIsland: 10)
        let expandedTail = CodeClusterLayout.partitionIsland(islandKey: "base:third_party", files: files, config: tailCfg)
        XCTAssertGreaterThan(expandedTail.clusters.count, 10)
        XCTAssertFalse(expandedTail.clusters.contains { $0.path == "third_party/·other" })
    }

    func testFederationSceneWithCodeClustersEmitsSuperShapesAndRespondsToUngroup() {
        let islandCount = 25
        let subDirs = ["browser", "renderer", "mojo", "resources", "javatests", "core", "gpu", "net"]
        var files: [FileEntry] = []
        files.reserveCapacity(100_000)
        for i in 0..<100_000 {
            let isl = i % islandCount
            let sub = subDirs[(i / islandCount) % subDirs.count]
            let nest = (i / (islandCount * subDirs.count)) % 4
            files.append(FileEntry(path: "dist\(isl)/\(sub)/n\(nest)/f\(i).cc", loc: 35 + (i % 140), bytes: 2400))
        }
        // Add one compact leaf cluster (40 files) we can ungroup cleanly.
        for j in 0..<40 {
            files.append(FileEntry(path: "dist0/leaf_mod/m\(j).cc", loc: 80, bytes: 3200))
        }
        let repo = RepoModel(root: "/virtual-chromium-clusters", files: files)
        let part = BaseClustering.structural(files: files.map { (path: $0.path, weight: $0.loc) })
        let collapsed = Set(part.bases.map(\.id))
        let centers = BoardLayout.baseIslandCenters(repo: repo, baseByFile: part.baseByFile)

        let t0 = CFAbsoluteTimeGetCurrent()
        let board = BoardScene.build(BoardBuildRequest(
            repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
            legend: .default, offsets: [:], visibleTiers: [.surface], paradigmHue: false,
            platesActive: true, baseOf: part.baseByFile, collapsedBases: collapsed,
            mode: .file, globalTreemap: nil, collapsedPlateCenters: centers,
            clusterConfig: CodeClusterConfig()
        ))
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        let totalSolids = board.instancesByClass.values.reduce(0) { $0 + $1.count }
        let clusterPicks = board.picks.filter { if case .cluster = $0.target { return true } else { return false } }
        print(String(format: "[perf] 100k federation Semantic Super-Shapes build: %.1f ms (solids=%d, clusters=%d, picks=%d)",
                     ms, totalSolids, clusterPicks.count, board.picks.count))

        // Must emit sculpted Super-Shapes (> island slabs alone, << 100k individual files) and stay fast!
        XCTAssertGreaterThan(clusterPicks.count, islandCount * 4, "every island should show sculpted Super-Shape buildings")
        XCTAssertLessThan(totalSolids, 600, "100k files must compress into a few hundred crisp GPU solids")
        XCTAssertLessThan(ms, 2000.0)

        // Ungroup the 40-file leaf cluster → 40 real .file picks appear while other 100k files stay Super-Shapes!
        let ungrouped = BoardScene.build(BoardBuildRequest(
            repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
            legend: .default, offsets: [:], visibleTiers: [.surface], paradigmHue: false,
            platesActive: true, baseOf: part.baseByFile, collapsedBases: collapsed,
            mode: .file, globalTreemap: nil, collapsedPlateCenters: centers,
            clusterConfig: CodeClusterConfig(ungroupedPaths: ["dist0/leaf_mod"])
        ))
        let filePicks = ungrouped.picks.filter { if case .file = $0.target { return true } else { return false } }
        XCTAssertEqual(filePicks.count, 40, "ungrouping a 40-file leaf cluster reveals its 40 individual file glyphs")
        let totalSolidsAfter = ungrouped.instancesByClass.values.reduce(0) { $0 + $1.count }
        XCTAssertLessThan(totalSolidsAfter, 650, "all other 100,000 files remain compact Super-Shapes")
    }

    func testFileTreeDepthCapAndFastStatEnforceM5MemoryBudget() throws {
        var files: [FileEntry] = []
        files.reserveCapacity(30_000)
        for i in 0..<30_000 {
            files.append(FileEntry(path: "top\(i % 15)/sub\(i % 8)/deep\(i % 5)/leaf/f\(i).cc", loc: 50, bytes: 2100))
        }
        let uiTree = FileTree.buildForUI(from: files)
        func countNodes(_ nodes: [FileTreeNode]) -> Int {
            nodes.reduce(0) { $0 + 1 + ($1.children.map(countNodes) ?? 0) }
        }
        let totalNodes = countNodes(uiTree)
        XCTAssertEqual(uiTree.count, 15)
        XCTAssertLessThan(totalNodes, 500, "30k deep files should cap UI FileTree to ~135 folder nodes, not 30,000+ objects")
        XCTAssertEqual(uiTree.reduce(0) { $0 + $1.loc }, 30_000 * 50, "folder LOC rollups remain exact despite depth cap")

        // Verify fast lstat-only stat works cleanly on a real file.
        let tmp = try TempDir.make("verbinal-faststat-")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: tmp) }
        let sample = String(repeating: "int x = 1; // line of code\n", count: 100)
        try sample.write(toFile: tmp + "/sample.cc", atomically: true, encoding: .utf8)
        let entry = try XCTUnwrap(RepoLoader.statFileFast(root: tmp, path: "sample.cc"))
        XCTAssertEqual(entry.bytes, sample.utf8.count)
        XCTAssertGreaterThan(entry.loc, 0)
    }

    @MainActor
    func testAppModelClusterUngroupRegroupAndFederationLazyAnalysis() async throws {
        let m = AppModel(defaults: ephemeralDefaults("clusters-appmodel"))
        m.renderDetail = .optimized   // this test is about the Optimized path: folders as shapes, streaming
        let n = AppModel.aggregateAboveFiles + 10
        var files: [FileEntry] = []
        files.reserveCapacity(n)
        for i in 0..<n {
            files.append(FileEntry(path: "d\(i % 12)/s\(i % 6)/f\(i).cc", loc: 40, bytes: 1600))
        }
        let repo = RepoModel(root: "/virtual-fed-lazy", files: files)
        m.setRepo(repo, watch: false)

        // M5 16 GB RAM budget: federation startup skips eager whole-repo analysis!
        XCTAssertNil(m.buildProgress, "federation in Super-Shape mode skips eager 500k-file startup parsing")
        XCTAssertNotNil(m.codeClusterConfigForBuild)
        XCTAssertTrue(m.ungroupedClusters.isEmpty)

        // Double-clicking a cluster in the simplified world goes INTO its island: the island is the stage, whole and in
        // detail, the rest of the world gone — never one shape opened in place among simplified islands.
        m.openInCode(.cluster(island: "base:d0", path: "d0/s0", fileCount: 100, loc: 4000, role: "Core", canSubdivide: false))
        // Nobody has read d0 yet: it is read first, and the stage opens when it is — drawn once.
        XCTAssertEqual(m.pendingDissect?.island, "base:d0")
        for _ in 0..<400 where m.dissectedIsland == nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(m.dissectedIsland, "base:d0")
        XCTAssertTrue(m.ungroupedClusters.isEmpty)
        // On the stage, a shape still opens and closes in place.
        m.ungroupCluster(path: "d0/s0", island: "base:d0")
        XCTAssertTrue(m.ungroupedClusters.contains("d0/s0"))
        XCTAssertTrue(m.hasUngroupedClusters(inIsland: "base:d0"))
        XCTAssertFalse(m.hasUngroupedClusters(inIsland: "base:d1"))

        m.regroupAllClusters(inIsland: "base:d0")
        XCTAssertTrue(m.ungroupedClusters.isEmpty)
    }
}
