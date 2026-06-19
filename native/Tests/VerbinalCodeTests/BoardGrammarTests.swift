import XCTest
@testable import VerbinalCode

/// The shape grammar wired into the board: a classified function emits its construct shape, and the MCP
/// classify/pin surface round-trips through the legend's instance overrides.
final class BoardGrammarTests: XCTestCase {

    func testClassifiedFunctionRendersAsItsConstructShape() {
        let repo = RepoModel(root: "/r", files: [FileEntry(path: "core/Reducer.swift", loc: 20, bytes: 200)])
        let fn = FunctionSymbol(name: "reduceState", filePath: "core/Reducer.swift", startLine: 1, endLine: 20,
                                kind: .pure, isAsync: false, isExported: true)
        let board = BoardScene.build(repo: repo, functionsByFile: ["core/Reducer.swift": [fn]],
                                     importsByFile: [:], callEdges: [], externalRefs: [], mode: .function)
        XCTAssertFalse(board.instancesByClass[.octahedron]?.isEmpty ?? true,
                       "a pure 'reduce' function renders as an octahedron (reducer construct)")
        XCTAssertNil(board.instancesByClass[.prism]?.first { _ in true },
                     "...and not as the old default box")
    }

    func testUnclassifiedFunctionKeepsItsKindShape() {
        let repo = RepoModel(root: "/r", files: [FileEntry(path: "a.swift", loc: 8, bytes: 80)])
        let fn = FunctionSymbol(name: "doThing", filePath: "a.swift", startLine: 1, endLine: 8,
                                kind: .event, isAsync: false, isExported: false)
        let board = BoardScene.build(repo: repo, functionsByFile: ["a.swift": [fn]],
                                     importsByFile: [:], callEdges: [], externalRefs: [], mode: .function)
        // 'doThing' has no construct signal beyond kind==.event → stays the event shape (cappedPrism).
        XCTAssertFalse(board.instancesByClass[.cappedPrism]?.isEmpty ?? true,
                       "an unclassified function falls back to its FunctionKind shape")
    }

    @MainActor
    func testMCPClassifyAndPinConstruct() {
        let m = AppModel.shared
        let savedFns = m.functionsByFile, savedLegend = m.legend
        defer { m.functionsByFile = savedFns; m.legend = savedLegend }
        let fn = FunctionSymbol(name: "handleTap", filePath: "a.swift", startLine: 1, endLine: 5,
                                kind: .event, isAsync: false, isExported: false)
        m.functionsByFile = ["a.swift": [fn]]

        XCTAssertTrue(AppActions.classifyNode("fn:a.swift#handleTap#0").contains("handler"))
        XCTAssertTrue(AppActions.setConstruct("fn:a.swift#handleTap#0", "port").hasPrefix("pinned"))
        XCTAssertEqual(m.legend.instanceOverrides["a.swift#handleTap#0"]?.shape, .torus,
                       "pinning the 'port' construct locks the function's shape to a torus")
        XCTAssertTrue(AppActions.setConstruct("x", "nonsense").contains("unknown construct"))
    }
}
