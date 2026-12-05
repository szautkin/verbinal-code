import XCTest
import TestSupport
@testable import VerbinalCode

/// Blueprint Mode Phase 4 — the compilers: golden files for the sign-up chain, byte determinism, a change that touches
/// only what it changes (R9), hand edits kept and stale files removed (R10), PSL that uses only PSL's keywords (R11),
/// rules that judge code the right way round (R1) and never clobber the person's (R13), and the tools end to end.
@MainActor
final class PSLCompilerTests: XCTestCase {
    private let catalog = ShapeCatalog.builtInOnly
    private var root: String!
    override func setUp() async throws {
        root = try TempDir.make("verbinal-pslc-")
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root!) }
    }
    private func context(_ g: BlueprintGraph) -> BlueprintCompileContext { BlueprintCompileContext(g, catalog: catalog) }
    private func all(_ c: BlueprintCompileContext) -> [String: String] { PSLCompiler.compile(c).merging(PlanCompiler.compile(c)) { a, _ in a } }

    // MARK: golden

    func testTheSignupChainCompilesToItsGoldenFiles() throws {
        let c = context(try BlueprintFixtures.signup())
        let files = all(c)
        XCTAssertEqual(files.keys.sorted(), ["spec/ARCHITECTURE.md", "spec/IMPLEMENTATION_PLAN.md", "spec/flows/user_signup.psl",
                                             "spec/interfaces/contracts.psl", "spec/modules/account_store.psl", "spec/modules/entry_signup.psl",
                                             "spec/modules/route_dashboard.psl", "spec/modules/validate_access.psl"])
        for (path, text) in files { BlueprintFixtures.assertGolden(Data(text.utf8), "golden/" + path) }
        let packet = try XCTUnwrap(PlanCompiler.packet("account_store", c))
        let data = try JSONSerialization.data(withJSONObject: packet.json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        BlueprintFixtures.assertGolden(data + Data("\n".utf8), "golden/packet-account_store.json")
    }

    func testCompilingIsAPureFunctionOfTheBlueprint() throws {
        let g = try BlueprintFixtures.signup()
        XCTAssertEqual(all(context(g)), all(context(g)))
        var shuffled = g; shuffled.nodes.reverse(); shuffled.edges.reverse()
        XCTAssertEqual(all(context(shuffled)), all(context(g)), "the order parts were added in changes nothing")
    }

    func testTheBuildOrderIsFoundationFirst() throws {
        let c = context(try BlueprintFixtures.signup())
        XCTAssertEqual(c.buildOrder, ["account_store", "route_dashboard", "validate_access", "entry_signup"],
                       "what is called before its caller; a flow's source before its consumer")
        XCTAssertEqual(c.flowOrder, ["entry_signup", "validate_access", "account_store", "route_dashboard"])
    }

    // MARK: R9 — a change reaches only what it changes

    func testAddingAPartRewritesOnlyItsOwnFileAndItsNeighbours() throws {
        let g = try BlueprintFixtures.signup()
        var g2 = g
        g2.nodes.append(BlueprintNode(id: "dashboard_view", shapeID: "view", name: "Dashboard", intent: "Shows the new account's dashboard."))
        g2.edges.append(BlueprintEdge(from: "route_dashboard", to: "dashboard_view", fromPort: "granted", label: "AccountSummary"))
        let a = all(context(g)), b = all(context(g2))
        let changed = Set(b.keys.filter { a[$0] != b[$0] })
        XCTAssertEqual(changed, ["spec/modules/dashboard_view.psl", "spec/modules/route_dashboard.psl", "spec/interfaces/contracts.psl",
                                 "spec/flows/user_signup.psl", "spec/ARCHITECTURE.md", "spec/IMPLEMENTATION_PLAN.md"])
        for id in ["entry_signup", "validate_access", "account_store"] {
            XCTAssertEqual(a["spec/modules/\(id).psl"], b["spec/modules/\(id).psl"], "\(id)'s spec is untouched — no renumbering")
        }
    }

    // MARK: R10 — hand edits kept, stale files removed, other files never touched

    func testHandEditsAreKeptStaleFilesRemovedAndOtherFilesLeftAlone() throws {
        let g = try BlueprintFixtures.signup()
        let files = all(context(g))
        var r = SpecFiles.write(files, root: root)
        XCTAssertEqual(r.written.count, files.count)
        r = SpecFiles.write(files, root: root)
        XCTAssertEqual(r.written, []); XCTAssertEqual(r.unchanged.count, files.count, "a second compile writes nothing")

        let edited = root + "/spec/modules/validate_access.psl"
        try (String(contentsOfFile: edited, encoding: .utf8) + "NOTE: by hand\n").write(toFile: edited, atomically: true, encoding: .utf8)
        try "my own notes\n".write(toFile: root + "/spec/NOTES.md", atomically: true, encoding: .utf8)
        var g2 = g
        g2.nodes[g2.nodes.firstIndex { $0.id == "validate_access" }!].intent = "Validate against the access policy, then grant or deny."
        g2.nodes.removeAll { $0.id == "route_dashboard" }; g2.edges.removeAll { $0.to == "route_dashboard" }
        r = SpecFiles.write(all(context(g2)), root: root)
        XCTAssertEqual(r.keptEdited, ["spec/modules/validate_access.psl"], "the hand edit is kept")
        XCTAssertTrue(try String(contentsOfFile: edited, encoding: .utf8).hasSuffix("NOTE: by hand\n"))
        XCTAssertEqual(r.removed, ["spec/modules/route_dashboard.psl"], "the removed part's spec goes")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root + "/spec/NOTES.md"), "a file that isn't the compiler's is never touched")
        r = SpecFiles.write(all(context(g2)), root: root, overwrite: true)
        XCTAssertTrue(r.written.contains("spec/modules/validate_access.psl"), "overwrite: true replaces it")
        XCTAssertEqual(SpecFiles.state(of: try String(contentsOfFile: edited, encoding: .utf8)), .ours(edited: false))
    }

    // MARK: R11 — only PSL's own keywords

    func testEveryLineUsesOnlyPSLKeywords() throws {
        let folder = BlueprintFixtures.folder.deletingLastPathComponent().appendingPathComponent("psl")
        let reference = try ["keyword-inventory.md", "grammar-summary.md"].map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }.joined()
        let phrase = try NSRegularExpression(pattern: "[A-Z][A-Z_]+(?: [A-Z][A-Z_]+)*")
        let known = Set(phrase.matches(in: reference, range: NSRange(reference.startIndex..., in: reference)).map { String(reference[Range($0.range, in: reference)!]) })
        var g = try BlueprintFixtures.signup()   // every role, so every emitter runs
        g.nodes += [BlueprintNode(id: "dashboard_view", shapeID: "view", name: "Dashboard", intent: "Shows the dashboard."),
                    BlueprintNode(id: "mail_gateway", shapeID: "external", name: "Mail", intent: "Sends the welcome mail.",
                                  contracts: BlueprintContracts(throwsErrors: [BlueprintErrorSpec(name: "MailDown", when: "the provider times out")]))]
        g.edges += [BlueprintEdge(from: "route_dashboard", to: "dashboard_view", fromPort: "granted", label: "AccountSummary"),
                    BlueprintEdge(from: "validate_access", to: "mail_gateway", label: "WelcomeMail", cancelPolicy: "drop the mail")]
        var unknown: [String] = []
        for (path, text) in PSLCompiler.compile(context(g)) {
            for line in text.split(separator: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                guard let first = t.first, first.isUppercase, !t.hasPrefix("--") else { continue }   // fields, steps, arms, comments
                guard let m = phrase.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), m.range.location == 0 else { continue }
                let lead = String(t[Range(m.range, in: t)!])
                var words = lead.split(separator: " ").map(String.init)
                var ok = false
                while !words.isEmpty { if known.contains(words.joined(separator: " ")) { ok = true; break }; words.removeLast() }
                if !ok { unknown.append("\(path): \(t)") }
            }
        }
        XCTAssertEqual(unknown, [], "a line that leads with a word PSL doesn't have")
    }

    // MARK: R1 / R13 — the rules

    func testTheRulesJudgeTheRealDirectionAndKeepThePersonsOwn() throws {
        let c = context(try BlueprintFixtures.signup())
        let set = RuleDeriver.merged(RuleDeriver.rules(c), into: DependencyRuleSet(rules: [DependencyRule(from: "tag:legacy", to: "*", allow: true, why: "mine")]))
        func verdict(_ a: String, _ b: String) -> DependencyRuleSet.Verdict {
            func island(_ id: String) -> (key: String, name: String, tags: [String]) {
                let n = c.byID[id]!
                return (BlueprintProjection.slabID(id), n.name, [id, BlueprintProjection.roleTag(n.shapeID), BlueprintProjection.tag])
            }
            return set.verdict(from: island(a), to: island(b)).verdict
        }
        XCTAssertEqual(verdict("route_dashboard", "account_store"), .allowed, "the router reads the store's outcome (a flow)")
        XCTAssertEqual(verdict("account_store", "route_dashboard"), .breaks, "the store never knows the router")
        XCTAssertEqual(verdict("entry_signup", "validate_access"), .allowed, "a call")
        XCTAssertEqual(verdict("validate_access", "entry_signup"), .breaks, "a process never depends on an entry")
        XCTAssertEqual(verdict("entry_signup", "account_store"), .breaks, "an entry never reaches the store")
        XCTAssertEqual(set.rules.last?.why, "mine", "the person's own rule stays, after the blueprint's")
        XCTAssertTrue(set.defaultAllow, "and the person's default is theirs")
        let again = RuleDeriver.merged(RuleDeriver.rules(c), into: set)
        XCTAssertEqual(again, set, "compiling again replaces the blueprint's rules, nothing more")
    }

    // MARK: the tools, end to end

    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("pslc"),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: root + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: root, name: "pslc")
        m.repo = RepoModel(root: root, files: [])
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        m.workDidChangeByApp()
        return m
    }
    private func tool(_ m: AppModel, _ name: String, _ args: [String: Any] = [:]) -> String {
        VerbinalTools.all(model: m).first { $0.name == name }!.invoke(args)
    }

    func testCompileThenBuildFromThePlanAndPackets() throws {
        let m = model()
        m.applyBlueprint(try BlueprintFixtures.signup())
        XCTAssertEqual(ToolClass.resolve("compile_blueprint", [:], fileExists: { FileManager.default.fileExists(atPath: self.root + "/" + $0) },
                                         madeByAssistant: { _ in false }), .change(.newFiles))
        let r = tool(m, "compile_blueprint")
        XCTAssertTrue(r.hasPrefix("compiled 8 spec files: 8 written"), r)
        XCTAssertTrue(r.contains("walk-throughs: blueprint-user-signup"), r)
        XCTAssertTrue(tool(m, "compile_blueprint").hasPrefix("compiled 8 spec files: 0 written, 8 unchanged"))
        XCTAssertEqual(ToolClass.resolve("compile_blueprint", [:], fileExists: { FileManager.default.fileExists(atPath: self.root + "/" + $0) },
                                         madeByAssistant: { _ in false }), .change(.overwriteCode))
        XCTAssertTrue(m.overlay.dependencyRules.rules.first?.why?.hasPrefix(RuleDeriver.mark) == true)

        let plan = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(tool(m, "get_build_plan").utf8)) as? [String: Any])
        XCTAssertEqual(plan["order"] as? [String], ["account_store", "route_dashboard", "validate_access", "entry_signup"])
        let packet = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(tool(m, "get_build_packet", ["nodeId": "account_store"]).utf8)) as? [String: Any])
        XCTAssertTrue((packet["roleSystemPrompt"] as? String)?.hasPrefix("ROLE: Persistence & Identity Store Node") == true)
        XCTAssertEqual((packet["upstreamContracts"] as? [[String: String]])?.first?["from"], "validate_access")
        XCTAssertTrue((packet["acceptanceTests"] as? [String])?.contains("Raises DuplicateAccountError when username or email already exists in store") == true)
        XCTAssertTrue(tool(m, "get_build_packet", ["nodeId": "acount_store"]).contains("did you mean “account_store”"))

        // The walk-through it saved plays on the board: one step per part, framed on its slab.
        XCTAssertFalse(tool(m, "play_code_flow", ["slug": "blueprint-user-signup"]).hasPrefix(ToolOutcome.fail("")))
        XCTAssertEqual(m.codeFlow?.spec.steps.map(\.focus), ["slab:bp-entry_signup", "slab:bp-validate_access", "slab:bp-account_store", "slab:bp-route_dashboard"])
        _ = tool(m, "end_code_flow", ["keep": false])

        // A loop the blueprint didn't mark: refused, nothing written.
        var bad = try BlueprintFixtures.signup()
        bad.edges.append(BlueprintEdge(from: "route_dashboard", to: "entry_signup", label: "Retry"))
        m.applyBlueprint(bad)
        let refused = tool(m, "compile_blueprint")
        XCTAssertTrue(refused.contains("BP-E04"), refused)
    }
}
