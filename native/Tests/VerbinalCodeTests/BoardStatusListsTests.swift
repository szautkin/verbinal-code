// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import TestSupport
@testable import VerbinalCode

/// Phase E (spec C, D): the status pills open what they count, and the board's key says only what is on now.
@MainActor
final class BoardStatusListsTests: XCTestCase {
    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("status"), autoLoadOnInit: false, liveWatcher: false)
        let paths = ["domain/Model.swift", "domain/Rules.swift", "ui/View.swift", "ui/Panel.swift"]
        m.repo = RepoModel(root: "/r", files: paths.map { FileEntry(path: $0, loc: 80, bytes: 800) })
        func fn(_ p: String, _ n: String, _ line: Int) -> FunctionSymbol {
            FunctionSymbol(name: n, filePath: p, startLine: line, endLine: line + 10, kind: .impure, isAsync: false, isExported: true)
        }
        let load = fn("domain/Model.swift", "load", 12), render = fn("ui/View.swift", "render", 3)
        m.functionsByFile = ["domain/Model.swift": [load], "ui/View.swift": [render]]
        m.importsByFile = [:]; m.externalRefs = []
        m.callEdges = [CallEdge(fromID: load.id, toID: render.id)]
        m.setBasesMode(true)
        return m
    }

    // E1
    func testTheSelectionListsItsFilesAndFunctions() {
        let m = model()
        let load = m.functionsByFile["domain/Model.swift"]![0]
        m.selection = [NodeID.file("ui/View.swift"), NodeID.function(load.id)]
        let rows = SelectionList.rows(m)
        XCTAssertEqual(rows.map(\.name), ["load()", "View.swift"], "by path")
        XCTAssertEqual(rows[0].place, "Model.swift", "a function says its file")
        XCTAssertEqual(rows[0].line, 12, "and opens at its line")
        XCTAssertEqual(rows[1].place, "ui", "a file says its folder")
    }

    // E2
    func testTheGitListGroupsFilesByState() {
        let w = GitWorkingState(files: ["b.swift": .unstaged, "a.swift": .unstaged, "n.swift": .untracked, "s.swift": .staged])
        let g = GitChangesList.groups(w)
        XCTAssertEqual(g.map(\.change), [.unstaged, .staged, .untracked])
        XCTAssertEqual(g[0].files, ["a.swift", "b.swift"])
    }

    // E3
    func testSlabsOnlySaysWhatIsShownAsWellAsHidden() {
        XCTAssertEqual(HiddenIslandsPill.text(count: 11, slabsOnly: true, files: 333, shown: (12, 310)),
                       "Slabs only · 12 slabs (310 files) · 11 hidden (333 files)")
        XCTAssertEqual(HiddenIslandsPill.text(count: 1, slabsOnly: false, files: 1), "1 island hidden (1 file)")
        let m = model()
        _ = m.createSlab(name: "Domain", rule: GroupRule(under: "domain"))
        m.setSlabsOnly(true)
        XCTAssertEqual(m.shownSlabCounts.slabs, 1); XCTAssertEqual(m.shownSlabCounts.files, 2)
    }

    // E4
    func testTheKeySaysOnlyWhatIsOn() throws {
        let m = model()
        XCTAssertEqual(m.boardKeyEntries().map(\.id), ["link:core", "link:out", "link:side"],
                       "island links shown, no rules: their colours are the inferred layering")
        let d = m.createSlab(name: "Domain", rule: GroupRule(under: "domain")), u = m.createSlab(name: "UI", rule: GroupRule(under: "ui"))
        m.setIslandTags(d, ["domain"]); m.setIslandTags(u, ["ui"])
        _ = AppActions(model: m).setDependencyRules(["rules": [["from": "tag:domain", "to": "tag:ui", "allow": false]]])
        XCTAssertEqual(m.boardKeyEntries().filter { $0.id.hasPrefix("link:") }.map(\.means),
                       ["breaks a dependency rule", "a rule allows it", "no rule covers it"], "rules: their verdicts")
        XCTAssertFalse(m.boardKeyEntries().contains { $0.id.hasPrefix("height:") }, "one floor: no heights to explain")
        m.movePlate(u, dx: 0, dy: 12, dz: 0)
        let heights = m.boardKeyEntries().filter { $0.id.hasPrefix("height:") }
        XCTAssertEqual(heights.first?.label, "height 12")
        XCTAssertEqual(heights.first?.means, "ui", "what stands there: the tags its islands share")
        m.showLinks = false
        XCTAssertFalse(m.boardKeyEntries().contains { $0.id.hasPrefix("link:") }, "links off: nothing to say about them")
        let view = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(AppActions(model: m).currentView().utf8)) as? [String: Any])
        XCTAssertEqual((view["key"] as? [[String: Any]])?.first?["mark"] as? String, "height 12", "an assistant reads the same key")
    }

    // QA4-03: every height wore the same dot; each now has its own stepped mark and says where it sits.
    func testEachHeightHasItsOwnMarkAndSaysWhereItSits() throws {
        let m = model()
        let d = m.createSlab(name: "Domain", rule: GroupRule(under: "domain")), u = m.createSlab(name: "UI", rule: GroupRule(under: "ui"))
        m.movePlate(u, dx: 0, dy: 24, dz: 0)
        m.movePlate(d, dx: 0, dy: 12, dz: 0)
        let heights = m.boardKeyEntries().filter { $0.id.hasPrefix("height:") }
        XCTAssertEqual(heights.map(\.label), ["height 24", "height 12"], "the top first")
        XCTAssertEqual(heights.map(\.mark), [.tier(level: 0, of: 2), .tier(level: 1, of: 2)])
        XCTAssertEqual(Set(heights.map(\.mark)).count, 2, "no two alike")
        XCTAssertEqual(heights.map(\.tierWords), ["top of 2", "bottom of 2"])
        let three = BoardKeyEntry(id: "h", mark: .tier(level: 1, of: 3), color: .zero, label: "height 12", means: "")
        XCTAssertEqual(three.tierWords, "2nd of 3 from the top")
        let view = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(AppActions(model: m).currentView().utf8)) as? [String: Any])
        XCTAssertEqual((view["key"] as? [[String: Any]])?.first?["tier"] as? String, "top of 2")
    }

    func testAWalkThroughAddsItsMarks() {
        let m = model()
        _ = AppActions(model: m).presentCodeFlow(["title": "t", "steps": [["title": "1", "focus": "file:ui/View.swift",
            "flow": [["from": "file:domain/Model.swift", "to": "file:ui/View.swift", "label": "calls"]]]]])
        let ids = m.boardKeyEntries().map(\.id)
        XCTAssertTrue(ids.contains("flow:hop") && ids.contains("flow:faded"), "\(ids)")
    }
}
