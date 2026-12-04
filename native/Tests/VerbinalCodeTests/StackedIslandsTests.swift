// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import simd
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
}
