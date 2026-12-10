// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import TestSupport
import Metal
import simd
@testable import VerbinalCode

/// Dissect (plan Phase 4): an island becomes the stage — the rest recedes, it opens in place, it can be taken apart into
/// its districts (Explode, off until asked) — and Esc puts it back together, then leaves it.
final class DissectLayoutTests: XCTestCase {
    func testAnIslandsDistrictsAreTheFoldersBelowWhatItsFilesShare() {
        let d = DissectLayout.districts(of: ["src/app/a/x.ts", "src/app/a/y.ts", "src/app/b/z.ts", "src/app/top.ts"])
        XCTAssertEqual(d["src/app/a/x.ts"], "src/app/a")
        XCTAssertEqual(d["src/app/b/z.ts"], "src/app/b")
        XCTAssertEqual(d["src/app/top.ts"], "src/app/·files", "files right in the shared folder are a piece of their own")
        // One folder holding everything is descended into.
        let deep = DissectLayout.districts(of: ["r/only/p/a.c", "r/only/q/b.c"])
        XCTAssertEqual(Set(deep.values), ["r/only/p", "r/only/q"])
        // …and one holding nearly all of it (≥ 90%) is too, its small neighbour kept beside its folders.
        var near = (0..<30).map { "Sources/Main/\(["App", "Render", "Shell"][$0 % 3])/f\($0).swift" }
        near.append("Sources/TestSupport/t.swift")
        XCTAssertEqual(Set(DissectLayout.districts(of: near).values),
                       ["Sources/Main/App", "Sources/Main/Render", "Sources/Main/Shell", "Sources/TestSupport"])
        // A hub at 80% stays whole.
        let hub = (0..<8).map { "tp/blink/x\($0).cc" } + ["tp/skia/a.cc", "tp/v8/b.cc"]
        XCTAssertEqual(Set(DissectLayout.districts(of: hub).values), ["tp/blink", "tp/skia", "tp/v8"])
    }

    func testPastTheCapTheSmallestDistrictsTravelTogether() {
        var paths: [String] = []
        for k in 0..<30 { for i in 0...k { paths.append("tp/d\(k)/f\(i).cc") } }   // d29 biggest … d0 smallest
        let d = DissectLayout.districts(of: paths)
        XCTAssertEqual(Set(d.values).count, DissectLayout.maxPieces)
        XCTAssertEqual(d["tp/d0/f0.cc"], "tp/·rest")
        XCTAssertEqual(d["tp/d29/f0.cc"], "tp/d29")
        XCTAssertEqual(DissectLayout.name(ofPiece: "tp/·rest", folders: 11), "11 small folders")
        XCTAssertEqual(DissectLayout.name(ofPiece: "tp/d29", folders: 0), "d29")
    }

    func testTheBiggestDistrictStaysInTheMiddleAndTheOthersRingItWithoutTouching() {
        let pieces: [(key: String, radius: Float, files: Int, angle: Float?)] =
            [("blink", 20, 800, 0.3), ("skia", 5, 60, 0.1), ("v8", 6, 80, 2.0), ("angle", 4, 40, -2.0), ("misc", 3, 20, nil)]
        let at = DissectLayout.arrange(pieces, center: SIMD2(100, 50), gap: 2)
        XCTAssertEqual(at["blink"], SIMD2(100, 50), "most of the island: it stays where the island was")
        for a in pieces { for b in pieces where a.key < b.key {
            let d = simd_length(at[a.key]! - at[b.key]!)
            XCTAssertGreaterThanOrEqual(d + 0.001, a.radius + b.radius, "\(a.key) and \(b.key) don't overlap")
        } }
    }

    /// A small island packs its files by size, not by folder — exploded, each district must still be ONE piece.
    func testAnExplodedIslandSetsEachDistrictOutAsOnePiece() throws {
        var files: [FileEntry] = []
        for dir in ["render", "scene", "app", "mcp"] {
            for i in 0..<12 { files.append(FileEntry(path: "src/\(dir)/f\(i).swift", loc: 40 + i * 13, bytes: 4000)) }
        }
        files += (0..<10).map { FileEntry(path: "other/o\($0).swift", loc: 80, bytes: 3000) }
        let repo = RepoModel(root: "/virtual-dissect", files: files)
        let baseOf = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.path.hasPrefix("src/") ? "base:src" : "base:other") })
        func build(explode: String?) -> BuiltBoard {
            var r = BoardBuildRequest(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
                                      legend: .default, offsets: [:], visibleTiers: [.surface], paradigmHue: false,
                                      platesActive: true, baseOf: baseOf, collapsedBases: [], mode: .file)
            r.explodeIsland = explode
            return BoardScene.build(r)
        }
        let whole = build(explode: nil), apart = build(explode: "base:src")
        XCTAssertTrue(whole.pieces.isEmpty)
        XCTAssertEqual(Set(apart.pieces.map(\.key)), ["src/render", "src/scene", "src/app", "src/mcp"])
        XCTAssertEqual(apart.pieces.first?.name, "app")
        // Every file of a piece lies on that piece's plate, and above the island's plate (it floats).
        for p in apart.pieces {
            let mine = apart.fileFaces.filter { $0.key.hasPrefix(p.key + "/") }
            XCTAssertEqual(mine.count, 12)
            for (_, f) in mine {
                XCTAssertLessThanOrEqual(simd_length(SIMD2(f.center.x, f.center.z) - p.center), p.radius + 0.01, "\(p.key)'s file on its plate")
            }
        }
        // The other island stays put; the exploded one's footprint takes in its pieces.
        for (path, f) in whole.fileFaces where path.hasPrefix("other/") {
            XCTAssertEqual(apart.fileFaces[path]?.center, f.center, "an island that isn't dissected doesn't move")
        }
        let box = try XCTUnwrap(apart.explodedBounds["base:src"])
        for p in apart.pieces {
            XCTAssertGreaterThanOrEqual(p.center.x - p.radius, box.x - 0.01)
            XCTAssertLessThanOrEqual(p.center.x + p.radius, box.x + box.w + 0.01)
        }
        // Each piece is a pickable plate — its district's — and the island's own slab is gone (the pieces are the island).
        let slab = { (b: BuiltBoard) in b.picks.filter { if case .base("base:src") = $0.target { return $0.backdrop } else { return false } } }
        XCTAssertEqual(slab(apart).count, 0)
        XCTAssertEqual(slab(whole).count, 1)
        XCTAssertEqual(apart.picks.filter { if case .district = $0.target { return $0.count == 1 } else { return false } }.count, apart.pieces.count)
        let names = BoardLabels.pieceAnchors(apart.pieces).map(\.text)
        XCTAssertEqual(Set(names), ["render", "scene", "app", "mcp"])
    }
}

@MainActor
final class DissectFlowTests: XCTestCase {
    private func model() -> (AppModel, String, String) {
        let m = AppModel(defaults: ephemeralDefaults("dissect-flow"))
        let paths = (0..<60).map { "d\($0 % 3)/sub\($0 % 5)/f\($0).swift" }
        m.setRepo(RepoModel(root: "/virtual-dissect-flow", files: paths.map { FileEntry(path: $0, loc: 50, bytes: 2000) }), watch: false)
        m.setBasesMode(true)
        return (m, m.basePartition.bases[0].id, m.basePartition.bases[1].id)
    }

    func testDissectMakesTheIslandTheStageAndEscPutsItBackThenLeaves() {
        let (m, id, _) = model()
        m.dissectIsland(id)
        XCTAssertEqual(m.dissectedIsland, id)
        XCTAssertFalse(m.explodeDissection, "explode is off until asked (D2)")
        XCTAssertEqual(m.focusCrumbs.map(\.kind), [.world, .island, .dissected])
        m.escapePressed()
        XCTAssertNil(m.dissectedIsland, "Esc puts it back together…")
        XCTAssertEqual(m.focusPath.map(\.island), [id], "…and it is still focused")
        m.escapePressed()
        XCTAssertTrue(m.focusPath.isEmpty, "the next Esc is back at the world")
    }

    func testReturnDissectsTheFocusedIslandAndExplodeIsOneClickAway() {
        let (m, id, _) = model()
        XCTAssertFalse(m.stepIn(), "nothing focused: Return is free")
        m.focusIsland(id)
        XCTAssertTrue(m.stepIn())
        XCTAssertEqual(m.dissectedIsland, id)
        XCTAssertFalse(m.stepIn(), "already dissected")
        m.setExplodeDissection(true)
        XCTAssertEqual(m.explodedIslandForBuild, id)
        m.goToCrumb(0)
        XCTAssertTrue(m.focusPath.isEmpty, "the World crumb goes all the way out")
        XCTAssertFalse(m.explodeDissection, "and the pieces went back")
        XCTAssertNil(m.explodedIslandForBuild)
    }

    func testDissectOpensACollapsedIslandAndPuttingItBackClosesIt() {
        let (m, id, _) = model()
        m.setBaseCollapsed(id, true)
        XCTAssertTrue(m.collapsedBasesForBuild.contains(id))
        m.dissectIsland(id)
        XCTAssertFalse(m.collapsedBasesForBuild.contains(id), "the detail goes where you look")
        m.stepOut()
        XCTAssertTrue(m.collapsedBasesForBuild.contains(id), "as it was")
    }

    func testDissectingAnotherIslandMovesTheStage() {
        let (m, a, b) = model()
        m.dissectIsland(a, explode: true)
        m.dissectIsland(b)
        XCTAssertEqual(m.dissectedIsland, b)
        XCTAssertEqual(m.focusPath.count, 1)
    }

    func testTheAssistantsVerbs() throws {
        let (m, id, _) = model()
        let a = AppActions(model: m)
        let said = a.dissectIsland(id, explode: true)
        XCTAssertTrue(said.hasPrefix("dissected"), said)
        XCTAssertTrue(said.contains("districts apart"), said)
        let view = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(a.currentView().utf8)) as? [String: Any])
        let focus = try XCTUnwrap((view["focus"] as? [[String: Any]])?.first)
        XCTAssertEqual(focus["dissected"] as? Bool, true)
        XCTAssertEqual(focus["exploded"] as? Bool, true)
        XCTAssertTrue(a.dissectIsland(id, explode: false).contains("is dissected"))
        XCTAssertFalse(m.explodeDissection)
        XCTAssertTrue(a.stepOut().hasPrefix("put "))
        XCTAssertTrue(a.dissectIsland("base:nowhere", explode: nil).contains("unknown"))
    }
}

/// The renderer's half: the stage keeps its colour, the rest is marked to recede, and its links stay within the stage.
@MainActor
final class DissectRenderTests: XCTestCase {
    func testIsolationMarksEverythingOffTheStage() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let renderer = try Renderer(context: ctx, camera: Camera())
        let files = (0..<20).map { FileEntry(path: ($0 < 10 ? "a/" : "b/") + "f\($0).swift", loc: 60, bytes: 2000) }
        let baseOf = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.path.hasPrefix("a/") ? "base:a" : "base:b") })
        let apart = Dictionary(uniqueKeysWithValues: files.filter { $0.path.hasPrefix("b/") }.map { ($0.path, SIMD2<Float>(300, 0)) })
        let r = BoardBuildRequest(repo: RepoModel(root: "/virtual-iso", files: files), functionsByFile: [:], importsByFile: [:],
                                  callEdges: [], externalRefs: [], legend: .default, offsets: apart, visibleTiers: [.surface],
                                  paradigmHue: false, platesActive: true, baseOf: baseOf, collapsedBases: [], mode: .file)
        renderer.setScene(BoardScene.build(r))
        let a = try XCTUnwrap(renderer.islandExtent("base:a")), b = try XCTUnwrap(renderer.islandExtent("base:b"))
        XCTAssertTrue(a.max.x < b.min.x || b.max.x < a.min.x || a.max.z < b.min.z || b.max.z < a.min.z, "two islands, apart")
        renderer.setIsolation("base:a")
        XCTAssertEqual(renderer.isolated, "base:a")
        let inside = LineSeg(a: (a.min + a.max) / 2, b: a.min, color: .one)
        let across = LineSeg(a: (a.min + a.max) / 2, b: (b.min + b.max) / 2, color: .one)
        XCTAssertEqual(BoardViewport.links([inside, across], within: a).count, 1, "the link out to the receding world goes")
        renderer.setIsolation(nil)
        XCTAssertNil(renderer.isolated)
    }
}

/// Art review: an island dissected and exploded, the other receding — eyeball /tmp/verbinal-dissect-*.png.
@MainActor
final class DissectSnapshotTests: XCTestCase {
    func testDissectedAndExplodedOffscreen() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        let baseplate = try BaseplatePass(device: device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        baseplate.shadowMap = renderer.targets.shadowMap
        renderer.setOverlays([baseplate])
        var files: [FileEntry] = []
        for (k, dir) in ["render", "scene", "app", "mcp", "shell", "core"].enumerated() {
            for i in 0..<(10 + k * 6) {
                let sub = dir == "render" ? ["passes/", "geometry/", "shaders/", ""][i % 4] : ""
                files.append(FileEntry(path: "src/\(dir)/\(sub)f\(i).swift", loc: 30 + (i * 37 + k * 11) % 400, bytes: 4000))
            }
        }
        files += (0..<40).map { FileEntry(path: "other/o\($0).swift", loc: 50 + ($0 * 23) % 300, bytes: 3000) }
        let baseOf = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.path.hasPrefix("src/") ? "base:src" : "base:other") })
        let away = Dictionary(uniqueKeysWithValues: files.filter { $0.path.hasPrefix("other/") }.map { ($0.path, SIMD2<Float>(-70, -30)) })
        let w = 1000, h = 700
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.spotlightCuts = true
        for (name, explode, chain) in [("whole", false, [String]()), ("apart", true, []), ("district", true, ["src/render"])] {
            var r = BoardBuildRequest(repo: RepoModel(root: "/virtual-dissect-art", files: files), functionsByFile: [:], importsByFile: [:],
                                      callEdges: [], externalRefs: [], legend: .default, offsets: away, visibleTiers: [.surface],
                                      paradigmHue: false, platesActive: true, baseOf: baseOf, collapsedBases: [], mode: .file)
            r.explodeIsland = explode ? "base:src" : nil
            r.explodeChain = chain
            let board = BoardScene.build(r)
            renderer.setScene(board)
            renderer.setIsolation("base:src", district: chain.last)
            let box = try XCTUnwrap(board.explodedBounds["base:src"] ?? board.plateBounds["base:src"])
            let c = SIMD3<Float>(box.centerX, 0, box.centerZ)
            camera.elevation = 0.75; camera.azimuth = 0.6
            let pose = camera.fitPose(boxMin: SIMD3(box.x, -0.5, box.z), boxMax: SIMD3(box.x + box.w, 6, box.z + box.d), around: c,
                                      aspect: Float(w) / Float(h), floor: 10)
            camera.target = pose.target; camera.distance = pose.distance * 1.35
            for _ in 0..<3 { renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h), peopleNow: 0) }
            if let png = ImageExport.pngData(from: tex) { try png.write(to: URL(fileURLWithPath: "/tmp/verbinal-dissect-\(name).png")) }
        }
    }
}

/// The simplified world (Optimized: islands as slabs and folder shapes) never shows one island in detail among
/// simplified ones: going into an island — opening it, opening one of its shapes — makes it the stage, the rest of
/// the world gone (the user, 2026-12-09: "the whole idea was to remove simplified ones, offload the system, focus on
/// the selected one").
@MainActor
final class DetailOnlyOnTheStageTests: XCTestCase {
    private func simplified() -> (AppModel, String) {
        let m = AppModel(defaults: ephemeralDefaults("detail-on-stage"))
        let paths = (0..<(AppModel.clusterAboveFiles + 400)).map { "d\($0 % 4)/sub\($0 % 7)/f\($0).swift" }
        m.setRepo(RepoModel(root: "/virtual-detail-on-stage", files: paths.map { FileEntry(path: $0, loc: 30, bytes: 900) }), watch: false)
        m.setBasesMode(true)
        m.renderDetail = .optimized
        return (m, m.basePartition.bases[0].id)
    }

    func testOpeningAShapeInTheSimplifiedWorldMakesItsIslandTheStage() throws {
        let (m, id) = simplified()
        XCTAssertTrue(m.worldIsSimplified)
        m.ungroupCluster(path: "d0/sub0", island: id)
        XCTAssertEqual(m.dissectedIsland, id, "into the island: it is the stage")
        XCTAssertTrue(m.ungroupedClusters.isEmpty, "not one shape opened in place among simplified islands")
    }

    func testOpeningAnIslandInTheSimplifiedWorldMakesItTheStage() {
        let (m, id) = simplified()
        m.setBaseCollapsed(id, false)
        XCTAssertEqual(m.dissectedIsland, id)
        m.stepOut(); m.stepOut()
        XCTAssertNil(m.dissectedIsland, "stepping out: the simplified world again")
    }

    func testTheDetailedWorldKeepsItsOwnOpenAndClose() {
        let (m, id) = simplified()
        m.renderDetail = .detailed
        XCTAssertFalse(m.worldIsSimplified)
        m.setBaseCollapsed(id, true); m.setBaseCollapsed(id, false)
        XCTAssertNil(m.dissectedIsland, "every island is detailed already: opening one is not going into it")
    }

    func testTheWorldIsNotReStreamedWhileAnIslandIsTheStage() {
        let (m, id) = simplified()
        _ = m.dissectIsland(id)
        let before = m.sceneVersion
        m.updateStreamingWindow(focusXZ: SIMD2(500, 500), cameraDistance: 30)
        XCTAssertEqual(m.sceneVersion, before, "panning round the stage rebuilds nothing off it")
    }
}

/// Heavy analysis first, then the drawing (the user, 2026-12-09: "do not render at the same time, show loading state,
/// analysis state and when its ready render"): dissecting an island nobody has read reads it with its progress on
/// screen, and opens the stage only when the read is done.
@MainActor
final class ReadThenStageTests: XCTestCase {
    private func federation() -> (AppModel, String) {
        let m = AppModel(defaults: ephemeralDefaults("read-then-stage-\(UUID().uuidString)"), autoLoadOnInit: false, liveWatcher: false)
        let n = AppModel.aggregateAboveFiles + 400
        m.setRepo(RepoModel(root: "/virtual-read-then-stage", files: (0..<n).map { FileEntry(path: "area\($0 % 6)/s\($0 % 9)/f\($0).py", loc: 20, bytes: 400) }),
                  watch: false)
        m.setBasesMode(true)
        return (m, m.basePartition.bases.first { $0.id.contains("area1") }?.id ?? m.basePartition.bases[0].id)
    }

    func testAnUnreadIslandIsReadFirstThenOpensAsTheStage() async throws {
        let (m, id) = federation()
        XCTAssertTrue(m.needsReadBeforeStage(id))
        let said = m.dissectIsland(id)
        XCTAssertTrue(said.hasPrefix("reading"), said)
        XCTAssertNil(m.dissectedIsland, "nothing is drawn of it until it is read")
        XCTAssertEqual(m.pendingDissect?.island, id)
        for _ in 0..<400 where m.dissectedIsland == nil { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(m.dissectedIsland, id, "read: the stage opens, once")
        XCTAssertNil(m.pendingDissect)
        XCTAssertNotEqual(m.buildProgress?.phase, .islandRead, "the reading bar is gone when the stage is up")
    }

    /// An open draws once: the board waits for the analysis, and is released when it lands — or by a newer load, so a
    /// superseded analysis can never leave it waiting.
    func testAnOpenDrawsOnceWhenItsAnalysisIsIn() async throws {
        let root = try TempDir.make("verbinal-draw-once-")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: root) }
        for i in 0..<12 { try "func f\(i)() { f\((i + 1) % 12)() }\n".write(toFile: "\(root)/f\(i).swift", atomically: true, encoding: .utf8) }
        let files = (0..<12).compactMap { RepoLoader.statFile(root: root, path: "f\($0).swift") }
        let m = AppModel(defaults: ephemeralDefaults("draw-once-\(UUID().uuidString)"), autoLoadOnInit: false, liveWatcher: false)
        m.setRepo(RepoModel(root: root, files: files), watch: false)
        XCTAssertTrue(m.boardWaitsForAnalysis, "nothing drawn while the analysis runs")
        for _ in 0..<400 where m.boardWaitsForAnalysis { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(m.boardWaitsForAnalysis)
        XCTAssertFalse(m.functionsByFile.isEmpty, "released with the analysis in: the board is drawn once, whole")

        m.setRepo(RepoModel(root: root, files: files), watch: false)
        XCTAssertTrue(m.boardWaitsForAnalysis)
        m.setRepo(RepoModel(root: root, files: Array(files.prefix(3))), watch: false)   // a newer load supersedes it
        for _ in 0..<400 where m.boardWaitsForAnalysis { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(m.boardWaitsForAnalysis, "the newer load's analysis lands; nothing waits forever")
    }

    func testSteppingOutWhileReadingCallsTheDissectOff() async throws {
        let (m, id) = federation()
        _ = m.dissectIsland(id)
        XCTAssertEqual(m.stepOut().hasPrefix("stopped opening"), true)
        for _ in 0..<200 where m.islandsBeingRead.contains(id) { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertNil(m.dissectedIsland, "called off: the read lands, nothing opens")
    }
}

/// What reads only which island each file stands on is kept across an island's read (an analysis bump), and is never
/// kept across a different file list (the brutal pass, 2026-12-09).
@MainActor
final class IslandsKeyTests: XCTestCase {
    private func federation(_ root: String, areas: Int) -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("islands-key-\(UUID().uuidString)"), autoLoadOnInit: false, liveWatcher: false)
        m.renderDetail = .optimized
        let n = AppModel.aggregateAboveFiles + 400
        m.setRepo(RepoModel(root: root, files: (0..<n).map { FileEntry(path: "area\($0 % areas)/s\($0 % 9)/f\($0).py", loc: 20, bytes: 400) }),
                  watch: false)
        m.setBasesMode(true)
        return m
    }

    func testAnIslandsReadKeepsTheIslandsKeyAndANewFileListChangesIt() {
        let m = federation("/virtual-islands-key", areas: 6)
        let before = m.islandsKey, atlas = m.worldAtlasForBuild
        m.functionsByFile["area1/s1/f1.py"] = [FunctionSymbol(name: "f", filePath: "area1/s1/f1.py", startLine: 1, endLine: 2, kind: .pure, isAsync: false, isExported: false)]
        XCTAssertEqual(m.islandsKey, before, "a federation's islands don't read the analysis")
        XCTAssertEqual(m.worldAtlasForBuild, atlas)

        let n = AppModel.aggregateAboveFiles + 400
        m.setRepo(RepoModel(root: "/virtual-islands-key", files: (0..<n).map { FileEntry(path: "zone\($0 % 4)/s\($0 % 9)/f\($0).py", loc: 20, bytes: 400) }),
                  watch: false)
        XCTAssertNotEqual(m.islandsKey, before)
        XCTAssertTrue(m.worldAtlasForBuild.entries.allSatisfy { $0.id.contains("zone") }, "a new file list: a new atlas, never the old one")
    }
}

/// Leaving a stage, every way, leaves nothing open behind (the user, 2026-12-09: a click on the water brought the
/// simplified world back with android_webview still in detail).
@MainActor
final class LeavingTheStageTests: XCTestCase {
    private func onStage() -> (AppModel, String) {
        let m = AppModel(defaults: ephemeralDefaults("leaving-stage-\(UUID().uuidString)"))
        let paths = (0..<(AppModel.clusterAboveFiles + 400)).map { "d\($0 % 4)/sub\($0 % 7)/f\($0).swift" }
        m.setRepo(RepoModel(root: "/virtual-leaving-stage", files: paths.map { FileEntry(path: $0, loc: 30, bytes: 900) }), watch: false)
        m.setBasesMode(true)
        m.renderDetail = .optimized
        let id = m.basePartition.bases[0].id
        _ = m.dissectIsland(id)
        m.ungroupCluster(path: "\(id.dropFirst(5))/sub0", island: id)   // a shape opened in place, on the stage
        return (m, id)
    }

    func testAClickOnTheWaterOnAStageOnlyDeselects() {
        let (m, id) = onStage()
        m.selection = [NodeID.file("d0/sub0/f0.swift")]
        m.selectPicked(nil, additive: false)
        XCTAssertEqual(m.dissectedIsland, id, "a stray click is not a way out")
        XCTAssertTrue(m.selection.isEmpty)
    }

    func testAResetOnAStageKeepsIt() {
        let (m, id) = onStage()
        m.moveMode = true
        m.clearAllInteraction()
        XCTAssertEqual(m.dissectedIsland, id)
        XCTAssertFalse(m.moveMode)
    }

    func testSteppingOutClosesWhatTheStageOpened() {
        let (m, id) = onStage()
        XCTAssertTrue(m.hasUngroupedClusters(inIsland: id))
        _ = m.stepOut()
        XCTAssertNil(m.dissectedIsland)
        XCTAssertFalse(m.hasUngroupedClusters(inIsland: id), "no shape left open in detail among the simplified islands")
    }

    func testLeavingAtOnceClosesWhatTheStageOpened() {
        let (m, id) = onStage()
        m.leaveFocus()
        XCTAssertTrue(m.focusPath.isEmpty)
        XCTAssertFalse(m.hasUngroupedClusters(inIsland: id))
        XCTAssertFalse(m.explodeDissection)
    }

    func testFocusingAnotherIslandTakesTheStageDown() {
        let (m, id) = onStage()
        let other = m.basePartition.bases.first { $0.id != id }!.id
        m.focusIsland(other)
        XCTAssertNil(m.dissectedIsland)
        XCTAssertFalse(m.hasUngroupedClusters(inIsland: id), "the old stage closed behind the new focus")
        XCTAssertEqual(m.focusPath.first?.island, other)
    }
}
