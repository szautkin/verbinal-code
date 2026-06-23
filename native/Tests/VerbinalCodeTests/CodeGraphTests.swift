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

    // MARK: FP-free masking — the pipeline feeds CallGraph/ExternalClassifier FunctionExtractor.maskedLines
    // (strings + comments blanked), so a token that lives only inside a string/comment can't manufacture a
    // false call edge or external effect.

    func testCallGraphMaskedSourceDropsAStringOnlyCall() {
        let caller = fn("caller", "a.swift", 1, 4)
        let callee = fn("callee", "a.swift", 5, 5)
        let raw = ["func caller() {", "    let s = \"callee()\"", "}", "", "func callee() {}"]

        // Raw scan FALSELY links caller→callee via the occurrence inside the string literal.
        let rawEdges = CallGraph.extract(functionsByFile: ["a.swift": [caller, callee]],
                                         contentsByFile: ["a.swift": raw])
        XCTAssertEqual(rawEdges.count, 1, "raw scan sees `callee()` in the string and links it")

        // Masked: the string is blanked, so the only `callee()` left is none → no edge.
        let masked = ["a.swift": FunctionExtractor.maskedLines(raw, path: "a.swift")]
        let maskedEdges = CallGraph.extract(functionsByFile: ["a.swift": [caller, callee]],
                                            contentsByFile: masked)
        XCTAssertEqual(maskedEdges.count, 0, "masked: a string-only occurrence is not a real call")
    }

    func testExternalClassifierMaskedSourceDropsStringAndCommentEffects() {
        let raw = ["func parse() {",
                   "    let doc = \"see https://example.com\"   // open( the file",
                   "    let re = \"fetch( the value\"",
                   "}"]
        let f = fn("parse", "a.swift", 1, 4)
        let rawRefs = ExternalClassifier.classify(f, bodyLines: raw)
        XCTAssertTrue(rawRefs.map { $0.channel }.contains(.network),
                      "raw scan FALSELY reads the URL inside the string as a network effect")

        let maskedRefs = ExternalClassifier.classify(f, bodyLines: FunctionExtractor.maskedLines(raw, path: "a.swift"))
        XCTAssertTrue(maskedRefs.isEmpty, "masked: every effect token lived in a string/comment → no false effect")
    }

    func testMaskedLinesIsLanguageAwareForPython() {
        let py = FunctionExtractor.maskedLines([
            "def f():",
            "    x = compute()        # fetch( in a comment",
            "    s = 'http://x'",
            "    \"\"\"docstring with open( and http://x\"\"\"",
            "    return x // 2         # floor div is NOT a comment",
        ], path: "main.py")
        XCTAssertTrue(py[1].contains("compute()"), "real call kept")
        XCTAssertFalse(py.joined().contains("fetch("), "# comment blanked")
        XCTAssertFalse(py.joined().contains("http://"), "single-quote string + triple-quote docstring blanked")
        XCTAssertFalse(py.joined().contains("open("), "docstring blanked")
        XCTAssertTrue(py[4].contains("x // 2"), "Python // is floor division, NOT a comment — must survive")
    }
}
