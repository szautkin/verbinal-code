import XCTest
@testable import VerbinalCode

/// Phase 2 overlay: groups round-trip through Codable, and effective membership = explicit ∪ rule-matches
/// against the current graph (rule-based membership is what lets a group survive repo changes).
final class SceneOverlayTests: XCTestCase {

    private func sampleGraph() -> CodeGraph {
        let files = [
            FileEntry(path: "app/Main.swift", loc: 100, bytes: 2000),
            FileEntry(path: "app/Util.swift", loc: 40, bytes: 800),
            FileEntry(path: "core/Engine.swift", loc: 200, bytes: 4000),
        ]
        let repo = RepoModel(root: "/tmp/sample", files: files)
        let fnMain = FunctionSymbol(name: "main", filePath: "app/Main.swift", startLine: 1, endLine: 20, kind: .entry, isAsync: false, isExported: true)
        return CodeGraph.build(repo: repo, functionsByFile: ["app/Main.swift": [fnMain]],
                               importsByFile: ["core/Engine.swift": [ImportSpec(module: "Foundation", isExternal: true)]],
                               callEdges: [], externalRefs: [])
    }

    func testCodableRoundTrip() throws {
        var o = SceneOverlay()
        o.groups = [
            BoardGroup(id: "group:1", name: "Domain", members: ["file:app/Main.swift"], rule: GroupRule(under: "app/"), colorHex: "#FF8800"),
            BoardGroup(id: "group:2", name: "Events", rule: GroupRule(kind: .function), collapsed: true),
        ]
        let data = try JSONEncoder().encode(o)
        XCTAssertEqual(try JSONDecoder().decode(SceneOverlay.self, from: data), o)
    }

    func testEffectiveMembersExplicitUnionRule() {
        let g = sampleGraph()
        let group = BoardGroup(id: "group:x", name: "g",
                               members: ["file:core/Engine.swift"],      // explicit
                               rule: GroupRule(under: "app/"))           // + rule
        let members = SceneOverlay().effectiveMembers(of: group, in: g)
        XCTAssertTrue(members.contains("file:core/Engine.swift"))         // explicit
        XCTAssertTrue(members.contains("file:app/Main.swift"))            // rule
        XCTAssertTrue(members.contains("file:app/Util.swift"))           // rule
    }

    func testRuleOnlyGroupMatchesGraph() {
        let g = sampleGraph()
        let funcs = BoardGroup(id: "g", name: "fns", rule: GroupRule(kind: .function))
        XCTAssertEqual(SceneOverlay().effectiveMembers(of: funcs, in: g), ["fn:app/Main.swift#main#1"])
        let importers = BoardGroup(id: "g2", name: "imp", rule: GroupRule(importsModule: "Foundation"))
        XCTAssertEqual(SceneOverlay().effectiveMembers(of: importers, in: g), ["file:core/Engine.swift"])
    }

    func testDecodesOlderSchemaWithDefaults() throws {
        // A group persisted before dx/dz/collapsed existed (only id/name/members) must still load —
        // missing keys default rather than failing the whole overlay (which would drop the user's groups).
        let json = #"{"version":1,"groups":[{"id":"group:1","name":"Old","members":["file:a.swift"]}]}"#
        let o = try JSONDecoder().decode(SceneOverlay.self, from: Data(json.utf8))
        let g = try XCTUnwrap(o.groups.first)
        XCTAssertEqual(g.name, "Old")
        XCTAssertEqual(g.members, ["file:a.swift"])
        XCTAssertEqual(g.dx, 0); XCTAssertEqual(g.dz, 0)
        XCTAssertFalse(g.collapsed); XCTAssertNil(g.rule); XCTAssertNil(g.colorHex)
    }

    func testEmptyRuleContributesNothing() {
        let g = sampleGraph()
        let group = BoardGroup(id: "g", name: "g", members: ["file:app/Main.swift"], rule: GroupRule())
        XCTAssertEqual(SceneOverlay().effectiveMembers(of: group, in: g), ["file:app/Main.swift"])
    }
}
