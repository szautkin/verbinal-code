import XCTest
@testable import VerbinalCode

/// The paradigm classifier (shape grammar §5, hue channel): per-module paradigm from the construct mix +
/// folder/import idioms, deterministic, neutral by default.
final class ParadigmClassifierTests: XCTestCase {
    private func fn(_ name: String, _ path: String, kind: FunctionKind = .impure, async: Bool = false) -> FunctionSymbol {
        FunctionSymbol(name: name, filePath: path, startLine: 1, endLine: 8, kind: kind, isAsync: async, isExported: false)
    }
    private func byFile(_ fns: [FunctionSymbol]) -> [String: [FunctionSymbol]] {
        Dictionary(grouping: fns, by: { $0.filePath })
    }
    private func paradigms(_ fns: [String: [FunctionSymbol]], imports: [String: [ImportSpec]] = [:]) -> [String: Paradigm] {
        let cls = ConstructClassifier.classifyAll(functionsByFile: fns, callEdges: [], externalRefs: [])
        return ParadigmClassifier.classifyModules(functionsByFile: fns, importsByFile: imports, classifications: cls)
    }

    func testModuleOf() {
        XCTAssertEqual(ParadigmClassifier.module(of: "alpha/sub/x.swift"), "alpha")
        XCTAssertEqual(ParadigmClassifier.module(of: "x.swift"), "·root")
    }

    func testMVUModule() {
        let fns = byFile([fn("reduceCounter", "state/Reducer.swift", kind: .pure),
                          fn("applyAction", "state/Reducer.swift", kind: .pure)])
        XCTAssertEqual(paradigms(fns)["state"], .mvu)
    }

    func testOnionModule() {
        let fns = byFile([fn("request", "domain/ports/Api.swift"), fn("toModel", "domain/adapters/Map.swift")])
        XCTAssertEqual(paradigms(fns)["domain"], .onion)
    }

    func testOTPModule() {
        let fns = byFile([fn("process", "actors/Worker.swift", async: true),
                          fn("spawn", "actors/Worker.swift", async: true)])
        XCTAssertEqual(paradigms(fns)["actors"], .otp)
    }

    func testNeutralByDefault() {
        let fns = byFile([fn("doThing", "util/Helpers.swift"), fn("compute", "util/Helpers.swift", kind: .pure)])
        XCTAssertEqual(paradigms(fns)["util"], .neutral, "weak/mixed signal → neutral (honest default)")
    }

    func testHuesAreDistinct() {
        let hues = Paradigm.allCases.map(\.hue)
        XCTAssertEqual(Set(hues.map { "\($0.x),\($0.y),\($0.z)" }).count, Paradigm.allCases.count)
    }

    func testDeterministic() {
        let fns = byFile([fn("reduceCounter", "state/Reducer.swift", kind: .pure)])
        XCTAssertEqual(paradigms(fns), paradigms(fns))
    }

    @MainActor
    func testMCPParadigmSurface() throws {
        let m = AppModel.shared
        let actions = AppActions(model: m)
        let savedFns = m.functionsByFile, savedHue = m.paradigmHue
        defer { m.functionsByFile = savedFns; m.setParadigmHue(savedHue) }
        m.functionsByFile = byFile([fn("reduceX", "state/R.swift", kind: .pure), fn("applyY", "state/R.swift", kind: .pure)])
        let arr = try JSONSerialization.jsonObject(with: Data(actions.listParadigms().utf8)) as? [[String: Any]]
        XCTAssertEqual(arr?.count, 1, "only the `state` module is present")
        XCTAssertEqual(arr?.first?["module"] as? String, "state")
        XCTAssertEqual(arr?.first?["paradigm"] as? String, "mvu", "list_paradigms reports the module's paradigm")
        XCTAssertEqual(actions.setParadigmHue(true), "paradigm hue on — functions tinted by their module's paradigm")
        XCTAssertTrue(m.paradigmHue)
        XCTAssertEqual(actions.setParadigmHue(false), "paradigm hue off — kind colors")
    }
}
