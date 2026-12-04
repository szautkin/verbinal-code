// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import TestSupport
@testable import VerbinalCode

/// QA3-01: one way to name an island — tools, walk-through ids and hop ends alike — islands on the board first.
@MainActor
final class IslandLookupTests: XCTestCase {
    private var root: String!
    override func setUp() async throws {
        root = try TempDir.make("verbinal-lookup-")
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root!) }
    }
    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("lookup"),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: root + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: root, name: "lookup")
        m.repo = RepoModel(root: root, files: ["a/A.swift", "a/A2.swift", "b/B.swift"].map { FileEntry(path: $0, loc: 40, bytes: 400) })
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        return m
    }
    private func slab(_ m: AppModel, _ name: String, under: String) -> String {
        _ = AppActions(model: m).createSlab(name, nil, nil, [under], nil, nil, nil)
        return m.overlay.slabs.last { $0.name == name }!.id
    }

    func testAWalkThroughsSlabWinsOverTheOneItSetAside() {
        // The QA scene has a saved "Analysis"; the flow makes its own "Analysis" and places it by name.
        let m = model()
        let saved = slab(m, "Analysis", under: "a")
        let flow: [String: Any] = [
            "title": "Clean Architecture",
            "lens": ["slabs": [["name": "Analysis", "under": "a"]],
                     "changes": [["tool": "set_island", "args": ["id": "Analysis", "y": 12]]]],
            "steps": [["title": "1", "focus": "slab:Analysis", "flow": [["from": "slab:Analysis", "to": "file:b/B.swift"]]]],
        ]
        let a = AppActions(model: m)
        let r = a.presentCodeFlow(flow)
        XCTAssertFalse(ToolOutcome.isFailure(r), r)
        let mine = m.overlay.slabs.first { $0.name == "Analysis" && $0.id != saved }!.id
        XCTAssertEqual(m.islandLift(mine), 12, "lens.changes raised the view's slab")
        XCTAssertEqual(m.islandLift(saved), 0, "…not the one set aside")
        XCTAssertEqual(a.islandKey("slab:Analysis"), mine, "the step's focus and hop end aim at the island on the board")
        XCTAssertEqual(Set(a.files(of: "slab:Analysis")), ["a/A.swift", "a/A2.swift"])
        _ = a.endCodeFlow(keep: false)
        XCTAssertEqual(m.resolveIsland("Analysis"), .key(saved), "after Exit the saved one is the only one")
    }

    func testTwoOnTheBoardWithOneNameStillFailAndNameBoth() {
        let m = model()
        let x = slab(m, "Twin", under: "a"), y = slab(m, "Twin", under: "b")
        XCTAssertEqual(m.resolveIsland("Twin"), .ambiguous([x, y].sorted()))
        guard case .error(let why) = AppActions(model: m).resolveIslandKey("slab:Twin") else { return XCTFail("should fail") }
        XCTAssertTrue(why.contains(x) && why.contains(y), why)
        XCTAssertNil(AppActions(model: m).islandKey("slab:Twin"), "a walk-through id that names two islands names none")
    }

    func testASlabThatIsOffAnswersOnlyWhenNothingOnTheBoardHasTheName() {
        let m = model()
        let off = slab(m, "Parked", under: "a")
        m.setSlabEnabled(off, false)
        XCTAssertEqual(m.resolveIsland("Parked"), .key(off))
        let on = slab(m, "Parked", under: "b")
        XCTAssertEqual(m.resolveIsland("Parked"), .key(on))
    }

    func testAnExactNameBeatsOneThatDiffersInCase() {
        let m = model()
        let lower = slab(m, "core", under: "a"), upper = slab(m, "Core", under: "b")
        XCTAssertEqual(m.resolveIsland("Core"), .key(upper))
        XCTAssertEqual(m.resolveIsland("core"), .key(lower))
        XCTAssertEqual(m.resolveIsland("CORE"), .ambiguous([lower, upper].sorted()))
    }

    func testAPrefixSaysWhichKind() {
        let m = model()
        let s = slab(m, "b", under: "a")   // a slab named like the base folder "b"
        XCTAssertEqual(m.resolveIsland("slab:b"), .key(s))
        guard case .key(let base) = m.resolveIsland("base:b") else { return XCTFail("base:b names the base") }
        XCTAssertTrue(base.hasPrefix("base:"), base)
        XCTAssertEqual(m.resolveIsland(s), .key(s), "an id is itself")
        XCTAssertEqual(m.resolveIsland("nowhere"), .unknown)
    }
}
