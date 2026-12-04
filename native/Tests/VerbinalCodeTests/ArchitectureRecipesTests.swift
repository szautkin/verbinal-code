import XCTest
import simd
import TestSupport
@testable import VerbinalCode

/// E: the proof that the parts compose — every architecture recipe is ONE apply_changes call, gives the geometry it
/// says, its rules judge real dependencies, and one ⌘Z takes it all back. No architecture has code of its own.
@MainActor
final class ArchitectureRecipesTests: XCTestCase {
    private let folders = ["domain", "application", "presentation", "ui", "infrastructure", "ports", "web", "db",
                           "model", "controller", "view", "stage1", "stage2", "stage3", "stage4", "core", "plugins/a", "plugins/b", "plugins/c"]
    /// A call from the first folder's file into the second's.
    private let calls: [(String, String)] = [
        ("domain", "presentation"), ("presentation", "domain"),   // layered: a break, and the fine way round
        ("web", "ports"), ("web", "domain"),                      // hexagonal: through a port (fine), round it (a break)
        ("model", "view"), ("view", "model"),                     // mvc
        ("stage1", "stage2"), ("stage1", "stage3"),               // pipeline: the next stage only
        ("plugins/a", "core"), ("plugins/a", "plugins/b"), ("core", "plugins/c"),   // microkernel
    ]

    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("recipes"), autoLoadOnInit: false, liveWatcher: false)
        m.repo = RepoModel(root: "/r", files: folders.map { FileEntry(path: "\($0)/Main.swift", loc: 60, bytes: 600) })
        let fns = Dictionary(uniqueKeysWithValues: folders.map { f in
            (f, FunctionSymbol(name: "main", filePath: "\(f)/Main.swift", startLine: 1, endLine: 20, kind: .impure, isAsync: false, isExported: true))
        })
        m.functionsByFile = Dictionary(grouping: Array(fns.values), by: \.filePath)
        m.importsByFile = [:]; m.externalRefs = []
        m.callEdges = calls.map { CallEdge(fromID: fns[$0.0]!.id, toID: fns[$0.1]!.id) }
        m.setBasesMode(true)
        m.workDidChangeByApp()
        return m
    }
    private func run(_ key: String) throws -> AppModel {
        let m = model()
        let recipe = try XCTUnwrap(ArchitectureRecipes.all.first { $0.key == key })
        let r = VerbinalTools.all(model: m).first { $0.name == "apply_changes" }!.invoke(["steps": recipe.steps])
        XCTAssertTrue(r.hasPrefix("applied"), "\(key): \(r)")
        XCTAssertTrue(m.placedCollisions().isEmpty, "\(key): every part stands clear — \(m.placedCollisions().map(m.collisionText))")
        return m
    }
    private func id(_ m: AppModel, _ name: String) -> String { m.overlay.slabs.first { $0.name == name }!.id }
    private func center(_ m: AppModel, _ name: String) -> SIMD3<Float> { m.islandGeometry()[id(m, name)]!.center }
    private func breaks(_ m: AppModel) -> Set<String> {
        Set(m.ruleBreaks().map { "\(m.islandDisplayName($0.from)) → \(m.islandDisplayName($0.to))" })
    }
    private func undoesWhole(_ m: AppModel) {
        m.flushHistory()
        XCTAssertEqual(m.boardHistory.undoSteps.count, 1, "one recipe, one step")
        m.undoBoard()
        XCTAssertTrue(m.overlay.slabs.isEmpty && m.overlay.dependencyRules.isEmpty && !m.overlay.slabsOnly, "one ⌘Z takes it all back")
    }

    func testLayeredStandsInStepsAndCatchesAnInnerToOuterCall() throws {
        let m = try run("layered")
        XCTAssertEqual(["Domain", "Application", "Presentation"].map { center(m, $0).y }, [0, 10, 20])
        XCTAssertEqual(center(m, "Infrastructure").y, 20)
        XCTAssertTrue(breaks(m).contains("Domain → Presentation"), "\(breaks(m))")
        XCTAssertFalse(breaks(m).contains("Presentation → Domain"))
        XCTAssertTrue(m.overlay.slabsOnly)
        undoesWhole(m)
    }

    func testHexagonalPutsAdaptersOutsideAndCatchesOneGoingRoundAPort() throws {
        let m = try run("hexagonal")
        let d = center(m, "Domain")
        XCTAssertGreaterThan(simd_distance(center(m, "Web Adapter"), d), simd_distance(center(m, "Ports"), d), "adapters outside the ports")
        XCTAssertTrue(breaks(m).contains("Web Adapter → Domain"), "\(breaks(m))")
        XCTAssertFalse(breaks(m).contains("Web Adapter → Ports"), "through a port is allowed")
        undoesWhole(m)
    }

    func testMVCRisesAndCatchesTheModelDrawing() throws {
        let m = try run("mvc")
        XCTAssertEqual(["Model", "Controller", "View"].map { center(m, $0).y }, [0, 8, 16])
        XCTAssertEqual(breaks(m), ["Model → View"])
        undoesWhole(m)
    }

    func testAPipelineRunsLeftToRightAndAllowsOnlyTheNextStage() throws {
        let m = try run("pipeline")
        let xs = ["Read", "Parse", "Analyse", "Draw"].map { center(m, $0).x }
        XCTAssertEqual(xs, xs.sorted(), "left to right")
        XCTAssertTrue(breaks(m).contains("Read → Analyse"), "skipping a stage breaks (default deny)")
        XCTAssertFalse(breaks(m).contains("Read → Parse"))
        undoesWhole(m)
    }

    func testAMicrokernelRingsItsPluginsAndKeepsThemApart() throws {
        let m = try run("microkernel")
        let c = center(m, "Core")
        let r = ["Plug-in A", "Plug-in B", "Plug-in C"].map { simd_distance(SIMD2(center(m, $0).x, center(m, $0).z), SIMD2(c.x, c.z)) }
        for d in r { XCTAssertEqual(d, 36, accuracy: 0.6, "a ring round the core") }
        XCTAssertEqual(breaks(m), ["Plug-in A → Plug-in B", "Core → Plug-in C"])
        undoesWhole(m)
    }

    /// The tool offers them, and the doc names every one.
    func testTheRecipesAreOfferedAndDocumented() throws {
        let listing = ArchitectureRecipes.listing(nil)
        for r in ArchitectureRecipes.all { XCTAssertTrue(listing.contains("\"key\" : \"\(r.key)\"")) }
        XCTAssertTrue(ArchitectureRecipes.listing("nope").hasPrefix(ToolOutcome.fail("")))
        let doc = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/architecture-recipes.md"), encoding: .utf8)
        for r in ArchitectureRecipes.all { XCTAssertTrue(doc.contains(r.title), "the doc names “\(r.title)”") }
    }
}
