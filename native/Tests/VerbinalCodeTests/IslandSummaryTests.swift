// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import TestSupport
@testable import VerbinalCode

/// D1 (spec B): one summary explains an island — the card, the pill and list_islands(detail:) read it.
@MainActor
final class IslandSummaryTests: XCTestCase {
    /// Domain: Model.swift (most connected) and Rules.swift, calling each other (a cycle inside); Model calls the UI.
    private func model() -> (AppModel, domain: String, ui: String) {
        let m = AppModel(defaults: ephemeralDefaults("summary"), autoLoadOnInit: false, liveWatcher: false)
        let paths = ["domain/Model.swift", "domain/Rules.swift", "ui/View.swift", "ui/Panel.swift", "app/Controller.swift"]
        m.repo = RepoModel(root: "/r", files: paths.map { FileEntry(path: $0, loc: $0.hasSuffix("Rules.swift") ? 300 : 80, bytes: 800) })
        func fn(_ p: String, _ n: String) -> FunctionSymbol {
            FunctionSymbol(name: n, filePath: p, startLine: 1, endLine: 20, kind: .impure, isAsync: false, isExported: true)
        }
        let model = fn("domain/Model.swift", "load"), rules = fn("domain/Rules.swift", "check"), view = fn("ui/View.swift", "render")
        let ctl = fn("app/Controller.swift", "run"), panel = fn("ui/Panel.swift", "draw")
        m.functionsByFile = Dictionary(grouping: [model, rules, view, ctl, panel], by: \.filePath)
        m.importsByFile = [:]; m.externalRefs = []
        m.callEdges = [CallEdge(fromID: model.id, toID: view.id), CallEdge(fromID: view.id, toID: model.id),
                       CallEdge(fromID: ctl.id, toID: model.id), CallEdge(fromID: rules.id, toID: model.id),
                       CallEdge(fromID: model.id, toID: rules.id), CallEdge(fromID: panel.id, toID: view.id)]
        m.setBasesMode(true)
        let d = m.createSlab(name: "Domain", rule: GroupRule(under: "domain")), u = m.createSlab(name: "UI", rule: GroupRule(under: "ui"))
        m.setIslandTags(d, ["domain"]); m.setIslandTags(u, ["ui"])
        m.setIslandCaption(d, "What the app is about")
        return (m, d, u)
    }

    func testTheSummarySaysWhatTheIslandIsAndWhyAndHowBig() throws {
        let (m, d, _) = model()
        let s = try XCTUnwrap(m.islandSummary(d))
        XCTAssertEqual(s.name, "Domain"); XCTAssertEqual(s.kind, "slab"); XCTAssertEqual(s.tags, ["domain"])
        XCTAssertEqual(s.purpose, "What the app is about", "its caption is its purpose line")
        XCTAssertEqual(s.why, "A slab — it claims everything under “domain”.")
        XCTAssertEqual(s.files, 2); XCTAssertEqual(s.functions, 2); XCTAssertEqual(s.loc, 380)
        XCTAssertEqual(s.cycles, 1, "Model ⇄ Rules, wholly inside")
        XCTAssertEqual(s.landmarks.map(\.path), ["domain/Model.swift", "domain/Rules.swift"], "the most connected first")
        XCTAssertGreaterThan(s.landmarks[0].links, s.landmarks[1].links)
        XCTAssertNil(m.islandSummary("slab:nowhere"))
    }

    func testItsConnectionsCarryTheRulesVerdict() throws {
        let (m, d, u) = model()
        XCTAssertNil(try XCTUnwrap(m.islandSummary(d)).outbound.first?.verdict, "no rules yet: no verdict")
        _ = AppActions(model: m).setDependencyRules(["rules": [["from": "tag:domain", "to": "tag:ui", "allow": false]]])
        let s = try XCTUnwrap(m.islandSummary(d))
        XCTAssertEqual(s.outbound.first { $0.island == u }?.verdict, .breaks)
        XCTAssertEqual(s.breaksOut, 1); XCTAssertEqual(s.breaksIn, 0)
        XCTAssertTrue(s.inbound.contains { $0.island == u && $0.verdict == .uncovered }, "ui → domain: no rule's concern")
        XCTAssertEqual(try XCTUnwrap(m.islandSummary(u)).breaksIn, 1)
    }

    func testItCountsItsFilesByGitState() throws {
        let (m, d, _) = model()
        m.gitWorking = GitWorkingState(files: ["domain/Model.swift": .unstaged, "domain/Rules.swift": .untracked, "ui/View.swift": .staged])
        let s = try XCTUnwrap(m.islandSummary(d))
        XCTAssertEqual(s.git, [.unstaged: 1, .untracked: 1], "its own files only")
    }

    func testListIslandsGivesTheSameFactsToAnAssistant() throws {
        let (m, d, _) = model()
        let r = AppActions(model: m).listIslands(ids: ["Domain"], detail: true)
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(r.utf8)) as? [String: Any])
        let islands = try XCTUnwrap(obj["islands"] as? [[String: Any]])
        XCTAssertEqual(islands.map { $0["id"] as? String }, [d], "only the island asked for")
        let detail = try XCTUnwrap(islands[0]["detail"] as? [String: Any])
        XCTAssertEqual(detail["why"] as? String, "A slab — it claims everything under “domain”.")
        XCTAssertEqual((detail["landmarks"] as? [[String: Any]])?.first?["path"] as? String, "domain/Model.swift")
        XCTAssertEqual(detail["cycles"] as? Int, 1)
        XCTAssertTrue(AppActions(model: m).listIslands(ids: ["Nowhere"]).hasPrefix(ToolOutcome.fail("no island “Nowhere”")))
        XCTAssertNil((try JSONSerialization.jsonObject(with: Data(AppActions(model: m).listIslands().utf8)) as? [String: Any])
            .flatMap { ($0["islands"] as? [[String: Any]])?.first?["detail"] }, "detail only when asked")
    }
}
