import XCTest
@testable import VerbinalCode

/// Golden tests for the Layer-0 heuristic extractors. These pin the kind
/// classification and the async/exported flags on small, hand-written snippets.
/// Line spans are best-effort (brace heuristic), so we assert names + kinds +
/// flags rather than exact end lines.
final class FunctionExtractorTests: XCTestCase {

    // MARK: - Swift kind detection

    private let swiftSnippet = """
    import Foundation
    import SwiftUI

    struct Demo: View {
        func compute() {
            let _ = 1 + 1
        }

        init() {
            self.value = 0
        }

        var body: some View {
            Text("hi")
        }

        func handleTap() {
            print("tapped")
        }

        static func makeThing() -> Demo {
            return Demo()
        }

        func loadAsync() async {
            await Task.yield()
        }

        public func exported() {
            doWork()
        }
    }

    func main() {
        run()
    }
    """

    func testKinds() {
        let symbols = FunctionExtractor.extract(path: "X.swift", content: swiftSnippet)

        func symbol(_ name: String) -> FunctionSymbol? {
            symbols.first(where: { $0.name == name })
        }

        // compute() — no special prefix → impure.
        let compute = symbol("compute")
        XCTAssertNotNil(compute, "compute should be extracted")
        XCTAssertEqual(compute?.kind, .impure)

        // init() — initializer → factory.
        let initializer = symbol("init")
        XCTAssertNotNil(initializer, "init should be extracted")
        XCTAssertEqual(initializer?.kind, .factory)

        // var body: some View { … } — computed `body` → component.
        let body = symbol("body")
        XCTAssertNotNil(body, "body computed property should be extracted")
        XCTAssertEqual(body?.kind, .component)

        // handleTap() — handle+Uppercase → event.
        let handleTap = symbol("handleTap")
        XCTAssertNotNil(handleTap, "handleTap should be extracted")
        XCTAssertEqual(handleTap?.kind, .event)

        // static func makeThing() — make+Uppercase → factory.
        let makeThing = symbol("makeThing")
        XCTAssertNotNil(makeThing, "makeThing should be extracted")
        XCTAssertEqual(makeThing?.kind, .factory)

        // loadAsync() async — impure, but isAsync true.
        let loadAsync = symbol("loadAsync")
        XCTAssertNotNil(loadAsync, "loadAsync should be extracted")
        XCTAssertEqual(loadAsync?.kind, .impure)
        XCTAssertEqual(loadAsync?.isAsync, true, "loadAsync should be detected as async")

        // public func exported() — isExported true.
        let exported = symbol("exported")
        XCTAssertNotNil(exported, "exported should be extracted")
        XCTAssertEqual(exported?.isExported, true, "public func should be exported")

        // func main() — entry point.
        let main = symbol("main")
        XCTAssertNotNil(main, "main should be extracted")
        XCTAssertEqual(main?.kind, .entry)

        // Sanity: non-async / non-exported functions carry the default flags.
        XCTAssertEqual(compute?.isAsync, false)
        XCTAssertEqual(compute?.isExported, false)
    }

    // MARK: - Imports

    func testImports() {
        // Swift imports are always treated as external modules.
        let swiftImports = """
        import Foundation
        import SwiftUI

        struct A {}
        """
        let swiftSpecs = ImportExtractor.extract(path: "A.swift", content: swiftImports)

        let foundation = swiftSpecs.first(where: { $0.module == "Foundation" })
        XCTAssertNotNil(foundation, "Foundation import should be found")
        XCTAssertEqual(foundation?.isExternal, true)

        let swiftUI = swiftSpecs.first(where: { $0.module == "SwiftUI" })
        XCTAssertNotNil(swiftUI, "SwiftUI import should be found")
        XCTAssertEqual(swiftUI?.isExternal, true)

        // JS/TS: relative specifiers are local; bare specifiers are external.
        let jsImports = """
        import x from './local'
        import y from 'react'
        """
        let jsSpecs = ImportExtractor.extract(path: "y.ts", content: jsImports)

        let local = jsSpecs.first(where: { $0.module == "./local" })
        XCTAssertNotNil(local, "./local import should be found")
        XCTAssertEqual(local?.isExternal, false, "relative import should be local")

        let react = jsSpecs.first(where: { $0.module == "react" })
        XCTAssertNotNil(react, "react import should be found")
        XCTAssertEqual(react?.isExternal, true, "bare specifier should be external")
    }
}
