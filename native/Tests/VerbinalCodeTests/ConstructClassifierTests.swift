import XCTest
@testable import VerbinalCode

/// The construct classifier (shape grammar §3): deterministic role recovery from name / folder / structure
/// signals, confidence that's faint when unsure, and the role→shape grammar mapping (§4).
final class ConstructClassifierTests: XCTestCase {
    private func fn(_ name: String, file: String = "a.swift", kind: FunctionKind = .impure,
                   async: Bool = false, loc: Int = 10) -> FunctionSymbol {
        FunctionSymbol(name: name, filePath: file, startLine: 1, endLine: loc, kind: kind,
                       isAsync: async, isExported: false)
    }
    private func classify(_ f: FunctionSymbol, fanIn: Int = 0, fanOut: Int = 0,
                          effects: Set<ExternalChannel> = []) -> Classification {
        ConstructClassifier.classify(ConstructClassifier.features(f, fanIn: fanIn, fanOut: fanOut, effects: effects))
    }

    func testTokenizeSplitsCamelAndSnake() {
        XCTAssertEqual(ConstructClassifier.tokenize("handleTapEvent"), ["handle", "tap", "event"])
        XCTAssertEqual(ConstructClassifier.tokenize("make_user"), ["make", "user"])
        XCTAssertEqual(ConstructClassifier.tokenize("main"), ["main"])
    }

    // The handler/factory verb tables are SHARED with the function extractor (`RoleLexicon`) — one source of
    // truth, so the kind layer and the construct layer can't drift. Lock both the table contents and that
    // every shared verb actually drives its role here (factory's extra `init` term is classifier-local).
    func testSharedRoleLexiconDrivesClassification() {
        XCTAssertEqual(RoleLexicon.factoryVerbs, ["make", "create", "build", "new"])
        XCTAssertEqual(RoleLexicon.handlerVerbs, ["on", "handle"])
        for verb in RoleLexicon.factoryVerbs {
            XCTAssertEqual(classify(fn("\(verb)Thing")).construct, .factory, "\(verb)* → factory")
        }
        for verb in RoleLexicon.handlerVerbs {
            XCTAssertEqual(classify(fn("\(verb)Thing")).construct, .handler, "\(verb)* → handler")
        }
        XCTAssertEqual(classify(fn("initThing")).construct, .factory, "classifier-local `init` verb still factory")
    }

    // Golden: one representative input per Construct role lands on that role. This pins the scoring so a weight
    // edit that silently moves a canonical case is caught. (godObject uses explicit fan-in/out; the rest use
    // name + folder + kind/effect signals.)
    func testGoldenClassificationPerRole() {
        // reducer — pure + reduce* name.
        XCTAssertEqual(classify(fn("reduceState", kind: .pure)).construct, .reducer)
        // valueObject — `with*` name in a value-objects folder.
        XCTAssertEqual(classify(fn("withDefaults", file: "src/valueobjects/Money.swift")).construct, .valueObject)
        // factory — create* name.
        XCTAssertEqual(classify(fn("createSession")).construct, .factory)
        // entity — load* name in a models folder.
        XCTAssertEqual(classify(fn("loadAccount", file: "src/models/Account.swift")).construct, .entity)
        // useCase — strong fan-out (8 callees), impure → orchestration on its own.
        XCTAssertEqual(classify(fn("orchestrate"), fanOut: 8).construct, .useCase)
        // port — send* name in a ports folder.
        XCTAssertEqual(classify(fn("sendMessage", file: "src/ports/Bus.swift")).construct, .port)
        // adapter — to* name.
        XCTAssertEqual(classify(fn("toJSON")).construct, .adapter)
        // handler — handle* name.
        XCTAssertEqual(classify(fn("handleTap")).construct, .handler)
        // entryPoint — main + .entry kind.
        XCTAssertEqual(classify(fn("main", kind: .entry)).construct, .entryPoint)
        // godObject — heavily depended-on AND branchy.
        XCTAssertEqual(classify(fn("hub", file: "core/Hub.swift", loc: 120), fanIn: 6, fanOut: 6).construct, .godObject)
        // isr — interrupts folder + a timer effect.
        XCTAssertEqual(classify(fn("service", file: "src/isr/Vec.swift"), effects: [.timer]).construct, .isr)
        // eventLog — emit* name.
        XCTAssertEqual(classify(fn("emitEvent")).construct, .eventLog)
        // actor — actors folder + async (name `tick` carries no lexicon signal, so the folder+async win).
        XCTAssertEqual(classify(fn("tick", file: "src/actors/Worker.swift", kind: .impure, async: true)).construct, .actor)
        // component — .component kind.
        XCTAssertEqual(classify(fn("Card", kind: .component)).construct, .component)
    }

    func testHandlerFactoryReducerAdapterFromName() {
        XCTAssertEqual(classify(fn("handleTap")).construct, .handler)
        XCTAssertEqual(classify(fn("render", kind: .event)).construct, .handler)
        XCTAssertEqual(classify(fn("createSession")).construct, .factory)
        XCTAssertEqual(classify(fn("reduceState", kind: .pure)).construct, .reducer)
        XCTAssertEqual(classify(fn("toJSON")).construct, .adapter)
    }

    func testEntryPointAndGodObject() {
        XCTAssertEqual(classify(fn("main", kind: .entry)).construct, .entryPoint)
        let hub = classify(fn("process", file: "core/Hub.swift", loc: 120), fanIn: 9, fanOut: 9)
        XCTAssertEqual(hub.construct, .godObject, "high fan-in AND fan-out → a hub")
    }

    func testPortFromFolderPlusAsync() {
        XCTAssertEqual(classify(fn("request", file: "src/ports/Api.swift", async: true)).construct, .port)
    }

    func testUnclassifiedIsPlainAndFaint() {
        let c = classify(fn("doStuff"))
        XCTAssertEqual(c.construct, .plain)
        XCTAssertEqual(c.confidence, 0.25, accuracy: 0.001, "unclassified → faint")
    }

    func testConfidenceClearsFloorWhenClassified() {
        XCTAssertEqual(classify(fn("reduceTree", kind: .pure)).confidence, 0.8458, accuracy: 0.001,
            "reducer score 3.0 (reduce name +2, .pure +1), runner-up valueObject 0.5 → 0.30 + 0.45·min(1,3/4) + 0.25·((3-0.5)/3)")
    }

    func testGrammarMappingAndNewShapesReachable() {
        XCTAssertEqual(Construct.reducer.shape, .octahedron)
        XCTAssertEqual(Construct.port.shape, .torus)
        XCTAssertEqual(Construct.godObject.shape, .spikedSphere)
        XCTAssertEqual(Construct.plain.shape, .prism)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: Construct.allCases.map { ($0, $0.shape) }),
            [.reducer: .octahedron, .valueObject: .icosahedron, .factory: .frustum, .entity: .sphere,
             .useCase: .cylinder, .port: .torus, .adapter: .cone, .handler: .cappedPrism,
             .entryPoint: .pyramid, .godObject: .spikedSphere, .isr: .shard, .eventLog: .strata,
             .actor: .capsule, .component: .panel, .plain: .prism],
            "each construct maps to its exact home shape (role-isomorphism §4)")
    }

    func testClassifyAllIsDeterministicAndKeyedById() {
        let fns = ["a.swift": [fn("handleClick"), fn("createX")]]
        let r1 = ConstructClassifier.classifyAll(functionsByFile: fns, callEdges: [], externalRefs: [])
        let r2 = ConstructClassifier.classifyAll(functionsByFile: fns, callEdges: [], externalRefs: [])
        XCTAssertEqual(r1, r2, "same graph in → same labels out")
        XCTAssertEqual(r1["a.swift#handleClick#0"]?.construct, .handler)
        XCTAssertEqual(r1["a.swift#createX#0"]?.construct, .factory)
    }

    /// Fan-in/out come from the call graph, lifting a heavy orchestrator that names give no hint of.
    func testOrchestratorFromFanOut() {
        let edges = (0..<8).map { CallEdge(fromID: "a.swift#run#0", toID: "b.swift#step\($0)#0") }
        let r = ConstructClassifier.classifyAll(functionsByFile: ["a.swift": [fn("run")]],
                                                callEdges: edges, externalRefs: [])
        XCTAssertEqual(r["a.swift#run#0"]?.construct, .useCase, "8+ callees, impure → orchestration")
    }

    // The name-only over-linking must NOT manufacture a god object. `hub` "calls" a common name `tick` that
    // exists in many files, AND many files "call" `hub`'s common name — under raw fan that clears the godObject
    // bar (fanIn>=6 && fanOut>=6). Classification counts only CONFIDENT edges, so the ambiguous cross-file fan
    // is discounted and `hub` is NOT a god object.
    func testGodObjectNotManufacturedByAmbiguousNames() {
        // `tick` is defined in 6 files (ambiguous); `hub` is defined in 6 files too (so inbound `hub` links are
        // ambiguous cross-file as well). The real graph here has NO confident hub.
        var fns: [String: [FunctionSymbol]] = ["core.swift": [fn("hub", file: "core.swift", loc: 120)]]
        var edges: [CallEdge] = []
        for i in 0..<6 {
            let f = "m\(i).swift"
            fns[f] = [fn("tick", file: f), fn("hub", file: f)]
            edges.append(CallEdge(fromID: "core.swift#hub#0", toID: "\(f)#tick#0"))   // fanOut blow-up (ambiguous)
            edges.append(CallEdge(fromID: "\(f)#tick#0", toID: "core.swift#hub#0"))   // fanIn blow-up (hub ambiguous)
        }
        let r = ConstructClassifier.classifyAll(functionsByFile: fns, callEdges: edges, externalRefs: [])
        XCTAssertNotEqual(r["core.swift#hub#0"]?.construct, .godObject,
                          "ambiguous 3-char-name fan must not fabricate a god object")

        // Control: the SAME shape with uniquely-named callees/callers IS a confident hub → god object.
        var ufns: [String: [FunctionSymbol]] = ["core.swift": [fn("dispatch", file: "core.swift", loc: 120)]]
        var uedges: [CallEdge] = []
        for i in 0..<6 {
            ufns["out\(i).swift"] = [fn("leaf\(i)", file: "out\(i).swift")]
            ufns["in\(i).swift"]  = [fn("caller\(i)", file: "in\(i).swift")]
            uedges.append(CallEdge(fromID: "core.swift#dispatch#0", toID: "out\(i).swift#leaf\(i)#0"))
            uedges.append(CallEdge(fromID: "in\(i).swift#caller\(i)#0", toID: "core.swift#dispatch#0"))
        }
        let ur = ConstructClassifier.classifyAll(functionsByFile: ufns, callEdges: uedges, externalRefs: [])
        XCTAssertEqual(ur["core.swift#dispatch#0"]?.construct, .godObject,
                       "uniquely-named high fan-in AND fan-out is a real hub")
    }
}
