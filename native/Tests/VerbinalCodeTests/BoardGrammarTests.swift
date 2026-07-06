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
        XCTAssertEqual(board.instancesByClass[.octahedron]?.count, 1,
                       "the single pure 'reduce' function renders as exactly one octahedron (reducer construct)")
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
        XCTAssertEqual(board.instancesByClass[.cappedPrism]?.count, 1,
                       "the single event/handler function renders as exactly one cappedPrism")
    }

    func testHighFanInFunctionStandsTaller() throws {
        let repo = RepoModel(root: "/r", files: [FileEntry(path: "a.swift", loc: 20, bytes: 200)])
        let popular = FunctionSymbol(name: "popular", filePath: "a.swift", startLine: 1, endLine: 10,
                                     kind: .pure, isAsync: false, isExported: false)
        let lonely = FunctionSymbol(name: "lonely", filePath: "a.swift", startLine: 11, endLine: 20,
                                    kind: .pure, isAsync: false, isExported: false)
        let edges = (0..<9).map { CallEdge(fromID: "a.swift#caller\($0)#0", toID: "a.swift#popular#0") }
        let board = BoardScene.build(repo: repo, functionsByFile: ["a.swift": [popular, lonely]],
                                     importsByFile: [:], callEdges: edges, externalRefs: [], mode: .function)
        func height(_ id: String) -> Float? {
            for p in board.picks { if case .function(let f) = p.target, f.id == id { return p.mx.y - p.mn.y } }
            return nil
        }
        let hp = try XCTUnwrap(height("a.swift#popular#0"))
        let hl = try XCTUnwrap(height("a.swift#lonely#0"))
        // popular & lonely share loc(10) & shape(box) → the height ratio is exactly importance(fanIn 9)/importance(fanIn 0)
        XCTAssertEqual(hp / hl, 1.4, accuracy: 0.01, "fanIn-9 glyph is exactly 1.4× the fanIn-0 glyph (importance = 0.8 + 0.2·√fanIn)")
    }

    @MainActor
    func testMCPClassifyAndPinConstruct() {
        let m = AppModel.shared
        let actions = AppActions(model: m)
        let savedFns = m.functionsByFile, savedLegend = m.legend
        defer { m.functionsByFile = savedFns; m.legend = savedLegend }
        let fn = FunctionSymbol(name: "handleTap", filePath: "a.swift", startLine: 1, endLine: 5,
                                kind: .event, isAsync: false, isExported: false)
        m.functionsByFile = ["a.swift": [fn]]

        XCTAssertTrue(actions.classifyNode("fn:a.swift#handleTap#0").contains("handler"))
        XCTAssertTrue(actions.setConstruct("fn:a.swift#handleTap#0", "port").hasPrefix("pinned"))
        XCTAssertEqual(m.legend.instanceOverrides["a.swift#handleTap#0"]?.shape, .torus,
                       "pinning the 'port' construct locks the function's shape to a torus")
        XCTAssertTrue(actions.setConstruct("x", "nonsense").contains("unknown construct"))
    }
}
