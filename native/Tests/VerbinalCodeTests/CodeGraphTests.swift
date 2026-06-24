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

    // MARK: CallGraph — name-only over-linking confidence filter

    // The id parser splits `path#name#occ` from the RIGHT, so a `#` in the (pathological) path is tolerated.
    func testSymbolIDParse() {
        XCTAssertEqual(SymbolID.parse("a/b.swift#run#0").map { [$0.file, $0.name] }, ["a/b.swift", "run"])
        XCTAssertEqual(SymbolID.parse("weird#dir/x.ts#handle#2").map { [$0.file, $0.name] }, ["weird#dir/x.ts", "handle"])
        XCTAssertNil(SymbolID.parse("nohash"), "an id without the name/occ delimiters is not parseable")
        XCTAssertEqual(SymbolID.file(of: "a/b.swift#run#0"), "a/b.swift")
    }

    // `confidentEdges` drops ONLY the manufactured cross-file links to an ambiguous (repo-wide duplicated)
    // name; same-file edges and cross-file edges to a uniquely-named target are kept verbatim.
    func testConfidentEdgesDropsAmbiguousCrossFileLinksOnly() {
        // `run` exists in b/c/d (ambiguous); `solo` exists once (unique).
        let fns: [String: [FunctionSymbol]] = [
            "a.swift": [fn("hub", "a.swift", 1, 9)],
            "b.swift": [fn("run", "b.swift", 1, 2), fn("solo", "b.swift", 3, 4)],
            "c.swift": [fn("run", "c.swift", 1, 2)],
            "d.swift": [fn("run", "d.swift", 1, 2)],
        ]
        let hub = "a.swift#hub#0"
        let edges = [
            CallEdge(fromID: hub, toID: "b.swift#run#0"),   // cross-file, ambiguous → DROP
            CallEdge(fromID: hub, toID: "c.swift#run#0"),   // cross-file, ambiguous → DROP
            CallEdge(fromID: hub, toID: "d.swift#run#0"),   // cross-file, ambiguous → DROP
            CallEdge(fromID: hub, toID: "b.swift#solo#0"),  // cross-file, UNIQUE   → keep
            CallEdge(fromID: "b.swift#run#0", toID: "b.swift#solo#0"), // same-file → keep
        ]
        let confident = Set(CallGraph.confidentEdges(edges, functionsByFile: fns))
        XCTAssertFalse(confident.contains(CallEdge(fromID: hub, toID: "b.swift#run#0")), "ambiguous cross-file link dropped")
        XCTAssertFalse(confident.contains(CallEdge(fromID: hub, toID: "c.swift#run#0")), "ambiguous cross-file link dropped")
        XCTAssertFalse(confident.contains(CallEdge(fromID: hub, toID: "d.swift#run#0")), "ambiguous cross-file link dropped")
        XCTAssertTrue(confident.contains(CallEdge(fromID: hub, toID: "b.swift#solo#0")), "unique-name cross-file link kept")
        XCTAssertTrue(confident.contains(CallEdge(fromID: "b.swift#run#0", toID: "b.swift#solo#0")), "same-file link kept")
        XCTAssertEqual(confident.count, 2, "only the two real edges remain")
    }

    // A FILE cycle closed solely by an ambiguous 3-char-name link is manufactured — the cycle detector (which
    // now gates on confident edges) must NOT report it. A cycle via a uniquely-named function still surfaces.
    func testFileCyclesIgnoreAmbiguousNameManufacturedCycles() {
        // a.swift and b.swift each define `run`; each "calls" the other's `run` (name-only resolution).
        let ambiguous = [
            CallEdge(fromID: "a.swift#run#0", toID: "b.swift#run#0"),
            CallEdge(fromID: "b.swift#run#0", toID: "a.swift#run#0"),
        ]
        XCTAssertTrue(CycleDetection.fileCycles(callEdges: ambiguous).isEmpty,
                      "a 3-char-name coincidence is not a real file cycle")
        XCTAssertTrue(CycleDetection.functionCycles(callEdges: ambiguous).isEmpty,
                      "…nor real mutual recursion")

        // Uniquely-named mutual dependency a.alpha ↔ b.beta IS a genuine cross-file cycle.
        let genuine = [
            CallEdge(fromID: "a.swift#alpha#0", toID: "b.swift#beta#0"),
            CallEdge(fromID: "b.swift#beta#0", toID: "a.swift#alpha#0"),
        ]
        XCTAssertEqual(CycleDetection.fileCycles(callEdges: genuine).map { Set($0) },
                       [Set(["a.swift", "b.swift"])], "unique-name mutual dependency is a real file cycle")
    }

    // A genuine self-recursion (same-file, so never ambiguous-cross-file) still reports as a function cycle.
    func testSelfRecursionStillDetectedAfterConfidenceGate() {
        let edges = [CallEdge(fromID: "a.swift#walk#0", toID: "a.swift#walk#0")]
        XCTAssertEqual(CycleDetection.functionCycles(callEdges: edges), [["a.swift#walk#0"]])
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
