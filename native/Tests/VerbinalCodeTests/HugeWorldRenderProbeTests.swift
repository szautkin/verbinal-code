// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import Metal
import simd
@testable import VerbinalCode

/// What does drawing EVERY file of a huge checkout cost, and where? Point `VERBINAL_SCALE_REPO` at it:
///
///   VERBINAL_SCALE_REPO=/path/to/chromium swift test -c release --filter HugeWorldRenderProbeTests
///
/// Separates the three budgets a game engine keeps apart: the CPU scene build (off the main thread), the hand-over
/// to the renderer (on the main thread), and the GPU frame (whole world in view, and one district close up).
final class HugeWorldRenderProbeTests: XCTestCase {

    @MainActor
    func testDetailedWorldBudgets() throws {
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_SCALE_REPO"],
              FileManager.default.fileExists(atPath: root) else {
            throw XCTSkip("set VERBINAL_SCALE_REPO=<repo path> to run the huge-world probe")
        }
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let cap = Int(ProcessInfo.processInfo.environment["VERBINAL_SCALE_CAP"] ?? "") ?? 10_000_000

        var t = CFAbsoluteTimeGetCurrent()
        func lap(_ what: String) {
            let now = CFAbsoluteTimeGetCurrent()
            print(String(format: "[world] %-34@ %8.0f ms", what as NSString, (now - t) * 1000))
            t = now
        }
        guard let repo = RepoLoader.loadOutcome(root: root, maxFiles: cap)?.model else { XCTFail("no repo"); return }
        lap("load \(repo.files.count) files")
        let part = BaseClustering.structural(files: repo.files.map { (path: $0.path, weight: $0.loc) })
        lap("structural partition (\(part.bases.count) islands)")
        let tree = GlobalTreemap(repo: repo)
        lap("global treemap")
        let offsets = BoardLayout.baseFileOffsets(repo: repo, baseByFile: part.baseByFile, centers: tree.centers) ?? [:]
        lap("island offsets")

        let board = BoardScene.build(BoardBuildRequest(
            repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
            legend: .default, offsets: offsets, visibleTiers: [.surface], paradigmHue: false,
            platesActive: true, baseOf: part.baseByFile, collapsedBases: [], mode: .file, globalTreemap: tree))
        lap("BoardScene.build (detailed)")
        let byClass = board.instancesByClass.mapValues(\.count).filter { $0.value > 0 }
        let total = byClass.values.reduce(0, +)
        print("[world] instances \(total) picks \(board.picks.count) by class \(byClass.sorted { $0.value > $1.value }.prefix(6))")

        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        lap("renderer init")
        renderer.setScene(board, animate: false)
        lap("setScene(board) — prepare + adopt on one thread")
        let prepared = PreparedScene.make(board, device: device)
        lap("PreparedScene.make (the build queue's part)")
        renderer.setScene(prepared, animate: false, morph: true)
        lap("setScene(prepared, morph) — the main actor's part")

        let w = 1600, h = 1000
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: desc) else { XCTFail("no texture"); return }
        let size = CGSize(width: w, height: h)

        func gpu(_ label: String, aux: Bool = true, shadow: Bool = true) {
            renderer.renderFrameForTest(into: tex, size: size, renderAux: aux, renderShadow: shadow)   // warm
            var ms: [Double] = []
            for _ in 0..<5 { ms.append(renderer.renderFrameForTest(into: tex, size: size, renderAux: aux, renderShadow: shadow)) }
            ms.sort()
            let n = renderer.cullCounts()
            print(String(format: "[world] GPU %-40@ median %6.1f ms  (min %.1f, max %.1f)  drawn near %d far %d mirror %d light %d+%d",
                         label as NSString, ms[2], ms[0], ms[4], n[.near] ?? 0, n[.far] ?? 0, n[.mirror] ?? 0, n[.lightNear] ?? 0, n[.lightFar] ?? 0))
        }
        // Whole world in view.
        let all = board.plateBounds.values.reduce(into: (mn: SIMD2<Float>(repeating: .greatestFiniteMagnitude),
                                                         mx: SIMD2<Float>(repeating: -.greatestFiniteMagnitude))) {
            $0.mn = simd_min($0.mn, SIMD2($1.x, $1.z)); $0.mx = simd_max($0.mx, SIMD2($1.x + $1.w, $1.z + $1.d))
        }
        let c = (all.mn + all.mx) * 0.5
        let pose = camera.fitPose(boxMin: SIMD3(all.mn.x, 0, all.mn.y), boxMax: SIMD3(all.mx.x, 6, all.mx.y),
                                  around: SIMD3(c.x, 0, c.y), aspect: Float(w) / Float(h), floor: 10)
        camera.target = pose.target; camera.distance = pose.distance; camera.targetDistance = pose.distance
        camera.sceneRadius = simd_length(all.mx - all.mn) * 0.5
        print(String(format: "[world] world %.0f × %.0f, camera distance %.0f", all.mx.x - all.mn.x, all.mx.y - all.mn.y, pose.distance))
        gpu("whole world, every pass")
        gpu("whole world, main pass only", aux: false, shadow: false)
        if ProcessInfo.processInfo.environment["VERBINAL_PROBE_SMALL"] != nil {
            let sd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: 400, height: 250, mipmapped: false)
            sd.usage = [.renderTarget, .shaderRead]; sd.storageMode = .private
            if let small = device.makeTexture(descriptor: sd) {
                var ms: [Double] = []
                for _ in 0..<6 { ms.append(renderer.renderFrameForTest(into: small, size: CGSize(width: 400, height: 250), renderAux: false, renderShadow: false)) }
                print(String(format: "[world] GPU whole world, main only at 400×250: %.1f ms", ms.sorted()[3]))
                renderer.renderFrameForTest(into: tex, size: size)   // restore the full-size targets
            }
            // Fixed cost: the same frame with no buildings at all (sky, post, MSAA resolve).
            renderer.gpuCulling = true
            renderer.cullMinPx = .greatestFiniteMagnitude
            gpu("whole world, NOTHING drawn (fixed cost)", aux: false, shadow: false)
            renderer.cullMinPx = 0.3
        }
        // One district close up (the biggest island).
        if let big = board.plateBounds.max(by: { $0.value.w * $0.value.d < $1.value.w * $1.value.d }) {
            let r = big.value
            let p = camera.fitPose(boxMin: SIMD3(r.x, 0, r.z), boxMax: SIMD3(r.x + r.w * 0.2, 6, r.z + r.d * 0.2),
                                   around: SIMD3(r.x + r.w * 0.1, 0, r.z + r.d * 0.1), aspect: Float(w) / Float(h), floor: 10)
            camera.target = p.target; camera.distance = p.distance; camera.targetDistance = p.distance
            gpu("close up in \(big.key), every pass")
            gpu("close up, main pass only", aux: false, shadow: false)
        }
    }

    /// Look study (VERBINAL_PROBE_OUT=<dir>): Chromium's real board, rendered offscreen at the overview and over
    /// third_party, at several speck scales — PNGs to compare by eye.
    @MainActor
    func testOverviewLook() throws {
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_SCALE_REPO"],
              let out = ProcessInfo.processInfo.environment["VERBINAL_PROBE_OUT"] else {
            throw XCTSkip("set VERBINAL_SCALE_REPO and VERBINAL_PROBE_OUT")
        }
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        guard let repo = RepoLoader.loadOutcome(root: root, maxFiles: 10_000_000)?.model else { XCTFail("no repo"); return }
        let part = BaseClustering.structural(files: repo.files.map { (path: $0.path, weight: $0.loc) })
        let tree = GlobalTreemap(repo: repo)
        let offsets = BoardLayout.baseFileOffsets(repo: repo, baseByFile: part.baseByFile, centers: tree.centers) ?? [:]
        let board = BoardScene.build(BoardBuildRequest(
            repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
            legend: .default, offsets: offsets, visibleTiers: [.surface], paradigmHue: false,
            platesActive: true, baseOf: part.baseByFile, collapsedBases: [], mode: .file, globalTreemap: tree))
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        renderer.peopleEnabled = false
        renderer.setScene(board, animate: false)
        camera.azimuth = 0.7; camera.elevation = 0.5
        func frame(_ mn: SIMD3<Float>, _ mx: SIMD3<Float>) {
            let p = camera.fitPose(boxMin: mn, boxMax: mx, around: (mn + mx) * 0.5, aspect: 1.6, margin: 0.85, floor: 6)
            camera.target = p.target; camera.distance = p.distance; camera.targetDistance = p.distance
        }
        let all = board.plateBounds.values.reduce(into: (SIMD2<Float>(repeating: 1e9), SIMD2<Float>(repeating: -1e9))) {
            $0.0 = simd_min($0.0, SIMD2($1.x, $1.z)); $0.1 = simd_max($0.1, SIMD2($1.x + $1.w, $1.z + $1.d))
        }
        let tp = board.plateBounds["base:third_party"] ?? Rect(x: 0, z: 0, w: 10, d: 10)
        let shots: [(String, () -> Void)] = [
            ("world", { frame(SIMD3(all.0.x, 0, all.0.y), SIMD3(all.1.x, 1, all.1.y)) }),
            ("third_party", { frame(SIMD3(tp.x, 0, tp.z), SIMD3(tp.x + tp.w, 1, tp.z + tp.d)) }),
            ("closer", { frame(SIMD3(tp.x + tp.w * 0.3, 0, tp.z + tp.d * 0.3), SIMD3(tp.x + tp.w * 0.6, 1, tp.z + tp.d * 0.6)) }),
        ]
        for (name, pose) in shots {
            pose()
            for scale in [Float(1.0), 1.6, 2.2] {
                renderer.speckScale = scale
                if let png = renderer.snapshotPNG(width: 1600, height: 1000) {
                    try png.write(to: URL(fileURLWithPath: out + "/look-\(name)-s\(scale).png"))
                }
            }
        }
    }

    /// Dissect's offload (VERBINAL_SCALE_REPO): the biggest island as the stage, at its framing and close up from four
    /// sides (the rest of the world behind it). Each pose is drawn with the world on (the old grey costs the same) and
    /// with it off the stage, interleaved, so whatever else loads the GPU loads both alike.
    @MainActor
    func testDissectedStageBudgets() throws {
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_SCALE_REPO"],
              FileManager.default.fileExists(atPath: root) else {
            throw XCTSkip("set VERBINAL_SCALE_REPO=<repo path> to run the huge-world probe")
        }
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        guard let repo = RepoLoader.loadOutcome(root: root, maxFiles: 10_000_000)?.model else { XCTFail("no repo"); return }
        let part = BaseClustering.structural(files: repo.files.map { (path: $0.path, weight: $0.loc) })
        let tree = GlobalTreemap(repo: repo)
        let offsets = BoardLayout.baseFileOffsets(repo: repo, baseByFile: part.baseByFile, centers: tree.centers) ?? [:]
        let board = BoardScene.build(BoardBuildRequest(
            repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
            legend: .default, offsets: offsets, visibleTiers: [.surface], paradigmHue: false,
            platesActive: true, baseOf: part.baseByFile, collapsedBases: [], mode: .file, globalTreemap: tree))
        // The biggest island (Chromium's third_party: the stage is most of the cost), and a mid-size one with the big
        // ones in view behind it — the case the offload is for.
        let ranked = board.plateBounds.filter { $0.key.hasPrefix("base:") }.sorted { $0.value.w * $0.value.d > $1.value.w * $1.value.d }
        guard !ranked.isEmpty else { XCTFail("no island"); return }
        let stages = [ranked[0], ranked[min(8, ranked.count - 1)]]
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        renderer.peopleEnabled = false
        renderer.spotlightCuts = true
        renderer.setScene(board, animate: false)
        let w = 1600, h = 1000
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: desc) else { XCTFail("no texture"); return }
        let size = CGSize(width: w, height: h)
        func frames(_ stage: String?) -> (ms: [Double], drawn: Int) {
            renderer.setIsolation(stage)
            renderer.renderFrameForTest(into: tex, size: size)   // warm (and the fold cut)
            let ms = (0..<5).map { _ in renderer.renderFrameForTest(into: tex, size: size) }
            let n = renderer.cullCounts()
            return (ms, (n[.near] ?? 0) + (n[.far] ?? 0) + (n[.speck] ?? 0))
        }
        func fit(_ mn: SIMD2<Float>, _ mx: SIMD2<Float>, azimuth: Float, elevation: Float) {
            camera.azimuth = azimuth; camera.elevation = elevation
            let p = camera.fitPose(boxMin: SIMD3(mn.x, 0, mn.y), boxMax: SIMD3(mx.x, 6, mx.y), around: SIMD3((mn.x + mx.x) / 2, 0, (mn.y + mx.y) / 2),
                                   aspect: Float(w) / Float(h), floor: 10)
            camera.target = p.target; camera.distance = p.distance; camera.targetDistance = p.distance
        }
        print("[stage] \(renderer.pickBoxes().count) picks on the board")
        for big in stages {
        let r = big.value
        let island = (SIMD2(r.x, r.z), SIMD2(r.x + r.w, r.z + r.d))
        let corner = (SIMD2(r.x + r.w * 0.4, r.z + r.d * 0.4), SIMD2(r.x + r.w * 0.6, r.z + r.d * 0.6))
        var poses: [(String, () -> Void)] = [("\(big.key) framed", { fit(island.0, island.1, azimuth: 0.7, elevation: 0.6) })]
        for k in 0..<4 {
            let az = Float(k) * .pi / 2 + 0.3
            poses.append(("framed low, azimuth \(String(format: "%.1f", az))", { fit(island.0, island.1, azimuth: az, elevation: 0.3) }))
            poses.append(("close-up, azimuth \(String(format: "%.1f", az))", { fit(corner.0, corner.1, azimuth: az, elevation: 0.35) }))
        }
        for (label, pose) in poses {
            pose()
            var world: [Double] = [], staged: [Double] = []
            var drawnWorld = 0, drawnStaged = 0
            for _ in 0..<2 {   // A B A B
                let a = frames(nil); world += a.ms; drawnWorld = a.drawn
                let b = frames(big.key); staged += b.ms; drawnStaged = b.drawn
            }
            world.sort(); staged.sort()
            print(String(format: "[stage] %-32@ world drawn %7d  GPU median %5.1f ms  |  off stage drawn %7d  GPU median %5.1f ms",
                         label as NSString, drawnWorld, world[world.count / 2], drawnStaged, staged[staged.count / 2]))
            XCTAssertLessThanOrEqual(drawnStaged, drawnWorld)
        }
        }
        renderer.setIsolation(nil)
    }
}
