// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import simd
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
        XCTAssertTrue(m.explodeDissection, "taking a district apart sets the island's districts apart too")
        XCTAssertEqual(m.explodeChainForBuild, [d])
        XCTAssertNil(m.districtPicksForBuild, "apart, its pieces' plates pick")
        XCTAssertEqual(m.focusCrumbs.map(\.kind), [.world, .island, .dissected, .district, .dissected])

        m.escapePressed()
        XCTAssertEqual(m.explodeChainForBuild, [], "Esc puts the district back together…")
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
        XCTAssertTrue(a.focusDistrict(d, island: nil, dissect: true).contains("apart"))
        XCTAssertTrue(a.focusDistrict("nowhere/at/all", island: nil, dissect: false).contains("no files"))
        // A folder with no folders of its own: listed as such, and it doesn't claim to come apart.
        let leaf = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(a.listDistricts(island, path: "src/app/a").utf8)) as? [String: Any])
        XCTAssertEqual((leaf["districts"] as? [Any])?.count, 0)
        XCTAssertEqual(leaf["loose_files"] as? Int, 8)
        let said = a.focusDistrict("src/app/a", island: island, dissect: true)
        XCTAssertTrue(said.contains("no folders to take apart"), said)
        XCTAssertFalse(m.focusPath.last?.dissected ?? true)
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
