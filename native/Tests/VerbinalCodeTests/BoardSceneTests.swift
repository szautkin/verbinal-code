import XCTest
import simd
@testable import VerbinalCode

// BoardScene.build is the scene assembler — the densest, most regression-prone code in the app.
// These pin its load-bearing decisions: the link-focus keying (which differs by view mode AND by
// element type), one decal face per file, and one abbreviated label per package. A one-character
// change to a key string silently breaks hover/focus highlighting, so these assertions matter.
final class BoardSceneTests: XCTestCase {

    private func fn(_ name: String, _ path: String, _ start: Int, _ end: Int,
                    _ kind: FunctionKind = .impure) -> FunctionSymbol {
        FunctionSymbol(name: name, filePath: path, startLine: start, endLine: end,
                       kind: kind, isAsync: false, isExported: false)
    }

    // a.swift(alpha) calls b.swift(beta); alpha imports Foundation and touches the network.
    private func fixture() -> (repo: RepoModel, fbf: [String: [FunctionSymbol]],
                               ibf: [String: [ImportSpec]], edges: [CallEdge],
                               refs: [ExternalRef], alpha: FunctionSymbol, beta: FunctionSymbol) {
        let alpha = fn("alpha", "a.swift", 1, 10)
        let beta = fn("beta", "b.swift", 1, 12)
        let repo = RepoModel(root: "/tmp/x", files: [
            FileEntry(path: "a.swift", loc: 40, bytes: 400),
            FileEntry(path: "b.swift", loc: 60, bytes: 600),
        ])
        return (repo,
                ["a.swift": [alpha], "b.swift": [beta]],
                ["a.swift": [ImportSpec(module: "Foundation", isExternal: true)]],
                [CallEdge(fromID: alpha.id, toID: beta.id)],
                [ExternalRef(functionID: alpha.id, channel: .network, outbound: true)],
                alpha, beta)
    }

    private func nonEmpty(_ links: [String: [LineSeg]], _ key: String) -> Bool {
        !(links[key]?.isEmpty ?? true)
    }

    func testFunctionModeLinkKeying() {
        let f = fixture()
        let board = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                     callEdges: f.edges, externalRefs: f.refs, mode: .function)
        // The cross-file call arc is reachable from BOTH function ids (select either end → it glows).
        XCTAssertTrue(nonEmpty(board.linksBySelectable, f.alpha.id))
        XCTAssertTrue(nonEmpty(board.linksBySelectable, f.beta.id))
        // The sky beam is keyed under the channel.
        XCTAssertTrue(nonEmpty(board.linksBySelectable, "ch:network"))
        // The import riser belongs to the PACKAGE key — never the importing file (load-bearing).
        XCTAssertTrue(nonEmpty(board.linksBySelectable, "pkg:Foundation"))
        XCTAssertNil(board.linksBySelectable["a.swift"], "function mode never keys links by bare file path")
    }

    func testFileModeLinkKeying() {
        let f = fixture()
        let board = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                     callEdges: f.edges, externalRefs: f.refs, mode: .file)
        // The aggregated cross-file arc is keyed under the file paths.
        XCTAssertTrue(nonEmpty(board.linksBySelectable, "a.swift"))
        XCTAssertTrue(nonEmpty(board.linksBySelectable, "b.swift"))
        // Beam under the channel; import still under the package only.
        XCTAssertTrue(nonEmpty(board.linksBySelectable, "ch:network"))
        XCTAssertTrue(nonEmpty(board.linksBySelectable, "pkg:Foundation"))
    }

    func testOneDecalFacePerFileInBothModes() {
        let f = fixture()
        for mode in [ViewMode.function, ViewMode.file] {
            let board = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                         callEdges: f.edges, externalRefs: f.refs, mode: mode)
            XCTAssertEqual(Set(board.fileFaces.keys), ["a.swift", "b.swift"],
                           "one spray face per file (mode: \(mode))")
        }
    }

    func testOneAbbreviatedPackageLabel() {
        let f = fixture()
        let board = BoardScene.build(repo: f.repo, functionsByFile: f.fbf, importsByFile: f.ibf,
                                     callEdges: f.edges, externalRefs: f.refs, mode: .file)
        XCTAssertEqual(board.packageLabels.count, 1)
        XCTAssertEqual(board.packageLabels.first?.text, "FOUND")
    }

    // File mode: each function is one stripe prism but a SINGLE pick owns all n stripes; an empty
    // file is one solid box (count 1). This count-aggregation drives whole-box glow on select.
    func testFileModeStripePickAggregation() {
        let repo = RepoModel(root: "/tmp/x", files: [
            FileEntry(path: "a.swift", loc: 40, bytes: 400),
            FileEntry(path: "b.swift", loc: 20, bytes: 200),
        ])
        let board = BoardScene.build(
            repo: repo,
            functionsByFile: ["a.swift": [fn("a1", "a.swift", 1, 5), fn("a2", "a.swift", 6, 10)]],
            importsByFile: [:], callEdges: [], externalRefs: [], mode: .file)

        // 2 stripes (a.swift) + 1 solid box (b.swift) = 3 prisms; no packages/glyphs in file mode.
        XCTAssertEqual(board.instancesByClass[.prism]?.count, 3)

        let aPick = board.picks.first { if case .file("a.swift") = $0.target { return true }; return false }
        let bPick = board.picks.first { if case .file("b.swift") = $0.target { return true }; return false }
        XCTAssertEqual(aPick?.count, 2, "the a.swift pick owns both stripes")
        XCTAssertEqual(bPick?.count, 1, "the empty b.swift pick owns its one box")
    }
}
