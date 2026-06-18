import XCTest
@testable import VerbinalCode

/// The read-only CodeGraph (Phase 0): canonical NodeIDs, structural ancestry, and typed dependency edges
/// aggregated from the existing analysis.
final class StructureGraphTests: XCTestCase {
    private let fnMainID = "fn:app/Main.swift#main#0"   // id keys on occurrence index now, not startLine
    private let fnHelpID = "fn:app/Util.swift#help#0"

    private func sampleGraph() -> CodeGraph {
        let files = [
            FileEntry(path: "app/Main.swift", loc: 100, bytes: 2000),
            FileEntry(path: "app/Util.swift", loc: 40, bytes: 800),
            FileEntry(path: "core/Engine.swift", loc: 200, bytes: 4000),
        ]
        let repo = RepoModel(root: "/tmp/sample", files: files)
        let fnMain = FunctionSymbol(name: "main", filePath: "app/Main.swift", startLine: 1, endLine: 20, kind: .entry, isAsync: false, isExported: true)
        let fnHelp = FunctionSymbol(name: "help", filePath: "app/Util.swift", startLine: 1, endLine: 10, kind: .pure, isAsync: false, isExported: false)
        return CodeGraph.build(
            repo: repo,
            functionsByFile: ["app/Main.swift": [fnMain], "app/Util.swift": [fnHelp]],
            importsByFile: ["app/Main.swift": [ImportSpec(module: "Foundation", isExternal: true)],
                            "core/Engine.swift": [ImportSpec(module: "Foundation", isExternal: true)]],
            callEdges: [CallEdge(fromID: fnMain.id, toID: fnHelp.id)],
            externalRefs: [ExternalRef(functionID: fnMain.id, channel: .network, outbound: true)])
    }

    func testCanonicalNodesAndAncestry() {
        let g = sampleGraph()
        XCTAssertEqual(g.node("dir:app")?.kind, .folder)
        XCTAssertEqual(g.node("file:app/Main.swift")?.kind, .file)
        XCTAssertEqual(g.node("file:app/Main.swift")?.parent, "dir:app")
        XCTAssertEqual(g.node(fnMainID)?.parent, "file:app/Main.swift")
        XCTAssertEqual(g.node(fnMainID)?.detail, "entry")
        XCTAssertEqual(g.node("pkg:Foundation")?.detail, "external")
        XCTAssertNotNil(g.node("ch:network"))
        let appKids = Set(g.children(of: "dir:app").map { $0.id })
        XCTAssertEqual(appKids, ["file:app/Main.swift", "file:app/Util.swift"])
    }

    func testDependencyEdges() {
        let g = sampleGraph()
        let out = g.dependencies(of: fnMainID, direction: .out)
        XCTAssertTrue(out.contains { $0.kind == .calls && $0.to == fnHelpID })
        XCTAssertTrue(out.contains { $0.kind == .external && $0.to == "ch:network" })
        // `contains` is structural, never a "dependency".
        XCTAssertFalse(out.contains { $0.kind == .contains })
        let importers = g.dependencies(of: "pkg:Foundation", direction: .in).filter { $0.kind == .imports }
        XCTAssertEqual(Set(importers.map { $0.from }), ["file:app/Main.swift", "file:core/Engine.swift"])
    }

    func testFindFilters() {
        let g = sampleGraph()
        XCTAssertEqual(g.find(kind: .file, query: nil, under: nil, importsModule: nil, limit: 100).total, 3)
        let importers = g.find(kind: nil, query: nil, under: nil, importsModule: "Foundation", limit: 100)
        XCTAssertEqual(Set(importers.matches.map { $0.id }), ["file:app/Main.swift", "file:core/Engine.swift"])
        let underApp = g.find(kind: .file, query: nil, under: "app/", importsModule: nil, limit: 100)
        XCTAssertEqual(Set(underApp.matches.map { $0.id }), ["file:app/Main.swift", "file:app/Util.swift"])
        let byName = g.find(kind: .function, query: "main", under: nil, importsModule: nil, limit: 100)
        XCTAssertEqual(byName.matches.map { $0.id }, [fnMainID])
    }

    func testFindLimitReportsTotal() {
        let g = sampleGraph()
        let r = g.find(kind: .file, query: nil, under: nil, importsModule: nil, limit: 1)
        XCTAssertEqual(r.matches.count, 1)
        XCTAssertEqual(r.total, 3)   // capped result, honest total
    }

    func testEmptyRepoYieldsEmptyGraph() {
        let g = CodeGraph.build(repo: nil, functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [])
        XCTAssertTrue(g.nodes.isEmpty)
        XCTAssertTrue(g.roots.isEmpty)
    }

    func testNodeIDScheme() {
        XCTAssertEqual(NodeID.file("a/b.swift"), "file:a/b.swift")
        XCTAssertEqual(NodeID.channel(.network), "ch:network")
        XCTAssertEqual(NodeID.of(.file("a/b.swift")), "file:a/b.swift")
        XCTAssertEqual(NodeID.of(.package(module: "React", external: true, importers: 3)), "pkg:React")
    }
}
