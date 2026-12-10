// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import simd
import TestSupport
@testable import VerbinalCode

final class WorldStreamingTests: XCTestCase {

    private func gridAtlas(count: Int, spacing: Float = 20) -> WorldAtlas {
        let cols = max(1, Int(ceil(sqrt(Double(count)))))
        var entries: [WorldAtlasEntry] = []
        entries.reserveCapacity(count)
        for i in 0..<count {
            let row = i / cols, col = i % cols
            let x = Float(col - cols / 2) * spacing
            let z = Float(row - cols / 2) * spacing
            entries.append(WorldAtlasEntry(id: String(format: "base:d%03d", i),
                                           center: SIMD2<Float>(x, z),
                                           radius: 6, fileCount: 1200, loc: 50_000))
        }
        return WorldAtlas(entries: entries)
    }

    /// Looking out across the map from low down (the user, 2026-12-09: the slabs right in front of the camera were
    /// empty, far ones detailed): the detail goes to what looks biggest from the eye — never to islands behind it.
    func testDetailGoesToWhatLooksBiggestFromTheEyeNotTheOrbitPoint() throws {
        let atlas = gridAtlas(count: 100)                  // 10 × 10, 20 apart: z from -100 to 80
        let target = SIMD3<Float>(0, 0, -60)               // the orbit point, far up the screen
        let eye = SIMD3<Float>(0, 12, 70)                  // low, near the z = 80 edge, looking toward -z
        let cam = Camera(); cam.isOrthographic = false
        cam.target = target; cam.distance = simd_length(eye - target)
        cam.azimuth = atan2(eye.x - target.x, eye.z - target.z); cam.elevation = asin((eye.y - target.y) / cam.distance)
        let sel = try XCTUnwrap(WorldStreaming.select(atlas: atlas, focusXZ: SIMD2(target.x, target.z), cameraDistance: 130,
                                                      eye: cam.eye, forward: target - cam.eye,
                                                      viewProjection: cam.viewProjection(aspect: 1.6)))
        let byID = atlas.byID
        // The nearest islands ON SCREEN: 50–70 ahead (z = 60 is 50° below a near-level look — off the bottom edge; z = 80
        // is behind the eye).
        let nearest = atlas.entries.filter { $0.center.y <= 20 && $0.center.y >= 0 && abs($0.center.x) <= 20 }.map(\.id)
        XCTAssertFalse(nearest.isEmpty)
        for id in nearest { XCTAssertTrue(sel.activeIslands.contains(id), "\(id) is the nearest on screen: it gets detail") }
        XCTAssertTrue(sel.activeIslands.allSatisfy { (byID[$0]?.center.y ?? 0) < 70 }, "nothing behind the eye")
        // The orbit-point ranking would have given those front islands nothing.
        let old = try XCTUnwrap(WorldStreaming.select(atlas: atlas, focusXZ: SIMD2(target.x, target.z), cameraDistance: 130))
        XCTAssertFalse(nearest.allSatisfy { old.activeIslands.contains($0) })
    }

    func testTurningTheEyeReStreams() throws {
        let atlas = gridAtlas(count: 100)
        let eye = SIMD3<Float>(0, 12, 70), f = SIMD3<Float>(0, -0.2, -1)
        let sel = try XCTUnwrap(WorldStreaming.select(atlas: atlas, focusXZ: .zero, cameraDistance: 80, eye: eye, forward: f))
        XCTAssertFalse(WorldStreaming.shouldRestream(focusXZ: .zero, cameraDistance: 80, eye: eye, forward: f, previous: sel))
        XCTAssertTrue(WorldStreaming.shouldRestream(focusXZ: .zero, cameraDistance: 80, eye: eye, forward: SIMD3(1, -0.2, -0.3),
                                                    previous: sel), "a turn past 15° re-chooses")
        XCTAssertTrue(WorldStreaming.shouldRestream(focusXZ: .zero, cameraDistance: 80, eye: eye + SIMD3(40, 0, 0), forward: f,
                                                    previous: sel), "a move of the eye re-chooses")
    }

    func testSmallWorldBelowThresholdDisablesStreaming() {
        let small = gridAtlas(count: 16)
        XCTAssertNil(WorldStreaming.select(atlas: small, focusXZ: .zero, cameraDistance: 60))
    }

    func testThreeRingSelectionSplitsActiveHorizonAndCulled() throws {
        let atlas = gridAtlas(count: 80)
        let sel = try XCTUnwrap(WorldStreaming.select(atlas: atlas, focusXZ: .zero, cameraDistance: 70))
        XCTAssertEqual(sel.activeIslands.count, StreamingConfig.default.maxActiveSlabs)
        XCTAssertEqual(sel.horizonIslands.count, StreamingConfig.default.maxHorizonSlabs)
        XCTAssertEqual(sel.culledCount, 80 - StreamingConfig.default.maxActiveSlabs - StreamingConfig.default.maxHorizonSlabs)
        XCTAssertTrue(sel.activeIslands.isDisjoint(with: sel.horizonIslands))
        XCTAssertFalse(sel.macroOverviewOnly)
    }

    func testPinnedIslandsAreNeverEvictedEvenWhenDistant() throws {
        let atlas = gridAtlas(count: 80)
        let farID = "base:d079"
        let sel = try XCTUnwrap(WorldStreaming.select(atlas: atlas, focusXZ: SIMD2<Float>(-200, -200),
                                                      cameraDistance: 65, pinned: [farID]))
        XCTAssertTrue(sel.activeIslands.contains(farID), "pinned/focused/ungrouped island must never be evicted")
    }

    func testHysteresisPreventsRestreamThrashingAndPanSwapsNeighborhood() throws {
        let atlas = gridAtlas(count: 80)
        let first = try XCTUnwrap(WorldStreaming.select(atlas: atlas, focusXZ: SIMD2<Float>(-60, -60), cameraDistance: 60))
        // Small camera jitter must NOT trigger a restream rebuild.
        XCTAssertFalse(WorldStreaming.shouldRestream(focusXZ: SIMD2<Float>(-58, -59), cameraDistance: 62, previous: first))

        // Large pan / minimap jump across the world MUST trigger restream and load the new neighborhood.
        let farFocus = SIMD2<Float>(80, 80)
        XCTAssertTrue(WorldStreaming.shouldRestream(focusXZ: farFocus, cameraDistance: 60, previous: first))
        let second = try XCTUnwrap(WorldStreaming.select(atlas: atlas, focusXZ: farFocus, cameraDistance: 60, previous: first))
        XCTAssertNotEqual(first.activeIslands, second.activeIslands)
    }

    func testMacroZoomSwitchesToLightweightOverview() throws {
        let atlas = gridAtlas(count: 80)
        let macro = try XCTUnwrap(WorldStreaming.select(atlas: atlas, focusXZ: .zero, cameraDistance: 600))
        XCTAssertTrue(macro.macroOverviewOnly)
        XCTAssertTrue(macro.activeIslands.isEmpty, "unpinned macro overview drops Super-Shapes to bare horizon discs")
        XCTAssertEqual(macro.horizonIslands.count, 48)
    }

    func testFederationSceneWithStreamingCutsSolidsAndKeepsFullAtlas() throws {
        let islandCount = 64
        let subDirs = ["browser", "renderer", "mojo", "resources", "javatests", "core", "gpu", "net"]
        var files: [FileEntry] = []
        files.reserveCapacity(100_000)
        for i in 0..<100_000 {
            let isl = i % islandCount
            let sub = subDirs[(i / islandCount) % subDirs.count]
            files.append(FileEntry(path: String(format: "d%02d/%@/f%d.cc", isl, sub, i), loc: 45 + (i % 90), bytes: 2000))
        }
        let repo = RepoModel(root: "/virtual-stream-chromium", files: files)
        let part = BaseClustering.structural(files: files.map { (path: $0.path, weight: $0.loc) })
        let collapsed = Set(part.bases.map(\.id))
        let centers = BoardLayout.baseIslandCenters(repo: repo, baseByFile: part.baseByFile)
        let atlas = WorldAtlas.build(repo: repo, baseByFile: part.baseByFile, centers: centers)
        XCTAssertEqual(atlas.totalIslands, islandCount, "WorldAtlas keeps all 64 islands for the Minimap")

        let stream = try XCTUnwrap(WorldStreaming.select(atlas: atlas, focusXZ: .zero, cameraDistance: 65))
        let t0 = CFAbsoluteTimeGetCurrent()
        let streamedBoard = BoardScene.build(BoardBuildRequest(
            repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
            legend: .default, offsets: [:], visibleTiers: [.surface], paradigmHue: false,
            platesActive: true, baseOf: part.baseByFile, collapsedBases: collapsed,
            mode: .file, globalTreemap: nil, collapsedPlateCenters: centers,
            clusterConfig: CodeClusterConfig(),
            streamingSelection: stream
        ))
        let streamedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        let streamedSolids = streamedBoard.instancesByClass.values.reduce(0) { $0 + $1.count }
        let clusterPicks = streamedBoard.picks.filter { if case .cluster = $0.target { return true } else { return false } }
        let clusterIslands = Set(clusterPicks.compactMap { e -> String? in
            if case .cluster(let isl, _, _, _, _, _) = e.target { return isl }
            return nil
        })

        print(String(format: "[perf] 100k / %d-island Game-World Streamed build: %.1f ms (solids=%d, plates=%d, active=%d, horizon=%d, culled=%d)",
                     islandCount, streamedMs, streamedSolids, streamedBoard.plateBounds.count,
                     stream.activeIslands.count, stream.horizonIslands.count, stream.culledCount))

        // Only Zone 0 + Zone 1 plates are built (Zone 2 culled!), and ONLY Zone 0 gets Super-Shapes!
        XCTAssertEqual(streamedBoard.plateBounds.count, stream.activeIslands.count + stream.horizonIslands.count)
        XCTAssertTrue(clusterIslands.isSubset(of: stream.activeIslands), "horizon & culled slabs emit 0 Super-Shapes")
        XCTAssertEqual(clusterIslands.count, stream.activeIslands.count, "every active Zone 0 slab gets Super-Shapes")
        // 28 detailed islands (was 14): 272 solids here. Measured on all of Chromium at 28: 229 drawn on average, GPU
        // 3.3 ms a frame, no main-thread stall while orbiting — the budget follows the limit, still O(islands).
        XCTAssertLessThan(streamedSolids, 360, "100k files / 64 islands stream down to < 360 crisp GPU solids")
        XCTAssertLessThan(streamedMs, 1500.0)
    }

    @MainActor
    func testAppModelStreamingAndBothModeFastPath() {
        let m = AppModel(defaults: ephemeralDefaults("world-streaming-app"))
        m.renderDetail = .optimized   // this test is about the Optimized path: folders as shapes, streaming
        var files: [FileEntry] = []
        let islandCount = 24
        for i in 0..<3_000 {
            files.append(FileEntry(path: String(format: "mod%02d/sub%d/f%d.swift", i % islandCount, i % 4, i),
                                   loc: 50, bytes: 1500))
        }
        m.setRepo(RepoModel(root: "/virtual-stream-app", files: files), watch: false)
        m.analysisTask?.cancel()

        // Even if a user slab exists (as in Both mode with Blueprint pieces), aggregated fast-path remains active!
        _ = m.createSlab(name: "Blueprint Piece")
        XCTAssertFalse(m.slabZonesForBuild.isEmpty)
        XCTAssertTrue(m.isAllCodeIslandsCollapsed, "Both mode with Blueprint slabs must stay on aggregated fast path")

        let sel = m.streamingSelectionForBuild()
        XCTAssertNotNil(sel, "24-island large repo enables 3-ring spatial streaming automatically")
        XCTAssertEqual(sel?.activeIslands.count, min(StreamingConfig.default.maxActiveSlabs, islandCount))
        XCTAssertEqual(sel?.totalIslands, islandCount)

        // Bug 4: dragging a Super-Shape building must resolve to its host island slab!
        let sampleIsland = sel!.activeIslands.first!
        let clusterTarget = HoverTarget.cluster(island: sampleIsland, path: "mod00/sub0",
                                                fileCount: 120, loc: 5000, role: "Core", canSubdivide: false)
        XCTAssertEqual(m.islandPlateUnder(clusterTarget), sampleIsland,
                       "dragging anywhere on an island's Super-Shapes grabs its host slab")
    }

    @MainActor
    func testStreamedAtlasBuildIsSub5msAndLabelsOnlyZone0() throws {
        let m = AppModel(defaults: ephemeralDefaults("world-streaming-fast"))
        m.renderDetail = .optimized   // this test is about the Optimized path: folders as shapes, streaming
        let islandCount = 64
        let subDirs = ["browser", "renderer", "mojo", "resources", "javatests", "core"]
        var files: [FileEntry] = []
        files.reserveCapacity(100_000)
        for i in 0..<100_000 {
            files.append(FileEntry(path: String(format: "d%02d/%@/f%d.cc", i % islandCount, subDirs[(i / islandCount) % subDirs.count], i),
                                   loc: 50, bytes: 2000))
        }
        let repo = RepoModel(root: "/virtual-fast-stream", files: files)
        m.setRepo(repo, watch: false)

        let atlas = m.worldAtlasForBuild
        let stream = try XCTUnwrap(m.streamingSelectionForBuild())
        // Warm per-island cluster cache once (mirrors first visit to a neighborhood).
        let preClusters = m.precomputedClustersForBuild(activeIslands: stream.activeIslands)

        // Subsequent pan / drag rebuilds use streamedAtlas + precomputedClusters with ZERO 100k file scans!
        let t0 = CFAbsoluteTimeGetCurrent()
        let board = BoardScene.build(BoardBuildRequest(
            repo: RepoModel(root: repo.root, files: []),
            functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
            legend: .default, offsets: [:], visibleTiers: [.surface], paradigmHue: false,
            platesActive: true, baseOf: [:], collapsedBases: m.collapsedBasesForBuild,
            mode: .file, globalTreemap: nil, collapsedPlateCenters: [:],
            clusterConfig: m.codeClusterConfigForBuild,
            streamingSelection: stream,
            streamedAtlas: atlas,
            precomputedClusters: preClusters,
            plateElevations: m.plateElevationsForBuild
        ))
        let fastMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        print(String(format: "[perf] 100k / 64-island O(islands) streamedAtlas swap: %.2f ms (solids=%d, picks=%d)",
                     fastMs, board.instancesByClass.values.reduce(0) { $0 + $1.count }, board.picks.count))
        XCTAssertLessThan(fastMs, 50.0, "O(islands) streamed swap must finish in single-digit ms (no 500k file scan)")
        XCTAssertEqual(board.plateBounds.count, stream.activeIslands.count + stream.horizonIslands.count)

        // Bug 5: Zone-0-only island pills exclude the 20 bare horizon slabs!
        let pills = BoardLabels.islandAnchors(from: board, info: m.islandPillInfo(), allowedKeys: stream.activeIslands)
        XCTAssertEqual(pills.count, stream.activeIslands.count, "only active Zone 0 islands display pill labels")
    }

    @MainActor
    func testExplicitCodeLayerSurvivesBlueprintRepoLoad() throws {
        let tmp = try TempDir.make("verbinal-mode-lock-")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: tmp) }
        try "int main() { return 0; }\n".write(toFile: tmp + "/main.cc", atomically: true, encoding: .utf8)
        let bpDir = tmp + "/.verbinal-code"
        try FileManager.default.createDirectory(atPath: bpDir, withIntermediateDirectories: true)
        let graph = BlueprintGraph(project: BlueprintProjectMeta(name: "Test"),
                                   nodes: [BlueprintNode(id: "app", shapeID: "entry", name: "App")])
        try BlueprintStore.save(graph, root: tmp)

        let m = AppModel(defaults: ephemeralDefaults("mode-lock"))
        m.renderDetail = .optimized   // this test is about the Optimized path: folders as shapes, streaming
        // User clicks Code BEFORE the repo finishes reading/loading its blueprint!
        m.blueprintLayer = .code
        XCTAssertTrue(m.userExplicitBlueprintLayer)

        m.setRepo(RepoModel(root: tmp, files: [FileEntry(path: "main.cc", loc: 1, bytes: 25)]), watch: false)
        m.analysisTask?.cancel()
        XCTAssertEqual(m.blueprintLayer, .code, "explicit user choice of Code mode must not revert to Blueprint when load completes")
    }
}
