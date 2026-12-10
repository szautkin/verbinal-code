// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import Metal
import simd
import TestSupport
import SwiftUI
import AppKit
@testable import VerbinalCode

/// The bottom-right cathedral / house: Detailed draws every file at any size, Optimized maps big islands by folder and
/// lightens the light — one choice, kept, readable and switchable by an assistant.
@MainActor
final class RenderDetailTests: XCTestCase {

    private func files(_ n: Int, ext: String = "swift") -> [FileEntry] {
        (0..<n).map { FileEntry(path: "d\($0 % 30)/s\($0 % 7)/f\($0).\(ext)", loc: 40, bytes: 1600) }
    }

    func testDetailedIsTheDefaultAndDrawsEveryFileOfABigRepo() {
        let m = AppModel(defaults: ephemeralDefaults("render-detail-default"))
        XCTAssertEqual(m.renderDetail, .detailed)
        m.setRepo(RepoModel(root: "/virtual-render-detail", files: files(6_000)), watch: false)
        XCTAssertFalse(m.autoAggregating, "Detailed: no island starts as folder shapes")
        XCTAssertNil(m.codeClusterConfigForBuild)
        XCTAssertNil(m.streamingSelectionForBuild(), "the whole world stays resident — the GPU culls, not the CPU")
        XCTAssertFalse(m.isAllCodeIslandsCollapsed)
        XCTAssertTrue(m.collapsedBasesForBuild.isEmpty)

        let note = m.setRenderDetail(.optimized)
        XCTAssertTrue(note.contains("folders as shapes"), note)
        XCTAssertEqual(m.mcpInfo, note, "the board says what changed")
        XCTAssertTrue(m.aggregateHugeRepos, "the older switch reads the same choice")
        XCTAssertTrue(m.autoAggregating)
        XCTAssertNotNil(m.codeClusterConfigForBuild)
        XCTAssertTrue(m.isAllCodeIslandsCollapsed)

        m.aggregateHugeRepos = false
        XCTAssertEqual(m.renderDetail, .detailed, "…and writes it")
    }

    func testHeavyFramesSuggestOptimizedOnceAndNeverSwitch() {
        let m = AppModel(defaults: ephemeralDefaults("render-detail-heavy"))
        m.setRepo(RepoModel(root: "/virtual-heavy", files: files(50)), watch: false)
        m.suggestOptimized(gpuMs: 31.6)
        XCTAssertEqual(m.mcpInfo?.contains("32 ms a frame"), true, m.mcpInfo ?? "no hint")
        XCTAssertEqual(m.renderDetail, .detailed, "a hint, never a switch")
        m.mcpInfo = nil
        m.suggestOptimized(gpuMs: 40)
        XCTAssertNil(m.mcpInfo, "said once per repository")
        let o = AppModel(defaults: ephemeralDefaults("render-detail-heavy-o"))
        o.setRepo(RepoModel(root: "/virtual-heavy-o", files: files(50)), watch: false)
        o.renderDetail = .optimized; o.mcpInfo = nil
        o.suggestOptimized(gpuMs: 40)
        XCTAssertNil(o.mcpInfo, "already optimized: nothing to suggest")
    }

    func testTheChoiceIsRememberedAndReadInPlainWords() {
        let d = ephemeralDefaults("render-detail-persist")
        AppModel(defaults: d).renderDetail = .optimized
        XCTAssertEqual(AppModel(defaults: d).renderDetail, .optimized)
        XCTAssertEqual(RenderDetail.parse("Cathedral"), .detailed)
        XCTAssertEqual(RenderDetail.parse("house"), .optimized)
        XCTAssertEqual(RenderDetail.parse(" Optimised "), .optimized)
        XCTAssertNil(RenderDetail.parse("ultra"))
    }

    func testAnAssistantSwitchesItAndReadsItBack() throws {
        let m = AppModel(defaults: ephemeralDefaults("render-detail-mcp"))
        let act = AppActions(model: m)
        XCTAssertTrue(act.setRenderDetail("optimized").hasPrefix("Optimized"))
        XCTAssertEqual(m.renderDetail, .optimized)
        XCTAssertTrue(act.setRenderDetail("ultra").hasPrefix(ToolOutcome.fail("mode must be")))
        XCTAssertEqual(m.renderDetail, .optimized, "a bad mode changes nothing")
        let view = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(act.currentView().utf8)) as? [String: Any])
        XCTAssertEqual(view["render"] as? String, "optimized")
        XCTAssertTrue(act.setFolderMap(false).hasPrefix("Detailed"), "the older tool is the same switch")
        XCTAssertEqual(m.renderDetail, .detailed)
    }

    /// A huge repo in Detailed: its files are placed OFF the main actor; meanwhile the board shows its islands, then the city.
    func testADetailedHugeRepoPlacesItsFilesOffTheMainActorThenDrawsThemAll() async throws {
        let m = AppModel(defaults: ephemeralDefaults("render-detail-huge"))
        m.setRepo(RepoModel(root: "/virtual-render-detail-huge", files: files(AppModel.asyncLayoutAboveFiles + 20_000)), watch: false)
        _ = m.effectivePartition; _ = m.displayRepo; _ = m.slabZonesForBuild   // once-per-repo memos, not layout
        let t0 = CFAbsoluteTimeGetCurrent()
        let waiting = m.isAllCodeIslandsCollapsed
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        XCTAssertTrue(waiting, "until every file has its place, the board shows the islands")
        XCTAssertLessThan(ms, 100, "asking never lays the repository out on the main actor (\(Int(ms)) ms)")
        let deadline = Date(timeIntervalSinceNow: 30)
        while !m.perFileLayoutReady, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(m.perFileLayoutReady)
        XCTAssertFalse(m.isAllCodeIslandsCollapsed, "then the whole city is drawn")
        XCTAssertTrue(m.collapsedBasesForBuild.isEmpty)
    }

    /// A federation skips the eager whole-repo parse; entering one of its islands reads that island's files — and only them.
    func testEnteringAFederationIslandReadsItsOwnFiles() async throws {
        let dir = try TempDir.make("verbinal-render-detail-island-")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createDirectory(atPath: dir + "/app", withIntermediateDirectories: true)
        try "func start() { helper() }\nfunc helper() {}\n".write(toFile: dir + "/app/main.swift", atomically: true, encoding: .utf8)
        try "func other() { helper() }\n".write(toFile: dir + "/app/more.swift", atomically: true, encoding: .utf8)
        // The rest of the federation exists only in the listing (never read): past 60,000 files the repo is a federation.
        var listing = files(AppModel.aggregateAboveFiles + 500, ext: "txt")
        listing += [FileEntry(path: "app/main.swift", loc: 2, bytes: 48), FileEntry(path: "app/more.swift", loc: 1, bytes: 26)]
        let m = AppModel(defaults: ephemeralDefaults("render-detail-island"))
        m.setRepo(RepoModel(root: dir, files: listing), watch: false)
        XCTAssertTrue(m.usesStructuralPartition)
        XCTAssertTrue(m.functionsByFile.isEmpty, "no eager whole-repo parse on a federation")
        let island = try XCTUnwrap(m.basePartition.bases.first { $0.files.contains("app/main.swift") }?.id)

        m.enterIsland(island)
        XCTAssertTrue(m.islandsBeingRead.contains(island), "the island says it is being read")
        let deadline = Date(timeIntervalSinceNow: 20)
        while m.islandCallEdges[island] == nil, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(m.islandsBeingRead.contains(island))
        XCTAssertEqual(Set(m.functionsByFile.keys), ["app/main.swift", "app/more.swift"], "its files — and only its files")
        XCTAssertEqual(Set(try XCTUnwrap(m.islandCallEdges[island]).map(\.toID)), ["app/main.swift#helper#0"],
                       "its calls resolve inside the island")
    }

    // MARK: the renderer's half

    func testOptimizedDrawsFewerPixelsAndNeverReadsAStaleOcclusion() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        func renderer() throws -> (Renderer, Camera) {
            let cam = Camera()
            cam.target = SIMD3(0, 0.5, 0); cam.distance = 14; cam.targetDistance = 14; cam.azimuth = 0.8; cam.elevation = 0.5
            let r = try Renderer(context: ctx, camera: cam)
            r.peopleEnabled = false
            // A dense block: the contact occlusion darkens the alleys between the boxes.
            var insts: [GPUInstance] = []
            for x in -3...3 { for z in -3...3 {
                insts.append(GPUInstance(model: translationMatrix(SIMD3(Float(x) * 1.1, 0, Float(z) * 1.1)) * scaleMatrix(SIMD3(1, 2.2, 1)),
                                         color: SIMD4(0.7, 0.72, 0.75, 1), roughness: 0.6))
            } }
            r.setScene(BuiltBoard(instancesByClass: [.prism: insts], picks: [], fileRegions: [], dirRegions: []), animate: false)
            return (r, cam)
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: 320, height: 240, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        func grab(_ r: Renderer) -> [UInt8] {
            r.renderFrameForTest(into: tex, size: CGSize(width: 320, height: 240))
            var b = [UInt8](repeating: 0, count: 320 * 240 * 4)
            tex.getBytes(&b, bytesPerRow: 320 * 4, from: MTLRegionMake2D(0, 0, 320, 240), mipmapLevel: 0)
            return b
        }

        let (was, _) = try renderer()
        was.apply(.detailed)
        let detailed = grab(was)                  // contact occlusion computed into its texture
        was.apply(.optimized)
        XCTAssertEqual(was.sceneSize(forDrawable: CGSize(width: 1000, height: 600)), CGSize(width: 700, height: 420))
        let switched = grab(was)

        let (fresh, _) = try renderer()
        fresh.apply(.optimized)
        XCTAssertEqual(switched, grab(fresh), "after switching, the frame is the Optimized frame — no occlusion left over")
        XCTAssertNotEqual(detailed, switched, "Detailed's occlusion and soft shadows are visibly its own")
    }
}

/// Offscreen look at the bottom-right panel with the new pair (eyeballed at the path printed below).
final class RenderDetailSnapshotTests: XCTestCase {
    @MainActor
    func testTheViewportPanelShowsTheCathedralAndTheHouse() throws {
        let m = AppModel(defaults: ephemeralDefaults("render-detail-snapshot"))
        let out = (NSTemporaryDirectory() as NSString).appendingPathComponent("verbinal-render-detail-panel.png")
        let panel = HStack(spacing: 24) {
            BoardViewportToolbar(model: m)
            VStack(spacing: 10) {
                RenderDetailIcon(detail: .detailed).foregroundStyle(.white).frame(width: 64, height: 64)
                RenderDetailIcon(detail: .optimized).foregroundStyle(.white).frame(width: 64, height: 64)
            }
            VStack(spacing: 10) {
                DevnionIcon().foregroundStyle(.white).frame(width: 64, height: 64)
            }
        }
        .padding(20)
        .background(Color(red: 0.12, green: 0.16, blue: 0.24))
        guard SnapshotHost.renderPNG(panel, size: NSSize(width: 320, height: 360), to: out) != nil
        else { throw XCTSkip("host cannot rasterize a bitmap") }
        print("[snapshot] \(out)")
    }
}

/// A fit keeps its orbit point ON the content: the balanced view is unchanged, but zooming in heads for the island.
final class FitAnchorTests: XCTestCase {
    func testAFittedWideIslandKeepsItsOrbitPointOnTheIslandAndTheSameView() {
        let cam = Camera(); cam.isOrthographic = false
        cam.azimuth = 0.7; cam.elevation = 0.5
        // Chromium's third_party: a thin plate 99 × 99 wide at y ≈ 0.
        let mn = SIMD3<Float>(-49.4, -0.02, -122.9), mx = SIMD3<Float>(49.4, 0.12, -24.1)
        let pose = cam.fitPose(boxMin: mn, boxMax: mx, around: (mn + mx) * 0.5, aspect: 1.4, margin: 0.6, floor: 6)
        XCTAssertEqual(pose.target.y, 0.05, accuracy: 0.01, "the orbit point is on the island, not under it")
        // Same view as the balanced fit: the eye sits on the line from the new target back along the view direction,
        // and the balanced (un-anchored) target lies on that same line.
        let back = SIMD3<Float>(cos(cam.elevation) * sin(cam.azimuth), sin(cam.elevation), cos(cam.elevation) * cos(cam.azimuth))
        let eye = pose.target + back * pose.distance
        XCTAssertGreaterThan(eye.y, 10, "the camera is above the island")
        let halfway = pose.target + back * (pose.distance * 0.1)
        XCTAssertGreaterThan(halfway.y, pose.target.y, "zooming in toward the target never goes under the island")
    }
}

/// A big island is packed by district: each folder's files form a compact patch, not a sprinkle over the whole disc.
final class DistrictPackTests: XCTestCase {
    func testABigIslandsFoldersAreCompactNeighbourhoods() {
        var files: [(path: String, loc: Int)] = []
        for (k, dir) in ["blink", "skia", "v8", "angle"].enumerated() {
            for i in 0..<600 { files.append(("third_party/\(dir)/f\(i).cc", 20 + (i * 7 + k) % 300)) }
        }
        let unit = BoardScene.unitArea(totalLoc: files.reduce(0) { $0 + $1.loc })
        let R = BoardScene.discPlateRadius(files, unitArea: unit)
        let packed = BoardScene.discPack(files, center: .zero, radius: R, unitArea: unit)
        XCTAssertEqual(packed.count, files.count)
        func spread(_ dir: String) -> Float {
            let cs = packed.filter { $0.key.contains("/\(dir)/") }.map { SIMD2($0.value.centerX, $0.value.centerZ) }
            let c = cs.reduce(.zero, +) / Float(cs.count)
            return cs.map { simd_length($0 - c) }.reduce(0, +) / Float(cs.count)   // mean distance from its own middle
        }
        let all = packed.values.map { SIMD2($0.centerX, $0.centerZ) }
        let wholeSpread = all.map { simd_length($0) }.reduce(0, +) / Float(all.count)
        for dir in ["blink", "skia", "v8", "angle"] {
            XCTAssertLessThan(spread(dir), wholeSpread * 0.7, "\(dir) is a neighbourhood, not spread over the island")
        }
        // A small island keeps its spiral: the biggest file downtown.
        let small = Array(files.prefix(200))
        let sp = BoardScene.discPack(small, center: .zero, radius: R, unitArea: unit)
        let biggest = small.max { $0.loc < $1.loc }!.path
        XCTAssertLessThan(simd_length(SIMD2(sp[biggest]!.centerX, sp[biggest]!.centerZ)), R * 0.2)
    }
}

/// Unknown functions are not "no functions": in the function view a file whose island hasn't been read stands as its
/// file building (Chromium in the default view was a grey plain of floor tiles), and drops to the tile once read.
final class UnreadIslandTests: XCTestCase {
    func testAnUnreadIslandsFilesStandAsBuildingsInTheFunctionView() {
        func tallest(unread: Set<String>, ext: String = "py") -> Float {
            let files = (0..<20).map { FileEntry(path: "a/f\($0).\(ext)", loc: 400, bytes: 16_000) }
            let repo = RepoModel(root: "/virtual-unread", files: files)
            let baseOf = Dictionary(uniqueKeysWithValues: files.map { ($0.path, "base:a") })
            var r = BoardBuildRequest(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [],
                                      legend: .default, offsets: [:], visibleTiers: [.surface], paradigmHue: false,
                                      platesActive: true, baseOf: baseOf, collapsedBases: [], mode: .function)
            r.unreadIslands = unread
            let b = BoardScene.build(r)
            return b.picks.filter { if case .file = $0.target { return true } else { return false } }.map { $0.mx.y - $0.mn.y }.max() ?? 0
        }
        let unread = tallest(unread: ["base:a"]), read = tallest(unread: [])
        XCTAssertGreaterThan(unread, read * 3, "unread: a 400-line file is a building (\(unread)), read with no functions: a tile (\(read))")
        // C++ the extractor can't read: its functions stay unknown even once its island is read — still a building.
        XCTAssertGreaterThan(tallest(unread: [], ext: "cc"), read * 3)
    }
}

/// The Tier 0 preview has no picks; its framing box comes from its islands' plates, not a fixed 26-unit fallback.
final class PreviewFramingTests: XCTestCase {
    /// The preview names its own islands with their real file counts (from git's index), not the capped board's.
    func testThePreviewsPillsCountItsOwnFiles() {
        var entries: [(path: String, size: Int)] = []
        for (dir, n) in [("chrome", 300), ("net", 120), ("base", 40)] { for i in 0..<n { entries.append(("\(dir)/f\(i).cc", 2_000)) } }
        for d in 0..<30 { entries.append(("top\(d)/x.cc", 500)) }   // enough top-level folders to keep folders as islands
        let sk = RepoSkeleton.build(root: "/virtual-preview", entries: entries)
        let info = BoardViewport.previewPillInfo(sk)
        let chrome = sk.partition.bases.first { $0.files.contains("chrome/f0.cc") }
        XCTAssertEqual(info[chrome?.id ?? ""]?.files, 300)
        XCTAssertEqual(info[chrome?.id ?? ""]?.statusDetail, "300 files · reading…")
    }

    func testAPicklessPreviewIsFramedByItsPlates() {
        var b = BuiltBoard(instancesByClass: [:], picks: [], fileRegions: [], dirRegions: [])
        b.plateBounds = ["base:a": Rect(x: -120, z: -80, w: 60, d: 60), "base:b": Rect(x: 90, z: 100, w: 30, d: 30)]
        let box = BoardViewport.sceneBox(b)
        XCTAssertLessThanOrEqual(box.min.x, -120); XCTAssertGreaterThanOrEqual(box.max.x, 120)
        XCTAssertLessThanOrEqual(box.min.z, -80); XCTAssertGreaterThanOrEqual(box.max.z, 130)
    }
}

/// The district tint splits a dominant district one level deeper — blink's neighbourhoods wear their own colours.
final class DistrictTintTests: XCTestCase {
    func testADominantDistrictIsSplitOneLevelDeeper() {
        var files: [FileEntry] = []
        for i in 0..<1_500 { files.append(FileEntry(path: "third_party/blink/\(i % 2 == 0 ? "web_tests" : "renderer")/f\(i).cc", loc: 10, bytes: 400)) }
        for i in 0..<300 { files.append(FileEntry(path: "third_party/skia/f\(i).cc", loc: 10, bytes: 400)) }
        for i in 0..<400 { files.append(FileEntry(path: "net/base/f\(i).cc", loc: 10, bytes: 400)) }
        let dominant = Glossary.dominantDistricts(files)
        XCTAssertEqual(dominant, ["third_party/blink"], "blink holds 1,500 of third_party's 1,800")
        XCTAssertEqual(Glossary.districtKey(ofFile: "third_party/blink/web_tests/a/b.html", splitting: dominant), "third_party/blink/web_tests")
        XCTAssertEqual(Glossary.districtKey(ofFile: "third_party/skia/f1.cc", splitting: dominant), "third_party/skia")
        XCTAssertEqual(Glossary.districtKey(ofFile: "third_party/blink/README.md", splitting: dominant), "third_party/blink")
        XCTAssertTrue(Glossary.dominantDistricts(Array(files.prefix(1_000))).isEmpty, "a small board keeps the plain rule")
        // Level by level: web_tests holding nearly all of blink splits again.
        var deep = files
        for i in 0..<3_000 { deep.append(FileEntry(path: "third_party/blink/web_tests/\(i % 3 == 0 ? "external" : "fast")/f\(i).html", loc: 5, bytes: 100)) }
        let d2 = Glossary.dominantDistricts(deep)
        XCTAssertTrue(d2.contains("third_party/blink/web_tests"), "\(d2)")
        XCTAssertEqual(Glossary.districtKey(ofFile: "third_party/blink/web_tests/fast/x.html", splitting: d2), "third_party/blink/web_tests/fast")
    }
}


/// The little-developer button: on/off is one setting, and off sends every devnion home at once.
@MainActor
final class DevnionToggleTests: XCTestCase {
    func testTurningDevnionsOffClearsTheBoardAtOnce() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let renderer = try Renderer(context: ctx, camera: Camera())
        renderer.spawnTestPerson(at: SIMD3(0, 0, 0), yaw: 0, now: 0)
        XCTAssertTrue(renderer.hasDevnions)
        renderer.peopleEnabled = false
        XCTAssertFalse(renderer.hasDevnions, "off means off: no devnion lingers until the next rebuild")
    }

    func testTheButtonAndTheMenuAreOneSetting() {
        let m = AppModel(defaults: ephemeralDefaults("devnion-toggle"))
        XCTAssertTrue(m.showPeople)
        m.setShowPeople(false)
        XCTAssertFalse(BoardToggle.people.get(m), "the View menu row reads the same setting the panel button writes")
        XCTAssertTrue(AppActions(model: m).setPeople(true).contains("little developers"))
        XCTAssertTrue(m.showPeople)
    }
}

/// A stage is always drawn in full detail, so the cathedral / house is fixed there (the user, 2026-12-10: "I cannot
/// understand difference switching detailed mode in the detailed dissected view… if there is none, why we cannot fix
/// the toggle"). Measured on Chromium: either mode draws the same things on a stage (758 for ·root, 253,535 for
/// third_party with Show all); full light costs at most ~1 ms of GPU there.
@MainActor
final class TheStageIsAlwaysDetailedTests: XCTestCase {
    private func onStage(_ choice: RenderDetail) -> (AppModel, String) {
        let m = AppModel(defaults: ephemeralDefaults("stage-detail-\(UUID().uuidString)"))
        let paths = (0..<(AppModel.clusterAboveFiles + 400)).map { "d\($0 % 4)/sub\($0 % 7)/f\($0).swift" }
        m.setRepo(RepoModel(root: "/virtual-stage-detail", files: paths.map { FileEntry(path: $0, loc: 30, bytes: 900) }), watch: false)
        m.setBasesMode(true)
        m.renderDetail = choice
        let id = m.basePartition.bases[0].id
        _ = m.dissectIsland(id)
        XCTAssertEqual(m.dissectedIsland, id)
        return (m, id)
    }

    func testAStageIsDrawnInFullDetailAndTheMapComesBackInTheChoice() {
        let (m, _) = onStage(.optimized)
        XCTAssertTrue(m.renderDetailFixedByStage)
        XCTAssertEqual(m.drawnRenderDetail, .detailed, "full light on the stage")
        XCTAssertEqual(m.renderDetail, .optimized, "the person's choice is kept")
        _ = m.stepOut()
        XCTAssertNil(m.dissectedIsland)
        XCTAssertFalse(m.renderDetailFixedByStage)
        XCTAssertEqual(m.drawnRenderDetail, .optimized, "the map comes back in the choice")
    }

    func testTheSwitchIsRefusedOnAStageAndSaysTheWayOut() throws {
        let (m, id) = onStage(.optimized)
        let version = m.sceneVersion
        let note = m.setRenderDetail(.detailed)
        XCTAssertTrue(note.hasPrefix("Not switched") && note.contains(m.islandName(id)) && note.contains("Step out"), note)
        XCTAssertEqual(m.mcpInfo, note, "the board says why, at the click")
        XCTAssertEqual(m.renderDetail, .optimized, "nothing switched")
        XCTAssertEqual(m.sceneVersion, version, "no rebuild of a world nobody sees")

        let act = AppActions(model: m)
        let said = act.setRenderDetail("detailed")
        XCTAssertTrue(said.hasPrefix(ToolOutcome.fail("Not switched")) && said.contains("step_out"), said)
        XCTAssertTrue(act.setFolderMap(false).hasPrefix(ToolOutcome.fail("Not switched")), "the older tool, the same rule")
        let view = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(act.currentView().utf8)) as? [String: Any])
        XCTAssertEqual(view["render"] as? String, "optimized", "the choice")
        XCTAssertEqual(view["renderDrawn"] as? String, "detailed", "what is drawn now")

        _ = m.stepOut()
        XCTAssertTrue(m.setRenderDetail(.detailed).hasPrefix("Detailed"), "off the stage the pair is free again")
        XCTAssertEqual(m.renderDetail, .detailed)
    }

    func testNoHintPointsAtTheHouseFromAStage() {
        let (m, _) = onStage(.detailed)
        m.mcpInfo = nil
        m.suggestOptimized(gpuMs: 40)
        XCTAssertNil(m.mcpInfo, "the house is fixed on a stage: nothing to point at")
        _ = m.stepOut()
        m.suggestOptimized(gpuMs: 40)
        XCTAssertEqual(m.mcpInfo?.contains("40 ms a frame"), true, "the one hint is still owed, off the stage")
    }
}
