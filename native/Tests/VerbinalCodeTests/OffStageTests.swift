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

    /// The stage is ONE number: every instance carries its island's index (made with the scene, off the main actor), the
    /// shaders and the cull compare it with the stage — no per-instance write when an island is dissected.
    func testTheStageIsOneIndexNotAWriteToEveryInstance() throws {
        let (renderer, tex, _, _) = try twoIslands()
        _ = cameraDrawn(renderer, tex)
        let board = renderer.pickBoxes()
        let bPick = try XCTUnwrap(board.firstIndex { $0.island == "base:b" })
        let aPick = try XCTUnwrap(board.firstIndex { $0.island == "base:a" })
        let a = try XCTUnwrap(renderer.islandIndexForTest(pick: aPick)), b = try XCTUnwrap(renderer.islandIndexForTest(pick: bPick))
        XCTAssertNotEqual(a, b)
        let before = renderer.flagsForTest(pick: bPick)
        renderer.setIsolation("base:a")
        XCTAssertEqual(renderer.stageIndex, a)
        XCTAssertTrue(renderer.isOffStage(bPick)); XCTAssertFalse(renderer.isOffStage(aPick))
        XCTAssertEqual(renderer.flagsForTest(pick: bPick), before, "nothing is written into the off-stage instances")
        renderer.setIsolation(nil)
        _ = cameraDrawn(renderer, tex)   // the fade back runs out (cut) and the stage clears
        XCTAssertEqual(renderer.stageIndex, 0)
        XCTAssertFalse(renderer.isOffStage(bPick))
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
        let rect = GroundRect(min: SIMD2(0, 0), max: SIMD2(10, 10))
        let all = [at(5, 5), at(50, 5), at(30, 30, owner: "base:a"), at(5, 5, owner: "base:b")]
        let kept = BoardViewport.staged(all, stage: "base:a", rect: rect)
        XCTAssertEqual(kept.count, 2, "the spray on the stage and the stage's own atlas label (on the water beside it)")
        XCTAssertTrue(kept.contains { $0.owner == "base:a" })
        XCTAssertFalse(kept.contains { $0.owner == "base:b" }, "a neighbour's name goes even over the stage")
        XCTAssertEqual(BoardViewport.staged(all, stage: nil, rect: nil).count, 4, "no stage: the world's")
    }

    func testAGroundRectHasSlackAndRidesAMove() {
        let r = GroundRect(min: SIMD2(0, 0), max: SIMD2(10, 10))
        XCTAssertTrue(r.contains(SIMD2<Float>(10.5, -0.5), slack: 1))
        XCTAssertFalse(r.contains(SIMD2<Float>(12, 5), slack: 1))
        XCTAssertTrue(r.contains(SIMD3<Float>(5, 40, 5)), "height doesn't matter: a beam up to the stage's sky is over it")
        let moved = r.carried(by: translationMatrix(SIMD3(30, 2, -5)))
        XCTAssertEqual(moved, GroundRect(min: SIMD2(30, -5), max: SIMD2(40, 5)))
        let turned = r.carried(by: plateTransform(delta: .zero, rotation: simd_quatf(angle: .pi / 4, axis: SIMD3(0, 1, 0)),
                                                  center: SIMD3(5, 0, 5)))
        XCTAssertGreaterThan(turned.max.x - turned.min.x, 14, "turned 45°: the box round its corners is wider")
    }

    /// Every line overlay clips itself: a link out to a folded-away island goes, whoever made it (the steady board, a
    /// live drag's rubber-band, a selection's beams), and dragging the stage keeps its own lines while they ride.
    func testALinePassDrawsOnlyWhatLiesOverTheStage() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let pass = try EdgePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        let stage = GroundRect(min: SIMD2(0, 0), max: SIMD2(10, 10))
        let inside = LineSeg(a: SIMD3(2, 1, 2), b: SIMD3(8, 30, 8), color: .one)       // a file to the stage's own sky
        let out = LineSeg(a: SIMD3(5, 1, 5), b: SIMD3(80, 1, 5), color: .one)          // to an island that folded away
        let away = LineSeg(a: SIMD3(70, 1, 0), b: SIMD3(90, 1, 0), color: .one)        // between two islands off the stage
        pass.setSegments([inside, out, away], device: device)
        XCTAssertEqual(pass.shown.count, 3, "no stage: the world's")
        pass.setClip([stage], device: device)
        XCTAssertEqual(pass.shown.count, 1, "dissected: only the line over the stage")
        XCTAssertEqual(pass.shown.first?.b, inside.b)

        // A live drag of the stage 30 to the right: its lines ride, the clip is where it was and where it is.
        let xf = translationMatrix(SIMD3(30, 0, 0))
        func ride(_ p: SIMD3<Float>) -> SIMD3<Float> { stage.contains(p, slack: 1) ? p + SIMD3(30, 0, 0) : p }
        pass.setClip([stage, stage.carried(by: xf)], device: device, redraw: false)
        XCTAssertEqual(pass.shown.count, 1, "the clip waits for the drag's own redraw")
        pass.setSegments([inside, out, away].map { LineSeg(a: ride($0.a), b: ride($0.b), color: $0.color) }, device: device)
        XCTAssertEqual(pass.shown.count, 1, "the stage's line rides along; the stretched one out to the world does not show")
        XCTAssertEqual(pass.shown.first?.a.x ?? 0, 32, accuracy: 0.001)

        pass.setClip([], device: device)
        XCTAssertEqual(pass.shown.count, 3, "stepping out: every line again, from what was given")
    }
}

/// A link is a dozen pieces: the clip keeps or drops it WHOLE. Clipping piece by piece left the near half of every link
/// out to a folded-away island hanging over the stage — the "strings" seen moving a dissected island on Chromium.
final class WholeLineClipTests: XCTestCase {
    private func arc(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> [LineSeg] {
        let pts = (0...12).map { i -> SIMD3<Float> in let t = Float(i) / 12; return a + (b - a) * t + SIMD3(0, 4 * t * (1 - t), 0) }
        return zip(pts, pts.dropFirst()).map { LineSeg(a: $0, b: $1, color: .one) }.joined()
    }

    func testALinkOutToAFoldedIslandGoesWholeAndOneOnTheStageStaysWhole() {
        let stage = [GroundRect(min: SIMD2(0, 0), max: SIMD2(10, 10))]
        let out = arc(SIMD3(5, 1, 5), SIMD3(60, 1, 5))     // its first pieces lie over the stage
        let home = arc(SIMD3(1, 1, 1), SIMD3(9, 1, 9))
        let tick = LineSeg(a: SIMD3(2, 0, 2), b: SIMD3(2, 1, 2), color: .one)   // a piece on its own
        XCTAssertTrue(out.dropLast().allSatisfy(\.joinsNext) && !out.last!.joinsNext)
        XCTAssertGreaterThan(out.filter { stage[0].contains($0.a, slack: 1) && stage[0].contains($0.b, slack: 1) }.count, 0,
                             "piece by piece, the near half would have stayed")
        let kept = EdgePass.clipped(out + home + [tick], to: stage, slack: 1)
        XCTAssertEqual(kept.count, home.count + 1, "the link out goes whole; the one at home and the lone piece stay")
        XCTAssertEqual(EdgePass.clipped(home + out, to: stage, slack: 1).count, home.count, "order doesn't matter")
    }

    func testACopyThatMovesOrDimsAPieceKeepsItJoined() {
        let line = arc(SIMD3(0, 0, 0), SIMD3(4, 0, 0))
        let foot = PlateFootprint(minX: -1, maxX: 5, minZ: -1, maxZ: 1)
        XCTAssertEqual(line.map { PlateRide.segment($0, in: foot, by: translationMatrix(SIMD3(3, 0, 0))).joinsNext }, line.map(\.joinsNext))
        let dense = Array(repeating: line, count: 300).flatMap { $0 }   // past the density budget: every piece is dimmed
        XCTAssertEqual(LinkDensity.attenuate(dense).map(\.joinsNext), dense.map(\.joinsNext))
    }

    /// On a real board: dissect one island and no piece of a link across to the other survives the clip.
    func testOnABoardNoPieceOfACrossingLinkSurvives() throws {
        let files = (0..<20).map { FileEntry(path: ($0 < 10 ? "a/" : "b/") + "f\($0).swift", loc: 60, bytes: 2000) }
        let baseOf = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.path.hasPrefix("a/") ? "base:a" : "base:b") })
        let apart = Dictionary(uniqueKeysWithValues: files.filter { $0.path.hasPrefix("b/") }.map { ($0.path, SIMD2<Float>(60, 0)) })
        let edges = (0..<10).flatMap { i in [CallEdge(fromID: "a/f\(i).swift#run", toID: "b/f\(i + 10).swift#go"),
                                           CallEdge(fromID: "a/f\(i).swift#run", toID: "a/f\((i + 1) % 10).swift#go")] }
        let board = BoardScene.build(BoardBuildRequest(
            repo: RepoModel(root: "/virtual-whole-line", files: files), functionsByFile: [:], importsByFile: [:],
            callEdges: edges, externalRefs: [], legend: .default, offsets: apart, visibleTiers: [.surface],
            paradigmHue: false, platesActive: true, baseOf: baseOf, collapsedBases: [], mode: .file))
        let all = board.segmentsByKind.values.flatMap { $0 }
        var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for (i, p) in board.picks.enumerated() where i < board.pickIsland.count && board.pickIsland[i] == "base:a" {
            lo = simd_min(lo, SIMD2(p.mn.x, p.mn.z)); hi = simd_max(hi, SIMD2(p.mx.x, p.mx.z))
        }
        let stage = GroundRect(min: lo, max: hi)
        // The lines of the board, as runs of joined pieces.
        var lines: [[LineSeg]] = [], run: [LineSeg] = []
        for s in all { run.append(s); if !s.joinsNext { lines.append(run); run = [] } }
        let crossing = lines.filter { $0.contains { !stage.contains($0.a, slack: 1) || !stage.contains($0.b, slack: 1) } }
        XCTAssertGreaterThan(crossing.count, 0, "links run across to the other island")
        XCTAssertTrue(crossing.contains { $0.contains { stage.contains($0.a, slack: 1) && stage.contains($0.b, slack: 1) } },
                      "…and some of their pieces lie over the stage")
        let kept = EdgePass.clipped(all, to: [stage], slack: 1)
        let keptPoints = Set(kept.map { "\($0.a)\($0.b)" })
        for line in crossing {
            XCTAssertFalse(line.contains { keptPoints.contains("\($0.a)\($0.b)") }, "no piece of a crossing link is left over the stage")
        }
        XCTAssertGreaterThan(kept.count, 0, "the links at home stay")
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
        p.setStage("base:a", box: GroundRect(min: SIMD2(-1, -1), max: SIMD2(10, 4)))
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
        p.setStage("base:none", box: GroundRect(min: SIMD2(500, 500), max: SIMD2(510, 510)))
        p.setWanderers(6, now: 0)
        XCTAssertEqual(p.walkerCountForTest, 0)
    }
}
