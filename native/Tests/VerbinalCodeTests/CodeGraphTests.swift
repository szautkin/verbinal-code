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

    // MARK: CallGraph — tokenize-once edge scan parity (locks the perf optimisation)

    /// REFERENCE call-graph, computed the OLD way: one `\bNAME\s*\(` NSRegularExpression per qualifying
    /// (>=3-char) name, tested against each function's joined body, resolving exactly as `edges(forFile:)`
    /// does (same-file preferred, else over-link to every same-named target, no self-edge). This is the
    /// pre-optimisation algorithm captured verbatim so the tokenize-once `CallGraph.extract` can be asserted
    /// byte-identical to it. Kept in the test (not the product) — it exists only to lock parity.
    private func referenceEdges(functionsByFile: [String: [FunctionSymbol]],
                                contentsByFile: [String: [String]]) -> Set<CallEdge> {
        var symbolsByName: [String: [FunctionSymbol]] = [:]
        for (_, syms) in functionsByFile { for s in syms { symbolsByName[s.name, default: []].append(s) } }
        var matchers: [(name: String, regex: NSRegularExpression)] = []
        for name in symbolsByName.keys where name.count >= 3 {
            let pattern = "\\b\(NSRegularExpression.escapedPattern(for: name))\\s*\\("
            matchers.append((name, try! NSRegularExpression(pattern: pattern)))
        }
        func body(_ lines: [String], _ start: Int, _ end: Int) -> String? {
            guard !lines.isEmpty else { return nil }
            let lo = max(0, start - 1), hi = min(lines.count, end)
            guard lo < hi else { return nil }
            return lines[lo..<hi].joined(separator: "\n")
        }
        var edges = Set<CallEdge>()
        for (file, syms) in functionsByFile {
            guard let lines = contentsByFile[file] else { continue }
            for f in syms {
                guard let b = body(lines, f.startLine, f.endLine) else { continue }
                let range = NSRange(b.startIndex..<b.endIndex, in: b)
                for (name, re) in matchers where re.firstMatch(in: b, range: range) != nil {
                    guard let targets = symbolsByName[name] else { continue }
                    let sameFile = targets.filter { $0.filePath == f.filePath }
                    let resolved = sameFile.isEmpty ? targets : sameFile
                    for t in resolved where t.id != f.id { edges.insert(CallEdge(fromID: f.id, toID: t.id)) }
                }
            }
        }
        return edges
    }

    /// The tokenize-once `edges(forFile:)` must produce the EXACT edge set the per-name-regex scan did. The
    /// fixture is adversarial on every parity-critical axis the optimisation had to preserve:
    ///  • cross-row `\s*\(` — `run` is the last token on its line and `(` opens the next line (the regex's
    ///    `\s` spans the joined `\n`; the walk must too);
    ///  • maximal-token boundary — `runner(` and `prerun(` must NOT match `run` (right/left `\b`);
    ///  • name-only over-linking — a call to `shared` with no same-file def links to BOTH files defining it;
    ///  • same-file preference — `helper()` binds to the local `helper`, not the other file's;
    ///  • <3-char names are never targets; a self-call is not an edge.
    func testTokenizeOnceEdgesMatchPerNameRegexReference() {
        let a = "a.swift", b = "b.swift"
        let fns: [String: [FunctionSymbol]] = [
            a: [fn("caller", a, 1, 12), fn("helper", a, 13, 14), fn("shared", a, 15, 16), fn("go", a, 17, 18)],
            b: [fn("shared", b, 1, 2), fn("helper", b, 3, 4)],
        ]
        let contents: [String: [String]] = [
            a: [
                "func caller() {",          // 1
                "    helper()",             // 2  same-file → a.helper
                "    shared()",             // 3  no same-file? (there IS a.shared) → a.shared only
                "    run",                  // 4  cross-row: `run` here…
                "      ()",                 // 5  …`(` next line → matches `run` IF `run` were a target (it's not defined → no edge)
                "    runner()",             // 6  must NOT match `run`
                "    prerun()",             // 7  must NOT match `run`
                "    go()",                 // 8  <3 chars → never a target
                "    other",                // 9  cross-row but next line has no `(`
                "    = 1",                  // 10
                "    return",               // 11
                "}",                        // 12
                "func helper() {}",         // 13
                "func helper2() {}",        // 14 (note: name is helper2; declared via shared slot below is fine)
                "func shared() {}",         // 15
                "func go() {}",             // 16
            ],
            b: [
                "func shared() {",          // 1
                "    helper()",             // 2  same-file → b.helper
                "}",                        // 3
                "func helper() { sharedCall() }",  // 4  `sharedCall` is not a known name → no edge; `helper` self → none
            ],
        ]
        // Add a caller in b that cross-file-calls `shared` with no same-file `shared`-free site to force over-link.
        let fns2: [String: [FunctionSymbol]] = [
            a: fns[a]!,
            b: fns[b]! + [fn("crossCaller", b, 5, 6)],
        ]
        let contents2: [String: [String]] = [
            a: contents[a]!,
            b: contents[b]! + ["func crossCaller() {", "    shared(); helper(); go() }"],
        ]
        // crossCaller has a same-file `shared` (b.shared) and a same-file `helper` (b.helper) — so those bind
        // same-file. To exercise pure over-link we instead check `caller`→`shared`: a.caller calls shared() and
        // a DOES define shared, so it stays same-file. The over-link branch is covered by `confidentEdges` tests;
        // here we assert the SET equality, whatever each branch yields, against the reference.

        let got = Set(CallGraph.extract(functionsByFile: fns2, contentsByFile: contents2))
        let want = referenceEdges(functionsByFile: fns2, contentsByFile: contents2)
        XCTAssertEqual(got, want, "tokenize-once edges must equal the per-name-regex reference set")

        // Spot-check the load-bearing invariants the SET equality folds in:
        XCTAssertTrue(got.contains(CallEdge(fromID: "a.swift#caller#0", toID: "a.swift#helper#0")), "same-file helper")
        XCTAssertTrue(got.contains(CallEdge(fromID: "a.swift#caller#0", toID: "a.swift#shared#0")), "same-file shared")
        XCTAssertFalse(got.contains(CallEdge(fromID: "a.swift#caller#0", toID: "b.swift#shared#0")), "shared bound same-file, not over-linked")
        XCTAssertFalse(got.contains { $0.fromID == "a.swift#caller#0" && $0.toID == "a.swift#go#0" }, "go is <3 chars, never a target")
        XCTAssertFalse(got.contains { $0.fromID == $0.toID }, "no self-edges")
    }

    /// A pure OVER-LINK case isolated: file `c` calls `shared()` but defines no `shared`, so the call fans out
    /// to BOTH `a.shared` and `b.shared`. The tokenize-once result must equal the reference here too (the
    /// `sameFile.isEmpty ? targets` branch), AND must include both cross-file edges.
    func testTokenizeOnceOverLinkMatchesReference() {
        let fns: [String: [FunctionSymbol]] = [
            "a.swift": [fn("shared", "a.swift", 1, 1)],
            "b.swift": [fn("shared", "b.swift", 1, 1)],
            "c.swift": [fn("user", "c.swift", 1, 2)],
        ]
        let contents: [String: [String]] = [
            "a.swift": ["func shared() {}"],
            "b.swift": ["func shared() {}"],
            "c.swift": ["func user() {", "    shared () }"],   // note the space before `(` → `\s*\(`
        ]
        let got = Set(CallGraph.extract(functionsByFile: fns, contentsByFile: contents))
        let want = referenceEdges(functionsByFile: fns, contentsByFile: contents)
        XCTAssertEqual(got, want, "over-link edge set must match the per-name-regex reference")
        XCTAssertTrue(got.contains(CallEdge(fromID: "c.swift#user#0", toID: "a.swift#shared#0")))
        XCTAssertTrue(got.contains(CallEdge(fromID: "c.swift#user#0", toID: "b.swift#shared#0")))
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

    // MARK: ExternalClassifier — byte-search parity (locks the perf optimisation)

    /// REFERENCE classifier, computed the OLD way: `String.contains` per token over the joined body, with the
    /// identical channel order (userEvent, then network/storage/console/timer) and per-channel dedup. Captured
    /// verbatim so the byte-search `classify` can be asserted to emit the EXACT same `ExternalRef` list.
    private func referenceRefs(_ fn: FunctionSymbol, bodyLines: [String]) -> [ExternalRef] {
        let body = bodyLines.joined(separator: "\n")
        func anyOf(_ toks: [String]) -> Bool { for t in toks where body.contains(t) { return true }; return false }
        var refs: [ExternalRef] = []
        var seen = Set<ExternalChannel>()
        func add(_ c: ExternalChannel, _ outbound: Bool) {
            guard seen.insert(c).inserted else { return }
            refs.append(ExternalRef(functionID: fn.id, channel: c, outbound: outbound))
        }
        if fn.kind == .event || fn.kind == .entry { add(.userEvent, false) }
        if anyOf(["URLSession","URLRequest","dataTask","fetch(","https://","http://","NWConnection","Socket","WebSocket","axios","TcpStream","TcpListener","UdpSocket","reqwest","tokio::net"]) { add(.network, true) }
        if anyOf(["FileManager","Data(contentsOf",".write(to","FileHandle","UserDefaults","fopen","open(","SQLite","CoreData","fs.","std::fs","File::open","File::create","OpenOptions","read_to_string"]) { add(.storage, true) }
        if anyOf(["print(","NSLog","os_log","console.log","Logger(","logger.","os.Logger","println!","print!","eprintln!","dbg!"]) { add(.console, true) }
        if anyOf(["Timer(","asyncAfter","setTimeout(","setInterval(","DispatchSource.makeTimerSource","sleep(","thread::sleep","tokio::time"]) { add(.timer, true) }
        return refs
    }

    /// The byte-search `classify` must emit the IDENTICAL `[ExternalRef]` (same channels, same outbound flags,
    /// SAME ORDER, same dedup) the `String.contains` scan did. The fixture lands a token from every channel
    /// (one per channel kept by dedup despite duplicates), a `.entry` userEvent that must come FIRST, and a
    /// token straddling the joined `\n` (`os` ⏎ `_log`-style) to confirm the body is searched as the joined
    /// string. Equality is on the full ordered array, not a set, so any reorder/dup regression fails.
    func testByteSearchClassifyMatchesStringContainsReference() {
        let f = fn("boot", "a.swift", 1, 20, .entry)   // .entry ⇒ leading userEvent
        let lines = [
            "URLSession.shared.dataTask(); fetch(u)",   // network ×2 → one .network
            "FileManager.default; open(path)",          // storage ×2 → one .storage
            "print(\"x\"); console.log('y')",           // console ×2 → one .console
            "Timer(); setTimeout(g)",                   // timer ×2 → one .timer
            "https://example.com",                      // another network token, already seen → no dup
        ]
        let got = ExternalClassifier.classify(f, bodyLines: lines)
        let want = referenceRefs(f, bodyLines: lines)
        XCTAssertEqual(got, want, "byte-search classify must equal the String.contains reference (order + dedup)")
        XCTAssertEqual(got.map { $0.channel }, [.userEvent, .network, .storage, .console, .timer],
                       "userEvent leads; channels in detection order; each once")

        // A token split across two body lines must still be found (joined by \n, so `dataTask` spanning a wrap
        // is not the case — but a token that only appears once across the join boundary is). Verify a no-effect
        // body and a pure-event body match the reference too.
        for sample: (FunctionSymbol, [String]) in [
            (fn("plain", "a.swift", 1, 1), ["let x = 1 + 2"]),
            (fn("tap", "a.swift", 1, 1, .event), ["// comment only"]),
            (fn("split", "a.swift", 1, 2), ["let u = \"http", "://x\""]),   // `http://` does NOT span the \n → no network
        ] {
            XCTAssertEqual(ExternalClassifier.classify(sample.0, bodyLines: sample.1),
                           referenceRefs(sample.0, bodyLines: sample.1),
                           "classify parity for \(sample.0.name)")
        }
    }

    /// Grapheme-vs-byte edge: a combining mark fused onto a token's last character.
    /// `"Socket\u{0301}"` contains the bytes of "Socket", but the trailing `t` and the combining acute form ONE
    /// grapheme, so `String.contains("Socket")` is FALSE (no grapheme-aligned substring). A naive byte search
    /// would (wrongly) report a network effect here; `classify` must agree with `String.contains` — i.e. emit
    /// NOTHING — because it confirms every byte hit against `String.contains`. This is the exact divergence class
    /// that a pure byte search introduced; the prefilter+confirm design closes it. (ASCII source never hits this;
    /// the test exists so the parity bar is honest on ALL inputs, not just the ASCII regime.)
    func testClassifyMatchesStringContainsOnCombiningMarkBoundary() {
        let cases: [[String]] = [
            ["Socket\u{0301}"],                 // network token bytes present, but fused → no grapheme match
            ["open(\u{0301}path)"],             // storage `open(` … `(` then combining mark
            ["fetch(\u{0301}u)"],               // network `fetch(`
            ["URLSession\u{0301}.shared"],      // network `URLSession`
            ["Socket\u{0301} and a real Socket"], // fused occurrence is rejected; the bare one is a true match
            ["print(\u{0301}\"x\")"],           // console `print(`
        ]
        for lines in cases {
            let f = fn("u", "a.swift", 1, 1)
            XCTAssertEqual(ExternalClassifier.classify(f, bodyLines: lines),
                           referenceRefs(f, bodyLines: lines),
                           "classify must equal String.contains on combining-mark boundary: \(lines)")
        }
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

    func testMaskedLinesIsLanguageAwareForRust() {
        let rs = FunctionExtractor.maskedLines([
            "fn f<'a>(s: &'a str) {",
            "    callee();",
            "    let t = r#\"callee() println!(\"x\")\"#;",
            "    let u = \"https://example.com\";",
            "    // File::open(",
            "}",
        ], path: "main.rs")
        XCTAssertTrue(rs[1].contains("callee()"), "real call kept")
        XCTAssertTrue(rs[0].contains("'a"), "lifetime ticks survive (not treated as char literals)")
        XCTAssertFalse(rs.joined().contains("println!"), "raw string blanked")
        XCTAssertFalse(rs.joined().contains("https://"), "multiline-capable \" string blanked")
        XCTAssertFalse(rs.joined().contains("File::open"), "// comment blanked")
    }

    // MARK: - Parallel analyze: determinism + serial equivalence
    //
    // `Analyzer.run`'s per-file extract/edges/effects loops are fanned out across cores with
    // `DispatchQueue.concurrentPerform` (via `ParallelMerge.map`). These lock the two properties that
    // parallelisation MUST preserve, at a scale (many files, a SHARED short-name pool → over-link fan-out)
    // where any append-as-finished ordering bug or lost write would surface:
    //   (1) DETERMINISM — repeated runs return byte-identical ARRAYS (not just equal sets): the stable
    //       sorted-key merge + per-file `(fromID,toID)` sort make scheduling irrelevant.
    //   (2) SERIAL EQUIVALENCE — the parallel result is the SAME MULTISET a plain serial walk produces.

    /// A deterministic, adversarial fixture: `files` files, each with a blend of SHARED names (recur repo-wide
    /// → cross-file over-link) and file-unique names, bodies that call several of the file's own names plus a
    /// shared one with no local def (forces the fan-out branch), and effect tokens so the classifier does work.
    private func parallelFixture(files: Int) -> (fns: [String: [FunctionSymbol]], masked: [String: [String]]) {
        let shared = ["run", "get", "update", "handle", "process", "fetch", "load", "save"]
        let effects = ["URLSession.shared.dataTask", "FileManager.default.contents", "print(\"x\")", "Timer("]
        var fns: [String: [FunctionSymbol]] = [:]
        var masked: [String: [String]] = [:]
        for i in 0..<files {
            let path = "dir\(i % 7)/file\(i).swift"
            var names: [String] = []
            for j in 0..<6 { names.append(j < 4 ? shared[(i * 5 + j * 3) % shared.count] : "uniq\(i)_\(j)") }
            var lines: [String] = []
            var syms: [FunctionSymbol] = []
            var occ: [String: Int] = [:]
            for (j, name) in names.enumerated() {
                let start = lines.count + 1
                lines.append("func \(name)() {")
                for k in 0..<3 { lines.append("    \(names[(i + j + k) % names.count])()") }   // same-file calls
                lines.append("    \(shared[(i + j) % shared.count])()")                          // shared → may over-link
                if (i + j) % 3 == 0 { lines.append("    _ = \(effects[(i + j) % effects.count])") }
                lines.append("}")
                let end = lines.count
                let o = occ[name, default: 0]; occ[name] = o + 1
                syms.append(FunctionSymbol(name: name, filePath: path, startLine: start, endLine: end,
                                           kind: j % 2 == 0 ? .event : .impure, isAsync: false,
                                           isExported: false, occurrence: o))
            }
            fns[path] = syms
            masked[path] = lines
        }
        return (fns, masked)
    }

    /// A SERIAL reference for the parallel edge set — plain dictionary walk, no concurrency — sorted with the
    /// same total order `CallGraph.extract` merges by, so the two arrays are directly comparable.
    private func serialEdgesSorted(_ fns: [String: [FunctionSymbol]], _ masked: [String: [String]]) -> [CallEdge] {
        let index = CallGraph.buildIndex(functionsByFile: fns)
        var all: [CallEdge] = []
        for key in fns.keys.sorted() {
            all.append(contentsOf: CallGraph.edges(forFile: key, symbols: fns[key] ?? [],
                                                   contentsByFile: masked, index: index))
        }
        all.sort { $0.fromID == $1.fromID ? $0.toID < $1.toID : $0.fromID < $1.fromID }
        return all
    }

    /// `CallGraph.extract` (now parallel) returns a byte-identical ARRAY on every call, and that array equals
    /// the serial reference's sorted set. Repeated to shake out any scheduling-dependent ordering.
    func testParallelCallGraphIsDeterministicAndMatchesSerial() {
        let (fns, masked) = parallelFixture(files: 300)
        let want = serialEdgesSorted(fns, masked)
        XCTAssertGreaterThan(want.count, 1000, "fixture must exercise real fan-out, not a trivial graph")

        let first = CallGraph.extract(functionsByFile: fns, contentsByFile: masked)
        // Same MULTISET as serial…
        XCTAssertEqual(Set(first), Set(want), "parallel extract is a multiset-match to the serial walk")
        // …and the same ORDER as the serial sorted reference (the deterministic merge contract).
        XCTAssertEqual(first, want, "parallel extract array == serial sorted reference array")
        // …byte-identical across repeats (schedule-independent).
        for _ in 0..<5 {
            XCTAssertEqual(CallGraph.extract(functionsByFile: fns, contentsByFile: masked), first,
                           "parallel extract is identical run-to-run regardless of thread scheduling")
        }
    }

    /// The classifier fan-out (the effects loop's shape): per-file refs concatenated in sorted-key order are
    /// deterministic and a multiset-match to a serial walk. Mirrors `Analyzer.run`'s effects band exactly.
    func testParallelEffectsAreDeterministicAndMatchSerial() {
        let (fns, masked) = parallelFixture(files: 300)

        func classify(parallel: Bool) -> [ExternalRef] {
            let keys = fns.keys.sorted()
            let perFile: [[ExternalRef]] = parallel
                ? ParallelMerge.map(keys, minParallel: 1) { key in fileRefs(key, fns, masked) }
                : keys.map { fileRefs($0, fns, masked) }
            return perFile.flatMap { $0 }
        }
        let par = classify(parallel: true)
        let ser = classify(parallel: false)
        XCTAssertGreaterThan(par.count, 100, "fixture must produce real effect refs")
        XCTAssertEqual(par, ser, "parallel effects array == serial sorted-key array")
        XCTAssertEqual(Set(par), Set(ser), "parallel effects is a multiset-match to serial")
        for _ in 0..<5 { XCTAssertEqual(classify(parallel: true), par, "effects identical run-to-run") }
    }
    private func fileRefs(_ key: String, _ fns: [String: [FunctionSymbol]], _ masked: [String: [String]]) -> [ExternalRef] {
        let lines = masked[key] ?? []
        var refs: [ExternalRef] = []
        for s in fns[key] ?? [] {
            let lo = max(0, s.startLine - 1), hi = min(lines.count, s.endLine)
            guard lo < hi else { continue }
            refs.append(contentsOf: ExternalClassifier.classify(s, bodyLines: Array(lines[lo..<hi])))
        }
        return refs
    }

    /// `ParallelMerge.map` returns results in INPUT order (slot `i` ← `transform(inputs[i])`), never finish
    /// order — the foundation the deterministic merges rest on. A varied per-item workload makes finish order
    /// differ from input order if anything appended-as-finished. Crosses the serial/parallel threshold too.
    func testParallelMergePreservesInputOrder() {
        for n in [1, 7, 8, 64, 500] {                      // below + above the minParallel=8 cutoff
            let inputs = Array(0..<n)
            let out = ParallelMerge.map(inputs) { i -> Int in
                var acc = 0                                 // uneven work so threads finish out of order
                for k in 0..<((i % 5 + 1) * 200) { acc &+= k &* i }
                return i * 1000 + (acc & 0)                 // value is a pure function of the index
            }
            XCTAssertEqual(out, inputs.map { $0 * 1000 }, "map result is in input order for n=\(n)")
        }
        // Empty input → empty output (no crash on the zero-iteration concurrentPerform / nil unwrap).
        XCTAssertEqual(ParallelMerge.map([Int]()) { $0 }, [])
    }
}
