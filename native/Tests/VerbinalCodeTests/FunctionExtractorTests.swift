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

    // MARK: - JS/TS: a function literal whose RHS WRAPS to the next line

    // Positive: `const NAME =` with the function literal beginning on the FOLLOWING line. The single-line probe
    // bails (nothing after `=`), so the multi-line continuation scan must pick these up — all four literal
    // shapes — and span them correctly.
    func testJSTSMultilineAssignedFunctionsAreExtracted() {
        let src = """
        const handler =
          async (e) => {
            await save(e)
          }
        const builder =
          function (opts) {
            return opts
          }
        const dbl =
          x => x * 2
        const wrap = (
          a,
          b
        ) => a + b
        const make =
          () => ({ ok: true })
        """
        let syms = FunctionExtractor.extract(path: "x.ts", content: src)
        let by = Dictionary(uniqueKeysWithValues: syms.map { ($0.name, $0) })
        XCTAssertNotNil(by["handler"], "`const handler =` ⏎ `async (e) => {…}` is a function")
        XCTAssertEqual(by["handler"]?.isAsync, true, "the async sits on the wrapped continuation line")
        XCTAssertNotNil(by["builder"], "`const builder =` ⏎ `function (opts) {…}` is a function expression")
        XCTAssertNotNil(by["dbl"], "`const dbl =` ⏎ `x => x*2` is a bare-param arrow")
        XCTAssertNotNil(by["wrap"], "`const wrap = (` ⏎ params ⏎ `) => …` is an arrow with wrapped params")
        XCTAssertNotNil(by["make"], "`const make =` ⏎ `() => (…)` is an arrow")
        // Spans: the body-end finder already crosses lines, so the wrapped header → real body end.
        XCTAssertEqual(by["handler"].map { $0.startLine...$0.endLine }, 1...4, "spans header line to the arrow block close")
        XCTAssertEqual(by["builder"].map { $0.startLine...$0.endLine }, 5...8, "spans to the function-expression close")
    }

    // The continuation line must NOT be counted a SECOND time as its own declaration (e.g. `async (e) => {` on
    // its own line is not a class method): exactly one symbol per wrapped function.
    func testJSTSMultilineAssignedFunctionIsNotDoubleCounted() {
        let src = """
        const handler =
          async (e) => {
            return e
          }
        """
        let names = FunctionExtractor.extract(path: "x.ts", content: src).map { $0.name }
        XCTAssertEqual(names, ["handler"], "the wrapped function is one symbol, not two")
    }

    // Adversarial NEGATIVES: a `const NAME =` whose RHS wraps to the next line but is NOT a direct function
    // literal — an object literal, array, ternary, switch/IIFE/call args, a member chain ending in a callback,
    // a parenthesised expression. None may become a function (the FP-free bar): they are all values.
    func testJSTSMultilineNonFunctionRHSNeverBecomesAFunction() {
        let src = """
        const objLit =
          {
            run: () => doThing(),
            onTap: (e) => e.preventDefault(),
          }
        const arrLit =
          [
            (x) => x + 1,
            (y) => y - 1,
          ]
        const ternary =
          cond
            ? (a) => a
            : (b) => b
        const mapped =
          items
            .map((item) => item.id)
        const memoized =
          useMemo(() => computeBig(data), [data])
        const iife =
          (() => {
            return 1
          })()
        const grouped =
          (alpha + beta) * gamma
        const called =
          factory({
            handler: (e) => e,
          })
        const reassigned =
          existingValue
        const numeric =
          42
        """
        let names = Set(FunctionExtractor.extract(path: "x.ts", content: src).map { $0.name })
        for bad in ["objLit", "arrLit", "ternary", "mapped", "memoized", "iife",
                    "grouped", "called", "reassigned", "numeric"] {
            XCTAssertFalse(names.contains(bad), "`const \(bad) =` ⏎ <non-function> is a value, NOT a function")
        }
        // And the nested arrows inside those values are callbacks, never top-level functions of these names.
        XCTAssertFalse(names.contains("run"), "an object property arrow is not a standalone function")
        XCTAssertFalse(names.contains("onTap"), "an object property arrow is not a standalone function")
    }

    // A same-line RHS that is NOT whitespace must keep its single-line semantics — the multi-line scan must not
    // reach across the newline and reinterpret it. `const x = items` ⏎ `.map(...)` is a method chain (a value).
    func testJSTSNonEmptySameLineRHSIsNotReinterpretedAcrossNewline() {
        let src = """
        const list = items
          .map((x) => x.id)
        const eq = a === b
        const ok = isReady ? yes : no
        """
        let names = Set(FunctionExtractor.extract(path: "x.ts", content: src).map { $0.name })
        XCTAssertFalse(names.contains("list"), "`= items` ⏎ `.map(...)` is a value, not a function")
        XCTAssertFalse(names.contains("eq"), "`= a === b` is a boolean, not a function")
        XCTAssertFalse(names.contains("ok"), "a ternary value is not a function")
    }

    // MARK: - JS/TS: function spans (start … end) drive the code-viewer selection background

    private func jstsSpans(_ src: String) -> [String: ClosedRange<Int>] {
        var out: [String: ClosedRange<Int>] = [:]
        for f in FunctionExtractor.extract(path: "x.tsx", content: src) { out[f.name] = f.startLine...f.endLine }
        return out
    }

    // The core JSX bug: a `=> ( … )` arrow body is paren-delimited, so the OLD brace counter stopped at the
    // first JSX `{expr}`. The span must run to the closing `)`.
    func testJSTSArrowParenJSXBodySpansToClose() {
        let s = jstsSpans("""
        const Row = (p) => (
          <li className={p.cls}>
            {p.label}
          </li>
        )
        """)
        XCTAssertEqual(s["Row"], 1...5, "parenthesised JSX body runs to ) — not the first {expr} on line 3")
    }

    // A React component with DESTRUCTURED props: the `{…}` in the parameter list must not be read as the body.
    func testJSTSDestructuredPropsSpan() {
        let s = jstsSpans("""
        function Card({ title, body }: Props) {
          return <article>{title}</article>
        }
        """)
        XCTAssertEqual(s["Card"], 1...3, "the destructured-prop braces are params, not the body")
    }

    // A component containing a nested render arrow — BOTH must get their own correct spans.
    func testJSTSNestedRenderFunctionSpans() {
        let s = jstsSpans("""
        export default function List() {
          const renderItem = (it) => (
            <Item key={it.id} {...it} />
          )
          return <ul>{items.map(renderItem)}</ul>
        }
        """)
        XCTAssertEqual(s["List"], 1...6, "the component spans its whole brace body")
        XCTAssertEqual(s["renderItem"], 2...4, "the nested arrow spans its parenthesised JSX body")
    }

    // The various body shapes: arrow block, bare single-expression, async arrow, class method.
    func testJSTSBodyKindSpans() {
        XCTAssertEqual(jstsSpans("""
        const add = (a, b) => {
          return a + b
        }
        """)["add"], 1...3, "arrow block body")
        XCTAssertEqual(jstsSpans("const dbl = x => x * 2")["dbl"], 1...1, "bare single-expression body")
        XCTAssertEqual(jstsSpans("""
        const load = async () => {
          await fetch('/x')
        }
        """)["load"], 1...3, "async arrow block")
        XCTAssertEqual(jstsSpans("""
        class C {
          greet(name) {
            return name
          }
        }
        """)["greet"], 2...4, "class method")
    }

    // A normal `{…}` body that RETURNS JSX with balanced `{expr}` inside — those don't end it early.
    func testJSTSBraceBodyWithInnerJSXBraces() {
        let s = jstsSpans("""
        function Hero() {
          return (
            <section>
              <h1>{title}</h1>
              {items.map((x) => <i key={x} />)}
            </section>
          )
        }
        """)
        XCTAssertEqual(s["Hero"], 1...8)
    }

    // Braces hidden in strings / templates / comments must not break the count.
    func testJSTSBracesInStringsAndCommentsIgnored() {
        let s = jstsSpans("""
        function f() {
          const a = "a } b { c"   // a } here too
          const b = `t ${x} u`
          return a + b
        }
        """)
        XCTAssertEqual(s["f"], 1...5, "braces inside strings/templates/comments don't end the body")
    }

    // How is a React component categorized: function vs. function-as-a-component? A PascalCase function in a
    // .tsx file is a COMPONENT (.component → panel glyph); a lowercase render helper that ALSO returns JSX is
    // not (it stays a plain function). The discriminator is the React PascalCase convention + the JSX file.
    func testShowcaseIsCategorizedAsAComponent() {
        let src = """
        function Showcase() {
          return (
            <section className="showcase">
              <div className="container">
                <SectionHeading
                  eyebrow="The CodeWorld"
                  title="Your repository, rendered in three strata"
                  subtitle="Imported packages underground, files on the surface, the world overhead."
                />
                <Shot {...shots.board} label="Surface stratum · files & functions, sized by LOC" />
                <TierLegend />
                <SectionMore href="/board" label="Explore the CodeWorld" />
              </div>
            </section>
          )
        }
        """
        let f = FunctionExtractor.extract(path: "app/components/Showcase.tsx", content: src).first { $0.name == "Showcase" }
        XCTAssertEqual(f?.kind, .component, "PascalCase function returning JSX in .tsx → component")
        XCTAssertEqual(f.map { $0.startLine...$0.endLine }, 1...16, "spans the whole component, JSX and all")

        // The SAME source as a non-JSX `.ts` module: just a function — there's no component context.
        let asTS = FunctionExtractor.extract(path: "app/lib/Showcase.ts", content: src).first { $0.name == "Showcase" }
        XCTAssertEqual(asTS?.kind, .impure, "no JSX file → an uppercase function is a plain function")

        // And a lowercase render helper that returns JSX is NOT a component (PascalCase is the signal).
        let helper = FunctionExtractor.extract(path: "x.tsx", content: "function renderRow() { return <li /> }")
            .first { $0.name == "renderRow" }
        XCTAssertEqual(helper?.kind, .impure, "lowercase render helper → plain function, not a component")
    }

    // The reported app/layout.tsx. ONLY RootLayout is a function — `metadata`/`viewport` are const OBJECTS.
    // RootLayout is a component, spanning its own body (25…35), NOT the metadata strings above it. The
    // `description` strings DELIBERATELY contain the word "functions": that is the exact trigger that used to
    // invent a phantom `function s` (matching `function` inside the prose, reading "s" from "function·s")
    // spanning line 10 down to RootLayout's closing brace. Masking strings before decl detection kills it.
    func testLayoutTsxExtractsOnlyRootLayoutComponent() {
        let src = """
        import type { Metadata, Viewport } from 'next'
        import type { ReactNode } from 'react'
        import './globals.css'
        import { SiteHeader } from '@/components/SiteHeader'
        import { SiteFooter } from '@/components/SiteFooter'

        export const metadata: Metadata = {
          title: 'Verbinal Code',
          description:
            'A native macOS app: packages underground, files and functions on the surface.',
          authors: [{ name: 'Serhii' }],
          openGraph: {
            type: 'website',
            title: 'Verbinal Code',
            description:
              'See your functions and imports as a 3D world.',
            siteName: 'Verbinal',
          },
        }

        export const viewport: Viewport = {
          themeColor: '#060a14',
        }

        export default function RootLayout({ children }: { children: ReactNode }) {
          return (
            <html lang="en">
              <body>
                <SiteHeader />
                <main>{children}</main>
                <SiteFooter />
              </body>
            </html>
          )
        }
        """
        let fns = FunctionExtractor.extract(path: "app/layout.tsx", content: src)
        XCTAssertEqual(fns.map { $0.name }, ["RootLayout"],
                       "only RootLayout is a function — `functions` in a description string is not one")
        XCTAssertEqual(fns.first?.kind, .component, "RootLayout returns JSX → component")
        XCTAssertEqual(fns.first.map { $0.startLine...$0.endLine }, 25...35,
                       "spans the function body (25–35), not the metadata strings above it")
    }

    // Classification improvement: a PascalCase function that does NOT return JSX is a plain function — only a
    // real JSX-returning component gets the component glyph.
    func testPascalCaseNeedsJSXToBeAComponent() {
        let src = """
        function HttpClient(base: string) {
          return { get: (p: string) => fetch(base + p) }
        }
        function Card(props: Props) {
          return <article>{props.title}</article>
        }
        """
        let k = FunctionExtractor.extract(path: "x.tsx", content: src)
        XCTAssertEqual(k.first { $0.name == "HttpClient" }?.kind, .impure,
                       "PascalCase but returns an object → not a component")
        XCTAssertEqual(k.first { $0.name == "Card" }?.kind, .component,
                       "PascalCase and returns JSX → component")
    }

    // A function/const/method keyword sitting INSIDE a string or comment must never declare a function —
    // strings are masked before declaration detection. Only `real` (actual code) is extracted.
    func testKeywordsInsideStringsAndCommentsDoNotDeclareFunctions() {
        let src = """
        const docs = 'call function handler() to register, or const make = () => x'
        // function ghost() { should be ignored }
        const note = `a template with function spooky() inside`
        function real() { return 1 }
        """
        let names = FunctionExtractor.extract(path: "x.ts", content: src).map { $0.name }
        XCTAssertEqual(names, ["real"],
                       "only the genuine `function real()` is a function; keywords in strings/comments are not")
    }

    // JSX TEXT (prose between tags) is NOT a string literal, so the mask leaves it intact — yet the word
    // `function` in that copy must still never declare a function. page.tsx's hero subtitle, "…every file and
    // function sized by its code…", spawned a phantom `function sized` (61 LOC, lines 52–112) running down to
    // the next real brace block. A `function NAME(` declaration requires `(` after the name; prose has none.
    func testFunctionKeywordInJSXProseIsNotADeclaration() {
        let src = """
        function Hero() {
          return (
            <section className="hero">
              <p className="hero-subtitle">
                A native macOS app that turns your repo into a 3D world — every file and function sized
                by its code, every imported package and external event in its place.
              </p>
            </section>
          )
        }

        function Problem() {
          return <section className="problem">See the territory, not a list.</section>
        }
        """
        let fns = FunctionExtractor.extract(path: "app/page.tsx", content: src)
        XCTAssertEqual(fns.map { $0.name }, ["Hero", "Problem"],
                       "`function` in the JSX prose is not a declaration — no phantom `sized`")
        XCTAssertEqual(fns.map { $0.kind }, [.component, .component], "both are JSX-returning components")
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
