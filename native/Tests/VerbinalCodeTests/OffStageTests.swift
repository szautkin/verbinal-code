// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Metal
import simd
import XCTest
@testable import VerbinalCode

/// Dissect takes the rest of the world off the stage: it folds away and, once folded, the GPU draws none of it — not
/// grey behind the stage (Chromium: half a million buildings the person stepped out of). Stepping out brings it back.
@MainActor
final class OffStageRenderTests: XCTestCase {
    private func twoIslands() throws -> (Renderer, MTLTexture, aCount: Int, bCount: Int) {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let files = (0..<60).map { FileEntry(path: ($0 < 20 ? "a/" : "b/") + "f\($0).swift", loc: 40 + $0 * 7, bytes: 2000) }
        let baseOf = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.path.hasPrefix("a/") ? "base:a" : "base:b") })
        let apart = Dictionary(uniqueKeysWithValues: files.filter { $0.path.hasPrefix("b/") }.map { ($0.path, SIMD2<Float>(60, 0)) })
        let r = BoardBuildRequest(repo: RepoModel(root: "/virtual-offstage", files: files), functionsByFile: [:], importsByFile: [:],
                                  callEdges: [], externalRefs: [], legend: .default, offsets: apart, visibleTiers: [.surface],
                                  paradigmHue: false, platesActive: true, baseOf: baseOf, collapsedBases: [], mode: .file)
        let board = BoardScene.build(r)
        renderer.setScene(board)
        renderer.spotlightCuts = true
        // The whole world in view, so whatever the cull leaves out it leaves out for being off the stage.
        let a = try XCTUnwrap(renderer.islandExtent("base:a")), b = try XCTUnwrap(renderer.islandExtent("base:b"))
        let mid = (simd_min(a.min, b.min) + simd_max(a.max, b.max)) / 2
        camera.target = mid; camera.distance = 160; camera.targetDistance = 160; camera.azimuth = 0.6; camera.elevation = 0.8
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: 400, height: 300, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        var aCount = 0, bCount = 0
        for (i, e) in board.picks.enumerated() {
            switch i < board.pickIsland.count ? board.pickIsland[i] : nil {
            case "base:a"?: aCount += e.count
            case "base:b"?: bCount += e.count
            default: break
            }
        }
        return (renderer, tex, aCount, bCount)
    }

    private func cameraDrawn(_ r: Renderer, _ tex: MTLTexture) -> Int {
        r.renderFrameForTest(into: tex, size: CGSize(width: tex.width, height: tex.height))
        let n = r.cullCounts()
        return (n[.near] ?? 0) + (n[.far] ?? 0) + (n[.speck] ?? 0)
    }

    func testTheWorldOffTheStageLeavesEveryDrawListAndComesBack() throws {
        let (renderer, tex, aCount, bCount) = try twoIslands()
        XCTAssertGreaterThan(bCount, aCount, "the island off the stage is the bigger one")
        let whole = cameraDrawn(renderer, tex)
        XCTAssertGreaterThanOrEqual(whole, aCount + bCount, "the whole world is drawn (\(whole))")
        let shadows = { (renderer.cullCounts()[.lightNear] ?? 0) + (renderer.cullCounts()[.lightFar] ?? 0) }
        let wholeShadows = shadows()

        renderer.setIsolation("base:a")
        XCTAssertGreaterThan(renderer.offStageCount, 0)
        let staged = cameraDrawn(renderer, tex)
        XCTAssertTrue(renderer.offStageCulled)
        XCTAssertLessThanOrEqual(staged, whole - bCount, "the other island is drawn by no one (\(staged) of \(whole))")
        XCTAssertGreaterThan(staged, 0, "the stage is")
        XCTAssertLessThan(shadows(), wholeShadows, "…and casts no shadow")
        XCTAssertLessThanOrEqual(renderer.cullCounts()[.mirror] ?? 0, staged, "…nor a reflection")

        // Not on the board for picking, the fit or the assistant's scene boxes either.
        XCTAssertFalse(renderer.pickBoxes().contains { $0.island == "base:b" })
        let shown = try XCTUnwrap(renderer.shownBounds()), a = try XCTUnwrap(renderer.islandExtent("base:a"))
        XCTAssertLessThan(shown.max.x, a.max.x + 1, "the box of what is drawn is the stage's")
        let box = try XCTUnwrap(renderer.stageBox)
        XCTAssertEqual(box.min.x, a.min.x, accuracy: 0.001)

        // A district focused inside the stage greys its siblings; it never takes the stage's own island away.
        renderer.setIsolation("base:a", district: "a")
        XCTAssertEqual(cameraDrawn(renderer, tex), staged, "the stage's districts stay drawn")

        renderer.setIsolation(nil)
        XCTAssertEqual(cameraDrawn(renderer, tex), whole, "stepping out brings the world back")
        XCTAssertEqual(renderer.offStageCount, 0)
        XCTAssertNil(renderer.stageBox)
    }

    func testOffStageInstancesCarryTheirBitAndLoseIt() throws {
        let (renderer, tex, _, _) = try twoIslands()
        _ = cameraDrawn(renderer, tex)
        let board = renderer.pickBoxes()
        let bPick = try XCTUnwrap(board.firstIndex { $0.island == "base:b" })
        let aPick = try XCTUnwrap(board.firstIndex { $0.island == "base:a" })
        renderer.setIsolation("base:a")
        XCTAssertNotEqual((renderer.flagsForTest(pick: bPick) ?? 0) & Renderer.offStageBit, 0)
        XCTAssertEqual((renderer.flagsForTest(pick: aPick) ?? 0) & Renderer.offStageBit, 0)
        renderer.setIsolation(nil)
        _ = cameraDrawn(renderer, tex)   // the fade back runs out (cut) and the marks come off
        XCTAssertEqual((renderer.flagsForTest(pick: bPick) ?? 0) & Renderer.offStageBit, 0)
    }
}

/// The overlays that aren't instances follow the stage: a name, a ground shadow or a ring over a folded-away island
/// would hang in the air.
final class OffStageOverlayTests: XCTestCase {
    func testDecalsStayByOwnerOrWhereTheyArePainted() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 4, height: 4, mipmapped: false)
        let tex = try XCTUnwrap(device.makeTexture(descriptor: d))
        func at(_ x: Float, _ z: Float, owner: String? = nil) -> DecalPass.Decal {
            DecalPass.Decal(model: translationMatrix(SIMD3(x, 0, z)), texture: tex, owner: owner)
        }
        let rect: BoardViewport.StageRect = (SIMD2(0, 0), SIMD2(10, 10))
        let all = [at(5, 5), at(50, 5), at(30, 30, owner: "base:a"), at(5, 5, owner: "base:b")]
        let kept = BoardViewport.staged(all, stage: "base:a", rect: rect)
        XCTAssertEqual(kept.count, 2, "the spray on the stage and the stage's own atlas label (on the water beside it)")
        XCTAssertTrue(kept.contains { $0.owner == "base:a" })
        XCTAssertFalse(kept.contains { $0.owner == "base:b" }, "a neighbour's name goes even over the stage")
        XCTAssertEqual(BoardViewport.staged(all, stage: nil, rect: nil).count, 4, "no stage: the world's")
    }

    func testOverTheStageHasAUnitOfSlack() {
        let r: BoardViewport.StageRect = (SIMD2(0, 0), SIMD2(10, 10))
        XCTAssertTrue(BoardViewport.over(SIMD2(10.5, -0.5), r))
        XCTAssertFalse(BoardViewport.over(SIMD2(12, 5), r))
    }
}

/// Devnions walk only where something is drawn: on the stage while an island is dissected.
@MainActor
final class OffStagePeopleTests: XCTestCase {
    private func people() throws -> PeopleSystem {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let p = try XCTUnwrap(PeopleSystem(device: device, ringSize: 3))
        var t = PeopleSystem.BoardTargets()
        for i in 0..<40 {   // island a: x ∈ 0…9; island b: x ∈ 100…109
            let onA = i < 20
            t.centers.append(SIMD2(Float(i % 10) + (onA ? 0 : 100), Float(i / 10)))
            t.half.append(0.4); t.y.append(0.5); t.module.append(onA ? "base:a" : "base:b")
        }
        p.setBoardTargets(t)
        return p
    }

    func testWalkersLeaveTheFoldedWorldAndRoamOnlyTheStage() throws {
        let p = try people()
        p.setWanderers(6, now: 0)
        XCTAssertEqual(p.walkerCountForTest, 6)
        p.setStage("base:a", box: (SIMD2(-1, -1), SIMD2(10, 4)))
        p.setWanderers(6, now: 0.1)   // the frame tops them back up — on the stage
        XCTAssertEqual(p.walkerCountForTest, 6)
        for k in 1...40 { p.update(now: 0.1 + Double(k) * 0.25) }
        for i in 0..<p.spawnedCount {
            XCTAssertLessThan(p.spawnedPosition(i).x, 20, "walker \(i) stays on the stage")
            if let t = p.walkerTarget(i) { XCTAssertLessThan(t.x, 20, "…and heads nowhere else") }
        }
        // The assistant reading a file off the stage sends no one into the void.
        p.setWanderers(0, now: 11)
        p.walkerVisit(boxCenter: SIMD2(104, 1), half: 0.4, y: 0.5, module: "base:b", now: 11.1)
        XCTAssertEqual(p.walkerCountForTest, 0)
        p.walkerVisit(boxCenter: SIMD2(4, 1), half: 0.4, y: 0.5, module: "base:a", now: 11.2)
        XCTAssertEqual(p.walkerCountForTest, 1, "on the stage it does")

        p.setStage(nil, box: nil)
        p.setWanderers(6, now: 12)
        for k in 1...200 { p.update(now: 12 + Double(k) * 0.25) }
        p.setWanderers(PeopleSystem.maxWanderers, now: 70)
        XCTAssertEqual(p.walkerCountForTest, PeopleSystem.maxWanderers, "stepping out: the whole board again")
    }

    func testAnIslandWithNoBoxesOnTheStageHasNoWalkers() throws {
        let p = try people()
        p.setStage("base:none", box: (SIMD2(500, 500), SIMD2(510, 510)))
        p.setWanderers(6, now: 0)
        XCTAssertEqual(p.walkerCountForTest, 0)
    }
}
