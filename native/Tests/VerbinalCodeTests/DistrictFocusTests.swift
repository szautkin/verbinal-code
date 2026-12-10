// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import simd
import Metal
import TestSupport
@testable import VerbinalCode

/// Districts you can pick, focus and take apart (plan Phase 5): a dissected island's districts are things — a piece's
/// plate or a big island's neighbourhood picks as its district; a click focuses it, a double-click takes it apart into its
/// own folders, and Esc steps back out one level at a time.
final class DistrictBuildTests: XCTestCase {
    private func request(_ files: [FileEntry], island: (String) -> String) -> BoardBuildRequest {
        let baseOf = Dictionary(uniqueKeysWithValues: files.map { ($0.path, island($0.path)) })
        return BoardBuildRequest(repo: RepoModel(root: "/virtual-district", files: files), functionsByFile: [:], importsByFile: [:],
                                 callEdges: [], externalRefs: [], legend: .default, offsets: [:], visibleTiers: [.surface],
                                 paradigmHue: false, platesActive: true, baseOf: baseOf, collapsedBases: [], mode: .file)
    }

    func testABigIslandsNeighbourhoodsArePickableFootprints() throws {
        var files: [FileEntry] = []
        for (k, d) in ["blink", "skia", "v8", "angle"].enumerated() {
            for i in 0..<(300 + 100 * k) { files.append(FileEntry(path: "tp/\(d)/f\(i).cc", loc: 20 + (i * 7) % 200, bytes: 900)) }
        }
        var r = request(files) { _ in "base:tp" }
        r.districtPicks = ("base:tp", "")
        let b = BoardScene.build(r)
        let foot = b.picks.compactMap { e -> (String, PickEntry)? in
            if case .district(_, let p, _) = e.target { return (p, e) } else { return nil }
        }
        XCTAssertEqual(Set(foot.map(\.0)), ["tp/blink", "tp/skia", "tp/v8", "tp/angle"])
        for (p, e) in foot {
            XCTAssertEqual(e.count, 0, "a footprint owns no instances")
            XCTAssertTrue(e.backdrop, "its buildings win")
            for (path, f) in b.fileFaces where path.hasPrefix(p + "/") {
                XCTAssertTrue(f.center.x >= e.mn.x - 0.01 && f.center.x <= e.mx.x + 0.01 && f.center.z >= e.mn.z - 0.01 && f.center.z <= e.mx.z + 0.01,
                              "\(path) inside \(p)'s footprint")
            }
        }
        // A small island packs by size: its folders spread over the whole disc — no footprints to pick.
        var small = request(Array(files.prefix(400))) { _ in "base:tp" }
        small.districtPicks = ("base:tp", "")
        XCTAssertFalse(BoardScene.build(small).picks.contains { if case .district = $0.target { return true } else { return false } })
    }

    func testADistrictTakenApartRingsItsOwnFoldersAndItsSiblingsMakeRoom() {
        var files: [FileEntry] = []
        for sub in ["core", "platform", "modules", "bindings"] { for i in 0..<10 { files.append(FileEntry(path: "src/render/\(sub)/f\(i).swift", loc: 90, bytes: 3000)) } }
        for d in ["scene", "app", "mcp"] { for i in 0..<14 { files.append(FileEntry(path: "src/\(d)/f\(i).swift", loc: 70, bytes: 3000)) } }
        var r = request(files) { _ in "base:src" }
        r.explodeIsland = "base:src"
        r.explodeChain = ["src/render"]
        let b = BoardScene.build(r)
        let keys = Set(b.pieces.map(\.key))
        XCTAssertEqual(keys, ["src/render/core", "src/render/platform", "src/render/modules", "src/render/bindings", "src/scene", "src/app", "src/mcp"],
                       "the dissected district is its folders now, beside its siblings")
        let deep = b.pieces.filter { $0.key.hasPrefix("src/render/") }, shallow = b.pieces.filter { !$0.key.hasPrefix("src/render/") }
        XCTAssertGreaterThan(deep[0].top, shallow[0].top, "taken apart one level deeper, they float one step higher")
        for a in b.pieces { for c in b.pieces where a.key < c.key {
            XCTAssertGreaterThanOrEqual(simd_length(a.center - c.center) + 0.01, a.radius + c.radius, "\(a.key) and \(c.key) don't overlap")
        } }
        XCTAssertTrue(b.picks.contains { if case .district(_, "src/render/core", 10) = $0.target { return $0.count == 1 } else { return false } },
                      "a piece's plate picks as its district")
    }
}

@MainActor
final class DistrictFlowTests: XCTestCase {
    private func model() throws -> (AppModel, String) {
        let m = AppModel(defaults: ephemeralDefaults("district-flow"))
        var paths: [String] = []
        for d in ["render", "scene", "app"] { for sub in ["a", "b"] { for i in 0..<8 { paths.append("src/\(d)/\(sub)/f\(i).swift") } } }
        m.setRepo(RepoModel(root: "/virtual-district-flow", files: paths.map { FileEntry(path: $0, loc: 40 + $0.count, bytes: 2000) }), watch: false)
        m.setBasesMode(true)
        // One island holding all three folders, whatever the automatic partition made of them: a slab over src.
        let made = AppActions(model: m).createSlab("Src", nil, nil, ["src"], nil, nil, nil)
        let island = try XCTUnwrap(made.replacingOccurrences(of: "created slab ", with: "").components(separatedBy: " ").first)
        XCTAssertTrue(island.hasPrefix("slab:"), made)
        XCTAssertEqual(m.districts(island: island, path: nil).map(\.path).sorted(), ["src/app", "src/render", "src/scene"])
        return (m, island)
    }

    func testFocusADistrictThenTakeItApartAndStepBackOutLevelByLevel() throws {
        let (m, island) = try model()
        let d = try XCTUnwrap(m.districts(island: island, path: nil).first?.path)
        m.focusDistrict(island: island, path: d)
        XCTAssertEqual(m.dissectedIsland, island, "focusing a district dissects its island first")
        XCTAssertEqual(m.focusedDistrict, d)
        XCTAssertEqual(m.focusCrumbs.map(\.kind), [.world, .island, .dissected, .district])
        let sum = try XCTUnwrap(m.focusPath.last?.summary)
        XCTAssertGreaterThan(sum.files, 0)
        XCTAssertEqual(sum.landmarks.count, min(3, sum.files))
        XCTAssertTrue(m.selection.isEmpty, "focusing is not selecting")
        XCTAssertEqual(m.districtPicksForBuild?.scope, d, "its own neighbourhoods become pickable")

        m.dissectDistrict(island: island, path: d)
        XCTAssertEqual(m.stageDistrict, d, "dissected, the district is the stage — as an island is")
        XCTAssertTrue(m.explodeDissection, "standing on its own piece: the island's districts are set apart")
        XCTAssertEqual(m.explodeChainForBuild, [], "…but it is whole until Explode")
        XCTAssertEqual(m.districtPicksForBuild?.scope, d)
        XCTAssertEqual(m.focusCrumbs.map(\.kind), [.world, .island, .dissected, .district, .dissected])
        XCTAssertFalse(m.explodeAtStage)

        m.setExplodeAtStage(true)
        XCTAssertEqual(m.explodeChainForBuild, [d], "Explode takes the stage apart: the district, not the island")
        XCTAssertNil(m.districtPicksForBuild, "apart, its pieces' plates pick")
        XCTAssertTrue(m.explodeAtStage)

        m.escapePressed()
        XCTAssertEqual(m.explodeChainForBuild, [], "Esc puts the district back together…")
        XCTAssertNil(m.stageDistrict, "…and the island is the stage again")
        XCTAssertEqual(m.focusedDistrict, d, "…still focused")
        m.escapePressed()
        XCTAssertNil(m.focusedDistrict, "out of the district")
        XCTAssertEqual(m.dissectedIsland, island)
        m.escapePressed(); m.escapePressed()
        XCTAssertTrue(m.focusPath.isEmpty, "then the island back together, then the world")
    }

    func testASiblingReplacesTheFocusAndExplodeOffLeavesTheDistricts() throws {
        let (m, island) = try model()
        let ds = m.districts(island: island, path: nil).map(\.path)
        m.dissectDistrict(island: island, path: ds[0])
        m.focusDistrict(island: island, path: ds[1])
        XCTAssertEqual(m.focusPath.compactMap(\.path), [ds[1]], "a sibling replaces it (and the first goes back together)")
        XCTAssertEqual(m.explodeChainForBuild, [])
        m.setExplodeDissection(false)
        XCTAssertNil(m.focusedDistrict, "the pieces went back: no district can stay focused on one")
        XCTAssertEqual(m.dissectedIsland, island)
    }

    func testTheAssistantsDistrictVerbs() throws {
        let (m, island) = try model()
        let a = AppActions(model: m)
        let listed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(a.listDistricts(island, path: nil).utf8)) as? [String: Any])
        let rows = try XCTUnwrap(listed["districts"] as? [[String: Any]])
        let d = try XCTUnwrap(rows.first?["path"] as? String)
        XCTAssertTrue(a.focusDistrict(d, island: nil, dissect: false).hasPrefix("focused"))
        let view = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(a.currentView().utf8)) as? [String: Any])
        let last = try XCTUnwrap((view["focus"] as? [[String: Any]])?.last)
        XCTAssertEqual(last["level"] as? String, "district")
        XCTAssertNotNil(last["landmarks"] as? [String])
        XCTAssertTrue(a.focusDistrict(d, island: nil, dissect: true).hasPrefix("dissected"))
        XCTAssertTrue(a.focusDistrict(d, island: nil, dissect: false, explode: true).contains("apart"))
        XCTAssertEqual(m.explodeChainForBuild, [d])
        XCTAssertTrue(a.focusDistrict("nowhere/at/all", island: nil, dissect: false).contains("no files"))
        // A folder with no folders of its own: listed as such, and it doesn't claim to come apart.
        let leaf = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(a.listDistricts(island, path: "src/app/a").utf8)) as? [String: Any])
        XCTAssertEqual((leaf["districts"] as? [Any])?.count, 0)
        XCTAssertEqual(leaf["loose_files"] as? Int, 8)
        let said = a.focusDistrict("src/app/a", island: island, dissect: false, explode: true)
        XCTAssertTrue(said.contains("no folders to take apart"), said)
        XCTAssertEqual(m.stageDistrict, "src/app/a", "a folder of files can still be the stage")
        XCTAssertFalse(m.focusPath.last?.exploded ?? true, "…but it doesn't claim to come apart")
    }
}

final class DistrictStageTests: XCTestCase {
    func testAFocusedDistrictKeepsItsOwnAndTheIslandsPlate() {
        XCTAssertTrue(Renderer.onStage(.file("tp/blink/a.cc"), district: "tp/blink"))
        XCTAssertFalse(Renderer.onStage(.file("tp/skia/a.cc"), district: "tp/blink"))
        XCTAssertFalse(Renderer.onStage(.file("tp/blinker/a.cc"), district: "tp/blink"), "a folder, not a prefix of a name")
        XCTAssertTrue(Renderer.onStage(.district(island: "base:tp", path: "tp/blink/renderer", files: 3), district: "tp/blink"))
        XCTAssertFalse(Renderer.onStage(.district(island: "base:tp", path: "tp/skia", files: 3), district: "tp/blink"))
        XCTAssertTrue(Renderer.onStage(.base("base:tp"), district: "tp/blink"), "the island's own plate stays")
        XCTAssertTrue(Renderer.onStage(.file("anything"), district: nil))
    }
}

@MainActor
final class DissectScaleFixTests: XCTestCase {
    /// The Slabs panel's file list: the first files in path order and the count — not the whole island, sorted, per render.
    func testAnIslandsFilePreviewIsItsFirstFilesAndItsCount() throws {
        let m = AppModel(defaults: ephemeralDefaults("island-preview"))
        let paths = (0..<500).map { String(format: "z/f%03d.swift", 499 - $0) }
        m.setRepo(RepoModel(root: "/virtual-preview", files: paths.map { FileEntry(path: $0, loc: 10, bytes: 100) }), watch: false)
        m.setBasesMode(true)
        let island = try XCTUnwrap(m.effectivePartition.keyByFile["z/f000.swift"])
        let all = m.effectivePartition.keyByFile.filter { $0.value == island }.map(\.key).sorted()
        let p = m.islandFilePreview(island, cap: 60)
        XCTAssertEqual(p.total, all.count)
        XCTAssertEqual(p.paths, Array(all.prefix(60)))
    }

    func testInsideADistrictOnlyItsNamesStay() {
        let anchors = [
            BoardLabelAnchor(id: "island:base:tp", text: "tp", kind: .island, point: .zero, size: 1, weight: 1),
            BoardLabelAnchor(id: "dir:tp/blink/renderer", text: "renderer", kind: .district, point: .zero, size: 1, weight: 1),
            BoardLabelAnchor(id: "dir:tp/skia", text: "skia", kind: .district, point: .zero, size: 1, weight: 1),
            BoardLabelAnchor(id: "file:tp/blink/a.cc", text: "a.cc", kind: .file, point: .zero, size: 1, weight: 1),
            BoardLabelAnchor(id: "file:tp/skia/b.cc", text: "b.cc", kind: .file, point: .zero, size: 1, weight: 1),
        ]
        let box = Rect(x: -10, z: -10, w: 20, d: 20)
        XCTAssertEqual(BoardLabels.onStage(anchors, island: "base:tp", footprint: box).count, 5)
        XCTAssertEqual(BoardLabels.onStage(anchors, island: "base:tp", footprint: box, district: "tp/blink").map(\.text),
                       ["tp", "renderer", "a.cc"])
        XCTAssertEqual(DissectLayout.name(ofPiece: "tp/·rest", folders: 0), "small folders")
    }
}

/// Dissect and explode as deep as there are folders (the user, 2026-12-10: "why we cannot dissect and explode even
/// deeper?"): a district is dissected and exploded exactly as an island is — the same verbs, the same stage — and
/// inside it the same again; Esc walks back out one level at a time.
@MainActor
final class DeeperDrillDownTests: XCTestCase {
    private func model() throws -> (AppModel, String) {
        let m = AppModel(defaults: ephemeralDefaults("deeper-\(UUID().uuidString)"))
        var paths: [String] = []
        for d in ["render", "scene"] { for sub in ["core", "gpu"] { for leaf in ["x", "y"] { for i in 0..<5 {
            paths.append("src/\(d)/\(sub)/\(leaf)/f\(i).swift")
        } } } }
        m.setRepo(RepoModel(root: "/virtual-deeper", files: paths.map { FileEntry(path: $0, loc: 30 + $0.count, bytes: 900) }), watch: false)
        m.setBasesMode(true)
        let made = AppActions(model: m).createSlab("Src", nil, nil, ["src"], nil, nil, nil)
        let island = try XCTUnwrap(made.replacingOccurrences(of: "created slab ", with: "").components(separatedBy: " ").first)
        m.dissectIsland(island, explode: true)
        return (m, island)
    }

    func testEachLevelIsDissectedThenExplodedLikeTheIsland() throws {
        let (m, island) = try model()
        m.dissectDistrict(island: island, path: "src/render")
        XCTAssertEqual(m.stageDistrict, "src/render")
        m.setExplodeAtStage(true)
        m.dissectDistrict(island: island, path: "src/render/core", explode: true)
        XCTAssertEqual(m.stageDistrict, "src/render/core", "one level deeper, the same verbs")
        XCTAssertEqual(m.explodeChainForBuild, ["src/render", "src/render/core"])
        XCTAssertEqual(m.focusCrumbs.map(\.kind), [.world, .island, .dissected, .district, .dissected, .district, .dissected])

        // Return goes in one more level: a focused district is dissected, as a focused island is.
        m.focusDistrict(island: island, path: "src/render/core/x")
        XCTAssertTrue(m.stepIn())
        XCTAssertEqual(m.stageDistrict, "src/render/core/x")
        XCTAssertTrue(m.setExplodeAtStage(true).contains("no folders"), "files only: nothing to take apart, and it says so")

        // Esc: back out, one level at a time, the stage moving back up with it.
        m.escapePressed(); XCTAssertEqual(m.stageDistrict, "src/render/core")
        m.escapePressed(); XCTAssertEqual(m.stageDistrict, "src/render/core", "out of x, still core's stage")
        m.escapePressed(); XCTAssertEqual(m.stageDistrict, "src/render", "core back together")
        XCTAssertEqual(m.explodeChainForBuild, ["src/render"])
        m.escapePressed(); m.escapePressed()
        XCTAssertNil(m.stageDistrict, "the island is the stage again")
        XCTAssertEqual(m.dissectedIsland, island)
    }

    func testDissectingDeepInSetsEveryLevelAroundItApart() throws {
        let (m, island) = try model()
        m.focusDistrict(island: island, path: "src/render")
        m.focusDistrict(island: island, path: "src/render/gpu")
        m.dissectDistrict(island: island, path: "src/render/gpu")
        XCTAssertEqual(m.stageDistrict, "src/render/gpu")
        XCTAssertEqual(m.explodeChainForBuild, ["src/render"], "it stands on its own piece: its parent is apart")
        XCTAssertTrue(m.focusPath[1].dissected, "…and a stage one step out, for the way back")
    }

    func testTheExplodeAtTheStageIsTheDistrictsAndItsDepthGoesWithIt() throws {
        let (m, island) = try model()
        m.dissectDistrict(island: island, path: "src/scene", explode: true)
        m.focusDistrict(island: island, path: "src/scene/core")
        m.setExplodeAtStage(false)
        XCTAssertEqual(m.focusPath.compactMap(\.path), ["src/scene"], "together again: nothing stays focused on a piece that is gone")
        XCTAssertTrue(m.explodeDissection, "the island stays apart: only the stage came together")
    }
}

/// A dissected district is the stage in the renderer too: everything else of the island folds away and, folded, leaves
/// every draw list and can't be picked; its names and the island's go with it; stepping out brings them back.
@MainActor
final class DistrictStageRenderTests: XCTestCase {
    func testOnlyWhatLiesInTheDistrictStaysOnItsStage() {
        XCTAssertTrue(Renderer.onDistrictStage(.file("tp/blink/a.cc"), district: "tp/blink"))
        XCTAssertTrue(Renderer.onDistrictStage(.district(island: "base:tp", path: "tp/blink/core", files: 3), district: "tp/blink"))
        XCTAssertFalse(Renderer.onDistrictStage(.file("tp/skia/a.cc"), district: "tp/blink"))
        XCTAssertFalse(Renderer.onDistrictStage(.base("base:tp"), district: "tp/blink"), "the island's plate goes")
        XCTAssertFalse(Renderer.onDistrictStage(.channel(.storage), district: "tp/blink"), "its sky speaks for all its files")
    }

    func testTheRestOfTheIslandLeavesTheDrawListsAndComesBack() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        var files: [FileEntry] = []
        for d in ["render", "scene", "app"] { for sub in ["a", "b"] { for i in 0..<10 { files.append(FileEntry(path: "src/\(d)/\(sub)/f\(i).swift", loc: 60, bytes: 2000)) } } }
        var r = BoardBuildRequest(repo: RepoModel(root: "/virtual-district-stage", files: files), functionsByFile: [:], importsByFile: [:],
                                  callEdges: [], externalRefs: [], legend: .default, offsets: [:], visibleTiers: [.surface],
                                  paradigmHue: false, platesActive: true, baseOf: Dictionary(uniqueKeysWithValues: files.map { ($0.path, "base:src") }),
                                  collapsedBases: [], mode: .file)
        r.explodeIsland = "base:src"
        let board = BoardScene.build(r)
        renderer.setScene(board)
        renderer.spotlightCuts = true
        let box = try XCTUnwrap(renderer.islandExtent("base:src"))
        camera.target = (box.min + box.max) / 2; camera.distance = 120; camera.targetDistance = 120; camera.azimuth = 0.6; camera.elevation = 0.8
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: 400, height: 300, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        func drawn() -> Int {
            renderer.renderFrameForTest(into: tex, size: CGSize(width: 400, height: 300))
            let n = renderer.cullCounts(); return (n[.near] ?? 0) + (n[.far] ?? 0) + (n[.speck] ?? 0)
        }
        renderer.setIsolation("base:src")
        let island = drawn()
        let stageBoxIsland = try XCTUnwrap(renderer.stageBox)

        renderer.setIsolation("base:src", district: "src/render", stage: "src/render")
        let district = drawn()
        XCTAssertLessThan(district, island * 2 / 3, "two of three districts folded away and left the lists (\(district) of \(island))")
        XCTAssertGreaterThan(district, 0)
        XCTAssertTrue(renderer.pickBoxes().allSatisfy { b in
            if case .file(let p) = b.target { return p.hasPrefix("src/render/") }
            if case .district(_, let p, _) = b.target { return p.hasPrefix("src/render") }
            return false
        }, "only the district can be pointed at")
        let stageBox = try XCTUnwrap(renderer.stageBox)
        XCTAssertLessThan((stageBox.max.x - stageBox.min.x) * (stageBox.max.y - stageBox.min.y),
                          (stageBoxIsland.max.x - stageBoxIsland.min.x) * (stageBoxIsland.max.y - stageBoxIsland.min.y),
                          "the stage's footprint is the district's: lines and devnions keep to it")
        let ext = try XCTUnwrap(renderer.districtExtent("src/render"), "a district has a box to frame, its own plate or not")
        XCTAssertTrue(ext.min.x >= stageBox.min.x - 0.01 && ext.max.x <= stageBox.max.x + 0.01)

        renderer.setIsolation("base:src")
        XCTAssertEqual(drawn(), island, "back to the island's stage: all of it again")
        renderer.setIsolation("base:src", district: "src/render", stage: "src/render")
        _ = drawn()
        renderer.setIsolation(nil)
        renderer.setIsolation("base:src")
        XCTAssertEqual(drawn(), island, "stepping out of the island from a district stage leaves nothing folded behind")
    }
}

/// A deep trail stays one short line, and the top column steps under it rather than over it.
@MainActor
final class DeepBreadcrumbTests: XCTestCase {
    func testALongTrailFoldsItsMiddleKeepingBothEnds() {
        XCTAssertEqual(FocusBreadcrumb.shown(5).indices, [0, 1, 2, 3, 4])
        XCTAssertTrue(FocusBreadcrumb.shown(7).folded.isEmpty)
        let deep = FocusBreadcrumb.shown(11)   // World › chrome › ✂ › browser › ✂ › ui › ✂ › android › ✂ › strings › ✂
        XCTAssertEqual(deep.indices, [0, 1, 7, 8, 9, 10], "the world and the island, then where you are")
        XCTAssertEqual(deep.folded, [2, 3, 4, 5, 6])
    }

    func testTheTopColumnStepsUnderAWideBreadcrumb() {
        let board = CGRect(x: 0, y: 40, width: 800, height: 600)
        let column = CGRect(x: 300, y: 48, width: 200, height: 60)
        XCTAssertEqual(BoardTopHUD.clearance(breadcrumb: CGRect(x: 12, y: 50, width: 200, height: 28), column: column, board: board), 0,
                       "a short trail leaves the column where it is")
        let wide = CGRect(x: 12, y: 50, width: 360, height: 90)
        XCTAssertEqual(BoardTopHUD.clearance(breadcrumb: wide, column: column, board: board), wide.maxY + BoardTopHUD.spacing - 48)
        XCTAssertEqual(BoardTopHUD.clearance(breadcrumb: nil, column: column, board: board), 0)
    }
}

/// The loose files of a district taken apart stand on their own plate — on that district's stage too (the user,
/// 2026-12-10: "where is a foundation under that slab?": the plate picks as its island, and the stage folded it away).
@MainActor
final class LooseFilesFoundationTests: XCTestCase {
    func testALooseFilesPlateStaysOnItsFoldersStageAndGoesOnADeeperOne() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let renderer = try Renderer(context: ctx, camera: Camera())
        var files: [FileEntry] = []
        for i in 0..<12 { files.append(FileEntry(path: "src/render/f\(i).swift", loc: 50, bytes: 1500)) }   // loose in render
        for sub in ["a", "b"] { for i in 0..<8 { files.append(FileEntry(path: "src/render/\(sub)/g\(i).swift", loc: 60, bytes: 1500)) } }
        for i in 0..<10 { files.append(FileEntry(path: "src/scene/s\(i).swift", loc: 40, bytes: 1500)) }
        var r = BoardBuildRequest(repo: RepoModel(root: "/virtual-loose", files: files), functionsByFile: [:], importsByFile: [:],
                                  callEdges: [], externalRefs: [], legend: .default, offsets: [:], visibleTiers: [.surface],
                                  paradigmHue: false, platesActive: true, baseOf: Dictionary(uniqueKeysWithValues: files.map { ($0.path, "base:src") }),
                                  collapsedBases: [], mode: .file)
        r.explodeIsland = "base:src"; r.explodeChain = ["src/render"]
        let board = BoardScene.build(r)
        XCTAssertEqual(Set(board.pickFolder.values), ["src/render"], "the loose files' plate belongs to src/render")
        renderer.setScene(board)
        renderer.spotlightCuts = true
        func plates() -> Int { renderer.pickBoxes().filter { if case .base = $0.target { return true } else { return false } }.count }

        renderer.setIsolation("base:src", district: "src/render", stage: "src/render")
        XCTAssertEqual(plates(), 1, "on src/render's stage its loose files keep their foundation")
        renderer.setIsolation("base:src", district: "src/render/a", stage: "src/render/a")
        XCTAssertEqual(plates(), 0, "one level deeper it goes with the rest")
    }
}

/// The drill-down keeps its place when the same repository reloads onto a different map (the user, 2026-12-10:
/// dissected app_list › views at the 6,000-file cap, then Show all — "nothing is here": the path's island wasn't on
/// the new map). The place travels by folder and is found again on whichever island holds it now.
@MainActor
final class KeepThePlaceAcrossAReloadTests: XCTestCase {
    private func files() -> [FileEntry] {
        var paths: [String] = []
        for (dir, n) in [("ash/app_list/views", 9), ("ash/app_list/model", 7), ("ash/wm", 10), ("chrome/browser", 12)] {
            for i in 0..<n { paths.append("\(dir)/f\(i).cc") }
        }
        return paths.map { FileEntry(path: $0, loc: 40 + $0.count, bytes: 1200) }
    }
    /// The first map: app_list is an island of its own (a slab over its folder).
    private func capped() throws -> (AppModel, String) {
        let m = AppModel(defaults: ephemeralDefaults("keep-place-a-\(UUID().uuidString)"))
        m.setRepo(RepoModel(root: "/virtual-keep-place", files: files()), watch: false)
        m.setBasesMode(true)
        let made = AppActions(model: m).createSlab("app_list", nil, nil, ["ash/app_list"], nil, nil, nil)
        let island = try XCTUnwrap(made.replacingOccurrences(of: "created slab ", with: "").components(separatedBy: " ").first)
        return (m, island)
    }
    /// The second map: ash is one island (a slab over its folder) — app_list is a district of it, as on Chromium's whole
    /// map. `split`: no slab — every folder its own island (views is an island itself).
    private func whole(split: Bool = false) -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("keep-place-b-\(UUID().uuidString)"))
        m.setRepo(RepoModel(root: "/virtual-keep-place", files: files()), watch: false)
        m.setBasesMode(true)
        if !split { _ = AppActions(model: m).createSlab("ash", nil, nil, ["ash"], nil, nil, nil) }
        return m
    }

    func testADistrictStageIsFoundAgainOnTheIslandThatHoldsItNow() throws {
        let (a, island) = try capped()
        a.dissectDistrict(island: island, path: "ash/app_list/views")
        let carry = try XCTUnwrap(a.carryFocus())
        XCTAssertEqual(carry.anchor, "ash/app_list/views")

        let b = whole()
        b.restoreFocus(carry)
        XCTAssertEqual(b.stageDistrict, "ash/app_list/views", "the same place, on the stage again")
        XCTAssertEqual(b.focusPath.compactMap(\.path), ["ash/app_list", "ash/app_list/views"], "through app_list, a district of ash now")
        XCTAssertEqual(b.dissectedIsland, b.islandHolding("ash/app_list/views"))
        XCTAssertNotEqual(b.dissectedIsland, island, "on the island that holds it on this map")
        XCTAssertEqual(b.focusPath.last?.exploded, false, "as far in as before: whole")

        // On a map where the place is an island of its own, that island is the stage.
        let c = whole(split: true)
        c.restoreFocus(carry)
        let own = try XCTUnwrap(c.islandHolding("ash/app_list/views"))
        XCTAssertEqual(c.islandFolder(own), "ash/app_list/views")
        XCTAssertEqual(c.dissectedIsland, own)
        XCTAssertNil(c.stageDistrict)
    }

    func testAnIslandThatIsAFolderNowIsThatFolder() throws {
        let (a, island) = try capped()
        a.dissectIsland(island)
        let carry = try XCTUnwrap(a.carryFocus())
        XCTAssertEqual(carry.anchor, "ash/app_list", "an island is carried by the folder its files are in")
        let b = whole()
        b.restoreFocus(carry)
        let holder = try XCTUnwrap(b.islandHolding("ash/app_list"))
        XCTAssertEqual(b.dissectedIsland, holder)
        XCTAssertEqual(b.islandFolder(holder), "ash")
        XCTAssertEqual(b.stageDistrict, "ash/app_list", "its folder, a district of ash now, is the stage")
    }

    func testAPlaceThatLeftTheBoardIsTheWorldAndSaysSo() throws {
        let (a, island) = try capped()
        a.dissectDistrict(island: island, path: "ash/app_list/views")
        let carry = try XCTUnwrap(a.carryFocus())
        let b = AppModel(defaults: ephemeralDefaults("keep-place-c-\(UUID().uuidString)"))
        b.setRepo(RepoModel(root: "/virtual-keep-place", files: files().filter { !$0.path.hasPrefix("ash/app_list/") }), watch: false)
        b.setBasesMode(true)
        b.restoreFocus(carry)
        XCTAssertTrue(b.focusPath.isEmpty)
        XCTAssertEqual(b.mcpInfo?.contains("isn't among the files shown"), true, b.mcpInfo ?? "nothing said")
    }
}
