import XCTest
@testable import VerbinalCode

/// Golden tests for the Layer-0 extractors: kind classification + async/exported flags. Swift
/// now uses SwiftSyntax (via ParserKit) so its spans are exact; JS/TS/Python spans remain
/// best-effort (brace/indentation), asserted by names + kinds + flags.
final class FunctionExtractorTests: XCTestCase {

    // Swift spans are exact now — a `}` inside a multi-line string no longer desyncs the end line
    // (the documented brace-heuristic bug). Kinds/flags are unchanged from the old heuristic.
    func testSwiftSpansSurviveBraceInMultilineString() {
        let src = """
        func tricky() {
            let s = \"\"\"
            a } b
            \"\"\"
        }
        func after() {}
        """
        let syms = FunctionExtractor.extract(path: "X.swift", content: src)
        let tricky = syms.first { $0.name == "tricky" }
        XCTAssertEqual(tricky?.startLine, 1)
        XCTAssertEqual(tricky?.endLine, 5, "must end at the real closing brace, not the `}` in the string")
        XCTAssertNotNil(syms.first { $0.name == "after" }, "the function after the tricky one is still found")
    }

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

    // MARK: - JS/TS: a nested arrow callback is NOT a function

    // The reported bug: a `const NAME = <call>(… => …)` whose RHS only CONTAINS an arrow (a map/filter
    // callback, a useMemo value) was mis-read as a function NAME, and the brace counter then engulfed the
    // following JSX — tagging a JSX sub-block as a bogus "function". Only DIRECT function literals count.
    func testJSTSAssignmentNeedsDirectFunctionLiteral() {
        let src = """
        export default function Page() {
          const sized = items.map((item) => (
            <div className="card">
              <span>{item.label}</span>
            </div>
          ))
          const memo = useMemo(() => computeBig(items), [items])
          const total = data.reduce((a, b) => a + b, 0)
          const i = subpages.find((p) => p.slug === current)
          const j = subpages.findIndex(p => p.id === id)
          const onClick = useCallback(() => doThing(), [])

          const render = (item) => <Row key={item.id} {...item} />
          const load = async () => { await fetch('/x') }
          const tap = e => e.preventDefault()
          const make = function () { return {} }
          return <main>{sized}</main>
        }
        """
        let names = Set(FunctionExtractor.extract(path: "app/page.tsx", content: src).map { $0.name })
        // Nested arrow callbacks → the assigned value is an array/value, NOT a function.
        XCTAssertFalse(names.contains("sized"), "a .map(...) result is an array, not a function")
        XCTAssertFalse(names.contains("memo"),  "a useMemo(...) result is a value, not a function")
        XCTAssertFalse(names.contains("total"), "a .reduce(...) result is a value, not a function")
        XCTAssertFalse(names.contains("i"), "`const i = subpages.find((p) => …)` is an element, not a function")
        XCTAssertFalse(names.contains("j"), "`const j = subpages.findIndex(p => …)` is an index, not a function")
        XCTAssertFalse(names.contains("onClick"), "a useCallback(...) wrapper is not parsed as a direct function")
        // Direct function literals are still extracted.
        XCTAssertTrue(names.contains("Page"),   "the component declaration is a function")
        XCTAssertTrue(names.contains("render"), "`(item) => …` is a direct arrow function")
        XCTAssertTrue(names.contains("load"),   "`async () => …` is a function")
        XCTAssertTrue(names.contains("tap"),    "`e => …` (bare-param arrow) is a function")
        XCTAssertTrue(names.contains("make"),   "`function …` expression is a function")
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
