// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import simd
import TestSupport
@testable import VerbinalCode

/// Islands stacked over each other (QA pass 3): what hangs off each belongs to it, not to its neighbour below.
final class StackedIslandsTests: XCTestCase {
    /// slab:up raised 12 right over slab:low; each file imports its own package.
    private func board(lift: Float = 12) -> BuiltBoard {
        let files = (0..<6).map { FileEntry(path: "up/U\($0).swift", loc: 80, bytes: 800) }
                  + (0..<6).map { FileEntry(path: "low/L\($0).swift", loc: 80, bytes: 800) }
        let repo = RepoModel(root: "/tmp/stacked", files: files)
        var baseOf: [String: String] = [:]
        for f in files { baseOf[f.path] = f.path.hasPrefix("up/") ? "slab:up" : "slab:low" }
        let zones = ["slab:up": SlabZone(center: .zero, radius: 6), "slab:low": SlabZone(center: .zero, radius: 6)]
        var r = BoardBuildRequest(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [], mode: .file)
        r.offsets = BoardLayout.baseFileOffsets(repo: repo, baseByFile: baseOf, slabZones: zones) ?? [:]
        r.platesActive = true; r.baseOf = baseOf; r.slabZones = zones
        r.elevations = Dictionary(uniqueKeysWithValues: files.filter { $0.path.hasPrefix("up/") }.map { ($0.path, lift) })
        r.importsByFile = Dictionary(uniqueKeysWithValues: files.map {
            ($0.path, [ImportSpec(module: $0.path.hasPrefix("up/") ? "UIKit" : "Foundation", isExternal: true)])
        })
        return BoardScene.build(r)
    }

    // X-5: by footprint alone, the upper island's packages went to the lower one — a drag left them behind, and the
    // spotlight (C3) folded the wrong ones.
    func testEachIslandOwnsThePackagesHangingUnderIt() throws {
        let b = board()
        func owner(_ module: String) -> [String?] {
            b.picks.indices.compactMap { i -> String?? in
                if case .package(let m, _, _) = b.picks[i].target, m == module { return .some(b.pickIsland[i]) }
                return nil
            }
        }
        XCTAssertFalse(owner("UIKit").isEmpty, "the fixture hangs UIKit under the upper island")
        XCTAssertEqual(Set(owner("UIKit")), ["slab:up"], "the upper island's package is the upper island's")
        XCTAssertEqual(Set(owner("Foundation")), ["slab:low"])
    }

    // MARK: C4 — islands have a real height range (X-1)

    /// "low" files are 200 lines (2 units tall); "up" files import a package (6 below their plate).
    @MainActor private func model(imports: Bool = true) -> (AppModel, low: String, up: String) {
        let m = AppModel(defaults: ephemeralDefaults("stacked"), autoLoadOnInit: false, liveWatcher: false)
        var files: [FileEntry] = []
        for d in ["low", "up"] { for i in 0..<4 { files.append(FileEntry(path: "\(d)/F\(i).swift", loc: 200, bytes: 400)) } }
        m.repo = RepoModel(root: "/r", files: files)
        m.functionsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.importsByFile = imports ? Dictionary(uniqueKeysWithValues: (0..<4).map { ("up/F\($0).swift", [ImportSpec(module: "UIKit", isExternal: true)]) }) : [:]
        m.setBasesMode(true)
        let low = m.createSlab(name: "Domain", rule: GroupRule(under: "low")), up = m.createSlab(name: "Application", rule: GroupRule(under: "up"))
        m.setSlabCenter(low, x: 0, z: 0); m.setSlabCenter(up, x: 0, z: 0)   // both placed, one right over the other
        return (m, low, up)
    }

    @MainActor func testAnUpperIslandsPackagesInTheBuildingsBelowAreACollisionAndSaid() throws {
        let (m, low, up) = model()
        m.movePlate(up, dx: 0, dy: 7, dz: 0)   // packages hang 6 below: down to 1, inside Domain's 2-tall buildings
        let hits = m.placedCollisions()
        XCTAssertEqual(hits.count, 1, "4+ apart in height used to count as clear (X-1)")
        let c = try XCTUnwrap(hits.first)
        XCTAssertEqual(c.upper, up)
        XCTAssertEqual(c.into, 1, accuracy: 0.01, "2 tall, packages down to 1")
        XCTAssertEqual(m.collisionText(c), "“Application”'s packages reach into “Domain”'s buildings by 1.0")
        let r = AppActions(model: m).movePlate(up, 0, 0, 0)
        XCTAssertTrue(r.contains("packages reach into “Domain”'s buildings"), r)

        m.movePlate(up, dx: 0, dy: 13, dz: 0)   // at 20: clear by far
        XCTAssertTrue(m.placedCollisions().isEmpty)
        XCTAssertNotEqual(low, up)
    }

    @MainActor func testWithoutPackagesOrWithTheUndergroundOffTheSameStackIsClear() {
        let (m, _, up) = model(imports: false)
        m.movePlate(up, dx: 0, dy: 7, dz: 0)
        XCTAssertTrue(m.placedCollisions().isEmpty, "no packages: only the plate reaches down, 0.32 — well over 2-tall buildings")
        let (n, _, up2) = model()
        n.movePlate(up2, dx: 0, dy: 7, dz: 0)
        n.setTierVisible(.underground, false)
        XCTAssertTrue(n.placedCollisions().isEmpty, "the underground off: its packages aren't there")
    }

    @MainActor func testListIslandsSaysHowFarEachReaches() throws {
        let (m, low, up) = model()
        m.movePlate(up, dx: 0, dy: 7, dz: 0)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(AppActions(model: m).listIslands().utf8)) as? [String: Any])
        let islands = try XCTUnwrap(json["islands"] as? [[String: Any]])
        let a = try XCTUnwrap(islands.first { $0["id"] as? String == up }), d = try XCTUnwrap(islands.first { $0["id"] as? String == low })
        let ar = try XCTUnwrap(a["reach"] as? [String: Any]), dr = try XCTUnwrap(d["reach"] as? [String: Any])
        XCTAssertEqual(ar["bottom"] as? Double, 1); XCTAssertEqual(ar["below"] as? String, "packages")
        XCTAssertEqual(dr["top"] as? Double, 2); XCTAssertEqual(dr["below"] as? String, "plate")
        XCTAssertEqual((a["collisions"] as? [String])?.first, "“Application”'s packages reach into “Domain”'s buildings by 1.0")
    }

    func testAnUnplacedIslandMovesOffWhatItsRangeMeets() {
        let disc = IslandSeparation.Disc(center: .zero, radius: 5)
        let low = IslandSeparation.Reach(below: 0.32, above: 2, packages: false)
        let up = IslandSeparation.Reach(below: 6, above: 2, packages: true)
        let near = IslandSeparation.settle3D([disc, disc], heights: [0, 7], reaches: [low, up], fixed: [true, false])
        XCTAssertNotEqual(near[1], .zero, "its packages would stand in the buildings below: it moves off")
        let far = IslandSeparation.settle3D([disc, disc], heights: [0, 20], reaches: [low, up], fixed: [true, false])
        XCTAssertEqual(far[1], .zero, "well clear above: it stays")
        XCTAssertGreaterThan(IslandSeparation.heightOverlap(0, low, 7, up), 0)
        XCTAssertLessThan(IslandSeparation.heightOverlap(0, low, 9, up), 0)
    }

    func testRaisingSnapsJustClearOfTheIslandBelow() {
        let below = IslandGeometry(center: SIMD3(0, 0, 0), minX: -5, maxX: 5, minZ: -5, maxZ: 5)
        let aside = IslandGeometry(center: SIMD3(40, 0, 0), minX: 35, maxX: 45, minZ: -5, maxZ: 5)
        let mine = IslandGeometry(center: SIMD3(1, 3, 0), minX: -4, maxX: 6, minZ: -5, maxZ: 5)
        let r = IslandSeparation.Reach(below: 6, above: 3, packages: true)
        let lines = IslandHands.clearHeights(mine: mine, reach: r, others: [
            (name: "Domain", geometry: below, reach: .init(below: 0.32, above: 2, packages: false)),
            (name: "Far", geometry: aside, reach: .plate),
        ])
        XCTAssertEqual(lines.map(\.name), ["just clear above “Domain”", "just clear below “Domain”"], "only what it stands over")
        XCTAssertEqual(lines[0].center.y, 8.5, accuracy: 1e-4, "Domain's 2-tall buildings + its 6-deep packages + a hair")
        // …and the hand snaps to it within reach, naming it.
        let s = IslandHands.snap(delta: SIMD3(0, 5.3, 0), from: mine.center, others: lines, axes: SIMD3(0, 1, 0))
        XCTAssertEqual(mine.center.y + s.delta.y, 8.5, accuracy: 1e-4)
        XCTAssertEqual(s.aligned.first?.name, "just clear above “Domain”")
    }
}
