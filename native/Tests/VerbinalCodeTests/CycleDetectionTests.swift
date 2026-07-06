import XCTest
@testable import VerbinalCode

/// Dependency-cycle detection (Tarjan SCC) at function + file level, and the MCP `find_cycles` shape.
final class CycleDetectionTests: XCTestCase {
    private func e(_ a: String, _ b: String) -> CallEdge { CallEdge(fromID: a, toID: b) }

    func testAcyclicGraphHasNoCycles() {
        let edges = [e("a.swift#x#0", "b.swift#y#0"), e("b.swift#y#0", "c.swift#z#0")]   // linear chain
        XCTAssertTrue(CycleDetection.functionCycles(callEdges: edges).isEmpty)
        XCTAssertTrue(CycleDetection.fileCycles(callEdges: edges).isEmpty)
    }

    func testMutualRecursionIsAFunctionCycleButNotAFileCycle() {
        let edges = [e("a.swift#f#0", "a.swift#g#0"), e("a.swift#g#0", "a.swift#f#0")]   // f ⇄ g, same file
        let fn = CycleDetection.functionCycles(callEdges: edges)
        XCTAssertEqual(fn.count, 1)
        XCTAssertEqual(Set(fn[0]), ["a.swift#f#0", "a.swift#g#0"])
        XCTAssertTrue(CycleDetection.fileCycles(callEdges: edges).isEmpty, "intra-file recursion isn't a file cycle")
    }

    func testSelfRecursionIsACycle() {
        XCTAssertEqual(CycleDetection.functionCycles(callEdges: [e("a.swift#fac#0", "a.swift#fac#0")]),
                       [["a.swift#fac#0"]])
    }

    func testCrossFileCycleLiftsToFileLevel() {
        let edges = [e("a.swift#x#0", "b.swift#y#0"), e("b.swift#y#0", "a.swift#z#0")]   // a ⇄ b across files
        let files = CycleDetection.fileCycles(callEdges: edges)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(Set(files[0]), ["a.swift", "b.swift"])
    }

    func testThreeNodeSCCAndTrivialEdgesExcluded() {
        let edges = [e("a.swift#a#0", "b.swift#b#0"), e("b.swift#b#0", "c.swift#c#0"),
                     e("c.swift#c#0", "a.swift#a#0"),                                   // a→b→c→a cycle
                     e("d.swift#d#0", "e.swift#e#0")]                                    // d→e acyclic tail
        let fn = CycleDetection.functionCycles(callEdges: edges)
        XCTAssertEqual(fn.count, 1)
        XCTAssertEqual(Set(fn[0]), ["a.swift#a#0", "b.swift#b#0", "c.swift#c#0"])
        XCTAssertEqual(Set(CycleDetection.fileCycles(callEdges: edges).first ?? []), ["a.swift", "b.swift", "c.swift"])
    }

    /// A deep linear chain must not overflow (the detector is iterative, not recursive).
    func testDeepChainDoesNotOverflow() {
        let edges = (0..<20_000).map { e("f\($0).swift#fn#0", "f\($0 + 1).swift#fn#0") }
        XCTAssertTrue(CycleDetection.fileCycles(callEdges: edges).isEmpty)
        XCTAssertTrue(CycleDetection.functionCycles(callEdges: edges).isEmpty)
    }

    @MainActor
    func testMCPFindCyclesReportsCounts() throws {
        let m = AppModel.shared
        let actions = AppActions(model: m)
        let saved = m.callEdges; defer { m.callEdges = saved }
        m.callEdges = [e("a.swift#f#0", "b.swift#g#0"), e("b.swift#g#0", "a.swift#f#0")]
        let obj = try JSONSerialization.jsonObject(with: Data(actions.findCycles().utf8)) as? [String: Any]
        XCTAssertEqual(obj?["functionCycleCount"] as? Int, 1)
        XCTAssertEqual(obj?["fileCycleCount"] as? Int, 1)
        let fileGroups = obj?["fileCycles"] as? [[String]]
        XCTAssertEqual(fileGroups?.first.map(Set.init), ["a.swift", "b.swift"])
    }

    /// The board overlay: toggling on populates cycleFiles, an edit that removes the cycle clears it live
    /// (the sceneVersion didSet recompute), and toggling off clears.
    @MainActor
    func testCycleHighlightOverlayTracksToggleAndEdits() {
        let m = AppModel.shared
        let actions = AppActions(model: m)
        let savedEdges = m.callEdges, savedFlag = m.highlightCycles, savedFiles = m.cycleFiles
        defer { m.callEdges = savedEdges; m.setHighlightCycles(savedFlag); m.cycleFiles = savedFiles }

        m.setHighlightCycles(false)
        m.callEdges = [e("a.swift#x#0", "b.swift#y#0"), e("b.swift#y#0", "a.swift#z#0")]   // a ⇄ b
        XCTAssertTrue(m.cycleFiles.isEmpty, "off → nothing outlined")
        m.setHighlightCycles(true)
        XCTAssertEqual(m.cycleFiles, ["a.swift", "b.swift"], "on → both cycle files outlined")
        m.callEdges = []; m.sceneVersion += 1   // an edit removing the cycle → didSet recompute
        XCTAssertTrue(m.cycleFiles.isEmpty, "overlay tracks live edits while on")
        XCTAssertEqual(actions.setHighlightCycles(false), "cycle highlight off")
    }
}
