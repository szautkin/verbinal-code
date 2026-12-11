// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import TestSupport
@testable import VerbinalCode

/// "Suggest from This Repository's Code…": islands become parts bound to their folders, with a role guessed from
/// their names and files; links become wires the way the code depends; tests, docs and loose root files stay out.
@MainActor
final class BlueprintSuggesterTests: XCTestCase {

    private func base(_ name: String, _ root: String?, _ files: [String], loc: Int, hub: Bool = false) -> Base {
        Base(id: "base:\(root ?? "·root")", name: name, rootPath: root, files: files, loc: loc, isHub: hub,
             origin: root == nil ? .rootCatchAll : .topLevel)
    }

    /// A small web shop: a React front end, an API, migrations, an infrastructure layer, the core, tests and docs.
    private var shop: BasePartition {
        let bases = [
            base("web", "web", ["web/App.tsx", "web/Cart.tsx", "web/index.css", "web/api.ts"], loc: 4_000),
            base("Shop.Api", "src/Shop.Api", ["src/Shop.Api/OrdersController.cs", "src/Shop.Api/Program.cs"], loc: 3_000),
            base("Migrations", "src/Migrations", ["src/Migrations/001_init.sql", "src/Migrations/002_orders.sql"], loc: 2_000),
            base("Shop.Infrastructure", "src/Shop.Infrastructure", ["src/Shop.Infrastructure/PaymentClient.cs"], loc: 1_500),
            base("Shop.Core", "src/Shop.Core", ["src/Shop.Core/Order.cs", "src/Shop.Core/Pricing.cs"], loc: 2_500, hub: true),
            base("tests", "tests", ["tests/OrdersTests.cs"], loc: 900),
            base("docs", "docs", ["docs/README.md"], loc: 100),
            base("·root", nil, ["README.md", "package.json"], loc: 50),
        ]
        let links = [
            BaseLink(from: "base:web", to: "base:src/Shop.Api", weight: 6),
            BaseLink(from: "base:src/Shop.Api", to: "base:src/Shop.Core", weight: 9),
            BaseLink(from: "base:src/Shop.Core", to: "base:src/Shop.Api", weight: 2),          // the lighter way back: dropped
            BaseLink(from: "base:src/Shop.Infrastructure", to: "base:src/Shop.Core", weight: 4),
            BaseLink(from: "base:src/Shop.Infrastructure", to: "base:src/Migrations", weight: 3),
            BaseLink(from: "base:tests", to: "base:src/Shop.Api", weight: 7),                 // tests are left out
        ]
        return BasePartition(bases: bases, links: links, baseByFile: [:])
    }

    func testIslandsBecomePartsBoundToTheirFoldersWithGuessedRoles() {
        let d = BlueprintSuggester.suggest(shop)
        let roles = Dictionary(uniqueKeysWithValues: d.parts.map { ($0.name, $0.role) })
        XCTAssertEqual(roles, ["web": "view", "Shop.Api": "entry", "Migrations": "store",
                               "Shop.Infrastructure": "external", "Shop.Core": "process"])
        XCTAssertEqual(d.parts.first?.name, "web", "largest first")
        XCTAssertEqual(d.parts.first { $0.name == "Shop.Api" }?.boundPaths, ["src/Shop.Api"])
        XCTAssertTrue(d.parts.first { $0.name == "web" }?.reason.contains("UI files") ?? false)
        XCTAssertEqual(Set(d.leftOut.map(\.name)), ["tests", "docs", "·root"])
        XCTAssertEqual(d.leftOut.first { $0.name == "tests" }?.why, "tests")
    }

    func testWiresFollowTheHeavierDependencyBetweenKeptParts() {
        let d = BlueprintSuggester.suggest(shop)
        let wires = Set(d.wires.map { "\($0.from)→\($0.to)" })
        XCTAssertEqual(wires, ["web→shop_api", "shop_api→shop_core",
                               "shop_infrastructure→shop_core", "shop_infrastructure→migrations"])
    }

    func testEachPartKeepsItsHeaviestThreeWires() {
        var bases = [base("hub", "hub", ["hub/a.swift"], loc: 10)]
        var links: [BaseLink] = []
        for i in 1...5 {
            bases.append(base("lib\(i)", "lib\(i)", ["lib\(i)/a.swift"], loc: 10))
            links.append(BaseLink(from: "base:hub", to: "base:lib\(i)", weight: i))
        }
        let d = BlueprintSuggester.suggest(BasePartition(bases: bases, links: links, baseByFile: [:]))
        XCTAssertEqual(d.wires.map(\.to), ["lib3", "lib4", "lib5"])
    }

    func testNoMoreThanTheLargestIslandsBecomeParts() {
        let bases = (1...30).map { base("m\($0)", "m\($0)", ["m\($0)/a.swift"], loc: $0) }
        let d = BlueprintSuggester.suggest(BasePartition(bases: bases, links: [], baseByFile: [:]))
        XCTAssertEqual(d.parts.count, BlueprintSuggester.maxParts)
        XCTAssertEqual(d.parts.first?.name, "m30")
        XCTAssertEqual(d.leftOut.count, 30 - BlueprintSuggester.maxParts)
    }

    func testTheSameIslandsAlwaysGiveTheSameDraft() {
        XCTAssertEqual(BlueprintSuggester.suggest(shop), BlueprintSuggester.suggest(shop))
    }

    func testPartIDsAreValidSlugsAndUnique() {
        var taken: Set<String> = []
        let ids = ["Shop.Api", "shop-api", "3d", "__init__", "Ünïcode"].map { BlueprintSuggester.uniqueSlug($0, taken: &taken) }
        XCTAssertEqual(ids[0], "shop_api")
        XCTAssertEqual(ids[1], "shop_api_2")
        XCTAssertEqual(ids[2], "part_3d")
        XCTAssertEqual(Set(ids).count, ids.count)
        for id in ids { XCTAssertTrue(BlueprintGraph.isSlug(id), id) }
    }

    func testWordsSplitPunctuationAndCamelCase() {
        XCTAssertEqual(BlueprintSuggester.words("Ugw.Infrastructure ApiClients/web_ui"), ["ugw", "infrastructure", "api", "clients", "web", "ui"])
    }

    func testTheGraphKeepsTheTickedPartsInTheirChosenRoles() {
        let d = BlueprintSuggester.suggest(shop)
        let kept: Set = ["web", "shop_api", "shop_core"]
        let g = BlueprintSuggester.graph(d, keeping: kept, roles: ["shop_core": "decision"], project: BlueprintProjectMeta(name: "shop"))
        XCTAssertEqual(Set(g.nodes.map(\.id)), kept)
        XCTAssertEqual(g.node("shop_core")?.shapeID, "decision", "the person's role wins")
        XCTAssertEqual(g.node("web")?.shapeID, "view")
        XCTAssertEqual(g.node("shop_api")?.boundPaths, ["src/Shop.Api"])
        XCTAssertEqual(Set(g.edges.map(\.id)), ["e_web_shop_api", "e_shop_api_shop_core"], "only wires between kept parts")
        XCTAssertEqual(g.project.name, "shop")
    }

    func testPartsStandOnTheFoundationsOfTheirRoles() {
        let d = BlueprintSuggester.suggest(shop)
        let g = BlueprintSuggester.graph(d, keeping: Set(d.parts.map(\.id)), roles: [:], project: BlueprintProjectMeta(name: "shop"))
        XCTAssertEqual(g.containers.map(\.id), ["frontend", "backend", "data", "integrations"], "in their order")
        XCTAssertEqual(g.containers.first?.color, "#8B5CF6", "Frontend in the View's colour")
        let on = Dictionary(uniqueKeysWithValues: g.nodes.map { ($0.id, $0.container ?? "-") })
        XCTAssertEqual(on, ["web": "frontend", "shop_api": "backend", "shop_core": "backend",
                            "migrations": "data", "shop_infrastructure": "integrations"])
    }

    func testAChangedRoleMovesThePartAndOnlyUsedFoundationsAreMade() {
        let d = BlueprintSuggester.suggest(shop)
        let g = BlueprintSuggester.graph(d, keeping: ["shop_api", "migrations"], roles: ["migrations": "process"],
                                         project: BlueprintProjectMeta(name: "shop"))
        XCTAssertTrue(g.containers.isEmpty, "both parts on Backend: one platform round everything groups nothing")
        XCTAssertTrue(g.nodes.allSatisfy { $0.container == nil })

        let g2 = BlueprintSuggester.graph(d, keeping: ["shop_api", "migrations"], roles: [:], project: BlueprintProjectMeta(name: "shop"))
        XCTAssertEqual(g2.containers.map(\.id), ["backend", "data"])
    }

    func testFoundationsCanBeTurnedOff() {
        let d = BlueprintSuggester.suggest(shop)
        let g = BlueprintSuggester.graph(d, keeping: Set(d.parts.map(\.id)), roles: [:], project: BlueprintProjectMeta(name: "shop"),
                                         grouped: false)
        XCTAssertTrue(g.containers.isEmpty)
        XCTAssertTrue(g.nodes.allSatisfy { $0.container == nil })
    }

    // MARK: the model

    private func model(_ label: String, at dir: String) -> AppModel {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let m = AppModel(defaults: ephemeralDefaults(label),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: dir + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: dir, name: label)
        m.repo = RepoModel(root: dir, files: [FileEntry(path: "web/App.tsx", loc: 12, bytes: 180)])
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.workDidChangeByApp()
        return m
    }

    func testTheReviewedDraftGoesIntoAnEmptyBlueprintOnly() throws {
        let dir = try TempDir.make("verbinal-suggest-")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        let m = model("suggest", at: dir)
        let d = BlueprintSuggester.suggest(shop)

        XCTAssertTrue(m.applySuggestedBlueprint(d, keeping: ["web", "shop_api"], roles: [:]))
        XCTAssertEqual(Set(m.blueprint?.nodes.map(\.id) ?? []), ["web", "shop_api"])
        XCTAssertEqual(BlueprintStore.load(root: dir).graph, m.blueprint, "saved in the repository")
        XCTAssertEqual(m.blueprint?.project.name, (dir as NSString).lastPathComponent)
        XCTAssertEqual(m.blueprint?.containers.map(\.id), ["frontend", "backend"], "on their foundations")

        XCTAssertFalse(m.applySuggestedBlueprint(d, keeping: ["migrations"], roles: [:]), "a blueprint with parts is never replaced")
        XCTAssertEqual(Set(m.blueprint?.nodes.map(\.id) ?? []), ["web", "shop_api"])
        XCTAssertFalse(m.applySuggestedBlueprint(d, keeping: [], roles: [:]))
    }

    func testAFoundationGoesWithItsPartsOrLeavesThemStanding() throws {
        let dir = try TempDir.make("verbinal-suggest-group-")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        let m = model("suggest-group", at: dir)
        let d = BlueprintSuggester.suggest(shop)
        XCTAssertTrue(m.applySuggestedBlueprint(d, keeping: Set(d.parts.map(\.id)), roles: [:]))
        XCTAssertEqual(m.blueprintPartCount(onContainer: "backend"), 2)

        m.removeBlueprintContainer("backend", withParts: true)
        let g = try XCTUnwrap(m.blueprint)
        XCTAssertFalse(g.containers.contains { $0.id == "backend" })
        XCTAssertNil(g.node("shop_api")); XCTAssertNil(g.node("shop_core"))
        XCTAssertTrue(g.edges.allSatisfy { g.node($0.from) != nil && g.node($0.to) != nil }, "no wire left hanging")
        XCTAssertEqual(Set(g.nodes.map(\.id)), ["web", "migrations", "shop_infrastructure"])

        m.removeBlueprintContainer("data")
        XCTAssertEqual(m.blueprint?.node("migrations")?.container, nil, "kept, unassigned")
        XCTAssertNotNil(m.blueprint?.node("migrations"))

        XCTAssertTrue(m.clearBlueprint())
        XCTAssertTrue(m.blueprint?.nodes.isEmpty ?? false)
        XCTAssertTrue(m.blueprint?.containers.isEmpty ?? false)
        XCTAssertTrue(m.applySuggestedBlueprint(d, keeping: ["web", "shop_api"], roles: [:]), "after a clear, a new suggestion goes in")
    }
}
