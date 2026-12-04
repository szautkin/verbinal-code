// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import SwiftUI
import AppKit
import TestSupport
@testable import VerbinalCode

/// D2 (spec B): one card for every island — the hovered one brief, the pinned one everything, and it fits the board.
@MainActor
final class IslandCardTests: XCTestCase {
    private func model() -> (AppModel, slab: String, base: String) {
        let m = AppModel(defaults: ephemeralDefaults("card"), autoLoadOnInit: false, liveWatcher: false)
        let paths = (0..<8).map { "domain/M\($0).swift" } + (0..<6).map { "ui/V\($0).swift" }
        m.repo = RepoModel(root: "/r", files: paths.map { FileEntry(path: $0, loc: 120, bytes: 800) })
        func fn(_ p: String) -> FunctionSymbol {
            FunctionSymbol(name: "f" + (p as NSString).lastPathComponent.dropLast(6), filePath: p, startLine: 1, endLine: 20,
                           kind: .impure, isAsync: false, isExported: true)
        }
        let fns = paths.map(fn)
        m.functionsByFile = Dictionary(grouping: fns, by: \.filePath)
        m.importsByFile = [:]; m.externalRefs = []
        m.callEdges = (0..<5).map { CallEdge(fromID: fns[$0].id, toID: fns[8 + $0].id) }   // domain → ui
        m.setBasesMode(true)
        let d = m.createSlab(name: "Domain", rule: GroupRule(under: "domain"))
        m.setIslandTags(d, ["domain"])
        let base = m.islandKeys.first { !$0.isSlabKey }!
        m.setIslandTags(base, ["ui"])
        _ = AppActions(model: m).setDependencyRules(["rules": [["from": "tag:domain", "to": "tag:ui", "allow": false, "why": "the core never draws"]]])
        return (m, d, base)
    }

    private func hostedHeight(_ v: some View) -> CGFloat {
        let host = NSHostingView(rootView: v.preferredColorScheme(.dark))
        return host.fittingSize.height
    }

    func testThePinnedCardShowsMoreThanTheHoveredOneAndFitsTheBoard() {
        let (m, d, _) = model()
        let brief = hostedHeight(IslandCard(model: m, key: d, pinned: false))
        let full = hostedHeight(IslandCard(model: m, key: d, pinned: true))
        XCTAssertGreaterThan(brief, 40, "the hover card has its header and numbers")
        XCTAssertGreaterThan(full, brief + 60, "pinned: landmarks, connections and actions too")
        XCTAssertLessThan(full, 600, "it fits a board's height")
    }

    func testABaseAndASlabGetTheSameCard() {
        let (m, d, base) = model()
        XCTAssertEqual(m.cachedIslandSummary(d)?.kind, "slab")
        XCTAssertEqual(m.cachedIslandSummary(base)?.kind, "base")
        XCTAssertGreaterThan(hostedHeight(IslandCard(model: m, key: base, pinned: true)), 100)
    }

    func testExplainNamesItsRulesAndTheBriefCarriesTheFacts() throws {
        let (m, d, _) = model()
        let rules = m.rulesNaming(d)
        XCTAssertEqual(rules.map(\.why), ["the core never draws"], "the rule over its tag")
        let s = try XCTUnwrap(m.islandSummary(d))
        let brief = m.islandBrief(s)
        XCTAssertTrue(brief.hasPrefix("Explain the island “Domain” (\(d))"), brief)
        XCTAssertTrue(brief.contains("(breaks a rule)"), brief)
        XCTAssertTrue(brief.contains("list_islands(ids: [\"\(d)\"], detail: true)"), brief)
        XCTAssertEqual(Set(m.filesOnIsland(d)), Set((0..<8).map { "domain/M\($0).swift" }), "Show files selects these")
    }

    func testTheSummaryIsKeptWhileNothingChanges() {
        let (m, d, _) = model()
        let a = m.cachedIslandSummary(d)
        XCTAssertEqual(m.cachedIslandSummary(d), a)
        m.setIslandCaption(d, "the rules of the game")
        XCTAssertEqual(m.cachedIslandSummary(d)?.purpose, "the rules of the game", "a change shows at once")
    }
}
