import XCTest
import TestSupport
@testable import VerbinalCode

/// C7: any architecture's rules, declared — tags and selectors, first match decides, breaks named with their files.
@MainActor
final class DependencyRulesTests: XCTestCase {
    /// domain/Model.swift calls ui/View.swift (a layering break); ui/View.swift calls domain/Model.swift (fine).
    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("rules"), autoLoadOnInit: false, liveWatcher: false)
        let paths = ["domain/Model.swift", "domain/Rules.swift", "ui/View.swift", "ui/Panel.swift", "app/Controller.swift"]
        m.repo = RepoModel(root: "/r", files: paths.map { FileEntry(path: $0, loc: 80, bytes: 800) })
        func fn(_ p: String, _ n: String) -> FunctionSymbol {
            FunctionSymbol(name: n, filePath: p, startLine: 1, endLine: 20, kind: .impure, isAsync: false, isExported: true)
        }
        let model = fn("domain/Model.swift", "load"), view = fn("ui/View.swift", "render"), ctl = fn("app/Controller.swift", "run")
        let rules = fn("domain/Rules.swift", "check"), panel = fn("ui/Panel.swift", "draw")
        m.functionsByFile = Dictionary(grouping: [model, view, ctl, rules, panel], by: \.filePath)
        m.importsByFile = [:]; m.externalRefs = []
        m.callEdges = [CallEdge(fromID: model.id, toID: view.id),   // domain → ui: breaks layering
                       CallEdge(fromID: view.id, toID: model.id),   // ui → domain: fine
                       CallEdge(fromID: ctl.id, toID: model.id), CallEdge(fromID: rules.id, toID: model.id),
                       CallEdge(fromID: panel.id, toID: view.id)]
        m.setBasesMode(true)
        let d = m.createSlab(name: "Domain", rule: GroupRule(under: "domain")), u = m.createSlab(name: "UI", rule: GroupRule(under: "ui"))
        m.setIslandTags(d, ["domain"]); m.setIslandTags(u, ["ui"])
        return m
    }
    private func slab(_ m: AppModel, _ name: String) -> String { m.overlay.slabs.first { $0.name == name }!.id }

    // B1: an island's name pill says its name, files, lines and whether it reaches where a rule forbids.
    func testThePillSaysWhatTheIslandIsAndWhetherItBreaksARule() throws {
        let m = model()
        _ = AppActions(model: m).setDependencyRules(["rules": [["from": "tag:domain", "to": "tag:ui", "allow": false]]])
        let info = m.islandPillInfo()
        let domain = try XCTUnwrap(info[slab(m, "Domain")]), ui = try XCTUnwrap(info[slab(m, "UI")])
        XCTAssertEqual(domain.name, "Domain"); XCTAssertEqual(domain.files, 2); XCTAssertEqual(domain.loc, 160)
        XCTAssertTrue(domain.breaks, "domain → ui breaks the rule: the domain's pill gets the red mark")
        XCTAssertFalse(ui.breaks, "the island depended on hasn't broken anything")
        XCTAssertEqual(Set(info.keys), Set(m.islandKeys), "a pill's words for every island on the board")
    }

    // QA3-03: one row per call repeated a file pair a dozen times, and the 50-row cap then left real pairs out.
    func testEachFilePairIsListedOnceWithItsCount() throws {
        let m = model()
        func fn(_ p: String, _ n: String) -> FunctionSymbol {
            FunctionSymbol(name: n, filePath: p, startLine: 1, endLine: 20, kind: .impure, isAsync: false, isExported: true)
        }
        // Three more domain functions calling into the UI: two from Model.swift → View.swift, one Rules.swift → Panel.swift.
        let extra = [fn("domain/Model.swift", "save"), fn("domain/Model.swift", "sync"), fn("domain/Rules.swift", "warn")]
        for f in extra { m.functionsByFile[f.filePath, default: []].append(f) }
        let view = m.functionsByFile["ui/View.swift"]![0], panel = m.functionsByFile["ui/Panel.swift"]![0]
        m.callEdges += [CallEdge(fromID: extra[0].id, toID: view.id), CallEdge(fromID: extra[1].id, toID: view.id),
                        CallEdge(fromID: extra[2].id, toID: panel.id)]
        _ = AppActions(model: m).setDependencyRules(["rules": [["from": "tag:domain", "to": "tag:ui", "allow": false]]])
        let b = try XCTUnwrap(m.ruleBreaks().first)
        XCTAssertEqual(b.files.map { "\($0.from)→\($0.to)" }, ["domain/Model.swift→ui/View.swift", "domain/Rules.swift→ui/Panel.swift"],
                       "each pair once, heaviest first")
        XCTAssertEqual(b.files.map(\.edges), [3, 1])
        XCTAssertEqual(b.edgeCount, 4)
        XCTAssertEqual(IslandRuleBreaks.pairs(b, word: m.fileLinkWord), "2 file pairs · 4 calls")
        let check = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(AppActions(model: m).checkDependencies().utf8)) as? [String: Any])
        let first = try XCTUnwrap((check["breaks"] as? [[String: Any]])?.first)
        XCTAssertEqual((first["files"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(first["calls"] as? Int, 4)
    }

    func testALayeringBreakIsRedAndNamedWithItsFiles() throws {
        let m = model()
        XCTAssertTrue(m.effectivePartition.links.contains { $0.from == slab(m, "Domain") && $0.to == slab(m, "UI") }, "the fixture has the link")
        let r = AppActions(model: m).setDependencyRules(["rules": [["from": "tag:domain", "to": "tag:ui", "allow": false, "why": "the core never knows the UI"]]])
        XCTAssertFalse(r.hasPrefix(ToolOutcome.fail("")), r)
        let v = m.islandLinkVerdicts()
        XCTAssertEqual(v[slab(m, "Domain") + "\t" + slab(m, "UI")], -1, "domain → ui breaks the rule")
        XCTAssertEqual(v[slab(m, "UI") + "\t" + slab(m, "Domain")], 0, "the reverse is no rule's concern")
        let check = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(AppActions(model: m).checkDependencies().utf8)) as? [String: Any])
        let first = try XCTUnwrap((check["breaks"] as? [[String: Any]])?.first)
        let files = try XCTUnwrap(first["files"] as? [[String: Any]])
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files[0]["from"] as? String, "domain/Model.swift")
        XCTAssertEqual(files[0]["to"] as? String, "ui/View.swift")
        XCTAssertEqual(files[0]["calls"] as? Int, 1)
        XCTAssertEqual(first["pairs"] as? Int, 1)
        XCTAssertEqual(first["why"] as? String, "the core never knows the UI")
        m.selectRuleBreakFiles()
        XCTAssertEqual(m.selection, [NodeID.file("domain/Model.swift")])
    }

    func testDefaultDenyWithOneAllowLeavesOnlyThatPair() {
        let m = model()
        _ = AppActions(model: m).setDependencyRules(["rules": [["from": "UI", "to": "Domain", "allow": true]], "default": "deny"])
        let v = m.islandLinkVerdicts()
        XCTAssertEqual(v[slab(m, "UI") + "\t" + slab(m, "Domain")], 1, "allowed by name — stored as its id")
        XCTAssertEqual(m.overlay.dependencyRules.rules.first?.from, slab(m, "UI"))
        XCTAssertTrue(v.filter { $0.value == -1 }.count >= 1, "everything else breaks")
        XCTAssertFalse(v.contains { $0.key == slab(m, "UI") + "\t" + slab(m, "Domain") && $0.value == -1 })
    }

    func testNoRulesKeepTheInferredColouringByteForByte() {
        let m = model()
        XCTAssertTrue(m.islandLinkVerdicts().isEmpty)
        var r = m.geometryBuildRequest()!; r.baseLinks = m.baseLinksForBuild
        let a = BoardScene.build(r)
        r.linkVerdicts = [:]
        let b = BoardScene.build(r)
        XCTAssertEqual(a.segments.map { "\($0.a)\($0.b)\($0.color)" }, b.segments.map { "\($0.a)\($0.b)\($0.color)" })
    }

    func testBadRulesChangeNothing() {
        let m = model()
        let a = AppActions(model: m)
        for bad: [String: Any] in [["rules": [["from": "Nowhere", "to": "*", "allow": false]]],
                                   ["rules": [["from": "*", "to": "*"]]],
                                   ["rules": [["from": "*", "to": "*", "allow": false, "because": "x"]]],
                                   ["rules": [], "default": "sometimes"]] {
            XCTAssertTrue(a.setDependencyRules(bad).hasPrefix(ToolOutcome.fail("nothing changed")), "\(bad)")
            XCTAssertTrue(m.overlay.dependencyRules.isEmpty)
        }
    }

    func testFirstMatchDecidesAndSelectorsWork() {
        let set = DependencyRuleSet(rules: [DependencyRule(from: "tag:adapter", to: "tag:port", allow: true),
                                            DependencyRule(from: "tag:adapter", to: "*", allow: false)], defaultAllow: true)
        let adapter = (key: "slab:a", name: "Adapters", tags: ["adapter"]), port = (key: "slab:p", name: "Ports", tags: ["port"])
        let core = (key: "base:core", name: "core", tags: [String]())
        XCTAssertEqual(set.verdict(from: adapter, to: port).verdict, .allowed, "the first match decides")
        XCTAssertEqual(set.verdict(from: adapter, to: core).verdict, .breaks)
        XCTAssertEqual(set.verdict(from: core, to: port).verdict, .uncovered)
        XCTAssertTrue(DependencyRuleSet.matches("kind:base", key: "base:x", name: "x", tags: []))
        XCTAssertFalse(DependencyRuleSet.matches("kind:slab", key: "base:x", name: "x", tags: []))
    }

    func testRulesAreSavedWithTheLayout() throws {
        var o = SceneOverlay()
        o.dependencyRules = DependencyRuleSet(rules: [DependencyRule(from: "tag:a", to: "tag:b", allow: false, why: "w")], defaultAllow: false)
        XCTAssertEqual(o.writtenVersion, 2)
        XCTAssertEqual(try JSONDecoder().decode(SceneOverlay.self, from: JSONEncoder().encode(o)).dependencyRules, o.dependencyRules)
    }
}
