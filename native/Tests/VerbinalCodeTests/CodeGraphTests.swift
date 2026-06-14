import XCTest
@testable import VerbinalCode

// The two analysis engines that feed the board's arcs (CallGraph → callEdges) and sky beams
// (ExternalClassifier → externalRefs). Their behavior is non-obvious (name-length cutoff,
// same-file preference, no self-edges, per-channel dedup) and was previously untested.
final class CodeGraphTests: XCTestCase {

    private func fn(_ name: String, _ path: String, _ s: Int, _ e: Int,
                    _ kind: FunctionKind = .impure) -> FunctionSymbol {
        FunctionSymbol(name: name, filePath: path, startLine: s, endLine: e,
                       kind: kind, isAsync: false, isExported: false)
    }

    // MARK: CallGraph

    func testCallGraphLinksCallerToCalleeNoSelfEdge() {
        let caller = fn("caller", "a.swift", 1, 1)
        let callee = fn("callee", "a.swift", 2, 2)
        let edges = CallGraph.extract(
            functionsByFile: ["a.swift": [caller, callee]],
            contentsByFile: ["a.swift": ["func caller() { callee() }", "func callee() {}"]])

        XCTAssertEqual(edges.count, 1)
        XCTAssertEqual(edges.first?.fromID, caller.id)
        XCTAssertEqual(edges.first?.toID, callee.id)
        XCTAssertFalse(edges.contains { $0.fromID == $0.toID }, "no self-edges")
    }

    func testCallGraphIgnoresNamesShorterThanThree() {
        // Names < 3 chars are not matched (noise cut): "go" can never be a target, "run" can.
        let go = fn("go", "a.swift", 1, 1)
        let run = fn("run", "a.swift", 2, 2)
        let edges = CallGraph.extract(
            functionsByFile: ["a.swift": [go, run]],
            contentsByFile: ["a.swift": ["func go() { run() }", "func run() { go() }"]])

        XCTAssertEqual(edges.map { $0.toID }, [run.id], "only the >=3-char name is a call target")
        XCTAssertEqual(edges.first?.fromID, go.id)
    }

    // MARK: ExternalClassifier

    func testNetworkChannelIsOutbound() {
        let refs = ExternalClassifier.classify(fn("load", "a.swift", 1, 3),
                                               bodyLines: ["let t = URLSession.shared.dataTask(with: u)"])
        XCTAssertEqual(refs.map { $0.channel }, [.network])
        XCTAssertEqual(refs.first?.outbound, true)
    }

    func testEventFunctionIsInboundUserChannel() {
        let refs = ExternalClassifier.classify(fn("handleTap", "a.swift", 1, 1, .event),
                                               bodyLines: ["// nothing else"])
        XCTAssertEqual(refs.map { $0.channel }, [.userEvent])
        XCTAssertEqual(refs.first?.outbound, false)
    }

    func testChannelsAreDedupedAcrossTokens() {
        let refs = ExternalClassifier.classify(fn("work", "a.swift", 1, 4), bodyLines: [
            "URLSession.shared.dataTask()", "fetch(url)",   // two network tokens → ONE .network
            "print(\"x\")",                                  // → .console
        ])
        XCTAssertEqual(Set(refs.map { $0.channel }), [.network, .console])
        XCTAssertEqual(refs.filter { $0.channel == .network }.count, 1, "network channel deduped")
    }
}
