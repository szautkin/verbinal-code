import XCTest
import simd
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
        o.baseColors = ["base:src": "#22AACC"]      // default-island style overrides survive the trip too
        o.baseCaptions = ["base:src": "CORE"]
        let data = try JSONEncoder().encode(o)
        XCTAssertEqual(try JSONDecoder().decode(SceneOverlay.self, from: data), o)
    }

    func testEffectiveMembersExplicitUnionRule() {
        let g = sampleGraph()
        let group = BoardGroup(id: "group:x", name: "g",
                               members: ["file:core/Engine.swift"],      // explicit
                               rule: GroupRule(under: "app/"))           // + rule
        let members = SceneOverlay().effectiveMembers(of: group, in: g)
        XCTAssertEqual(members, ["file:core/Engine.swift", "file:app/Main.swift", "file:app/Util.swift", "fn:app/Main.swift#main#0"],
                       "explicit ∪ rule(under: app/): the two app files AND the function node (its path is app/Main.swift, so it matches the app/ prefix)")
    }

    func testRuleOnlyGroupMatchesGraph() {
        let g = sampleGraph()
        let funcs = BoardGroup(id: "g", name: "fns", rule: GroupRule(kind: .function))
        XCTAssertEqual(SceneOverlay().effectiveMembers(of: funcs, in: g), ["fn:app/Main.swift#main#0"])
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
        XCTAssertEqual(g.dx, 0); XCTAssertEqual(g.dz, 0); XCTAssertEqual(g.scatter, 0)
        XCTAssertFalse(g.collapsed); XCTAssertNil(g.rule); XCTAssertNil(g.colorHex)
    }

    func testEmptyRuleContributesNothing() {
        let g = sampleGraph()
        let group = BoardGroup(id: "g", name: "g", members: ["file:app/Main.swift"], rule: GroupRule())
        XCTAssertEqual(SceneOverlay().effectiveMembers(of: group, in: g), ["file:app/Main.swift"])
    }

    // Scatter fans a group's members out *about their centroid*: the mean displacement is ~zero (the
    // cluster spreads in place, it doesn't drift), every member moves, and more scatter ⇒ wider spread.
    @MainActor
    func testScatterSpreadsMembersAboutCentroid() {
        let m = AppModel.shared
        let savedRepo = m.repo, savedOverlay = m.overlay
        defer { m.repo = savedRepo; m.overlay = savedOverlay }

        m.repo = RepoModel(root: "/tmp/scatter", files: (0..<6).map {
            FileEntry(path: "f\($0).swift", loc: 10, bytes: 100)
        })
        m.overlay = SceneOverlay()
        m.overlay.groups = [BoardGroup(id: "group:s", name: "S",
            members: Set((0..<6).map { "file:f\($0).swift" }), scatter: 1.0)]
        m.sceneVersion += 1   // memberFileOffsets() memoizes by sceneVersion (real mutators bump it)

        let offs = m.memberFileOffsets()
        XCTAssertEqual(offs.count, 6, "every member gets a scatter offset")
        let mean = offs.values.reduce(SIMD2<Float>(0, 0), +) / Float(offs.count)
        XCTAssertEqual(mean.x, 0, accuracy: 0.02, "centroid preserved — no net drift")
        XCTAssertEqual(mean.y, 0, accuracy: 0.02)
        XCTAssertTrue(offs.values.contains { simd_length($0) > 0.1 }, "members actually spread")

        m.overlay.groups[0].scatter = 2.0
        m.sceneVersion += 1   // invalidate the offsets cache, as overlayChanged() would in production
        let wider = m.memberFileOffsets()
        let mag1 = offs.values.map { simd_length($0) }.max() ?? 0
        let mag2 = wider.values.map { simd_length($0) }.max() ?? 0
        XCTAssertGreaterThan(mag2, mag1 * 1.5, "doubling scatter widens the spread")
    }

    @MainActor
    func testSetGroupScatterClampsToNonNegativeRange() {
        let m = AppModel.shared
        let savedRepo = m.repo, savedOverlay = m.overlay, savedActive = m.activeGroupID
        defer { m.repo = savedRepo; m.overlay = savedOverlay; m.activeGroupID = savedActive }
        m.repo = RepoModel(root: "/tmp/scatter-clamp", files: [FileEntry(path: "a.swift", loc: 1, bytes: 1)])
        m.overlay = SceneOverlay()
        let id = m.createGroup(name: "g", members: ["file:a.swift"])
        m.setGroupScatter(id, -5);  XCTAssertEqual(m.groupScatter(id), 0)   // no negative spread
        m.setGroupScatter(id, 99);  XCTAssertEqual(m.groupScatter(id), 3)   // clamped so it can't fly off
    }
}
