import XCTest
@testable import VerbinalCode

/// Rust three-strata goldens: surface `fn` glyphs, `use` foundations, sky I/O, plus a mini-crate pipeline.
final class FunctionExtractorRustTests: XCTestCase {

    // MARK: - Extractor

    func testFreeFnAndImplMethods() {
        let src = """
        fn helper() {}

        impl Foo {
            pub fn new() -> Self { Self {} }
            async fn load(&self) {}
            fn handle_click(&self) {}
            fn compute(&self) {}
        }
        """
        let byName = Dictionary(uniqueKeysWithValues: FunctionExtractor.extract(path: "src/lib.rs", content: src).map { ($0.name, $0) })
        XCTAssertEqual(Set(byName.keys), ["helper", "new", "load", "handle_click", "compute"])
        XCTAssertEqual(byName["helper"]?.kind, .impure)
        XCTAssertEqual(byName["new"]?.kind, .factory)
        XCTAssertEqual(byName["new"]?.isExported, true)
        XCTAssertEqual(byName["load"]?.isAsync, true)
        XCTAssertEqual(byName["handle_click"]?.kind, .event)
        XCTAssertEqual(byName["compute"]?.kind, .impure)
    }

    func testMainIsEntry() {
        let fns = FunctionExtractor.extract(path: "src/main.rs", content: "fn main() {\n}\n")
        XCTAssertEqual(fns.map(\.name), ["main"])
        XCTAssertEqual(fns.first?.kind, .entry)
        XCTAssertEqual(fns.first?.isExported, false)
    }

    func testSpanSurvivesBraceInStringAndRawStringAndLifetime() {
        let src = """
        fn tricky<'a>(s: &'a str) -> &'a str {
            let t = "a } b";
            let u = r#" a } b "#;
            s
        }
        fn after() {}
        """
        let syms = FunctionExtractor.extract(path: "x.rs", content: src)
        let tricky = syms.first { $0.name == "tricky" }
        XCTAssertEqual(tricky?.startLine, 1)
        XCTAssertEqual(tricky?.endLine, 5, "must end at the real closing brace, not a `}` in a string/raw string")
        XCTAssertNotNil(syms.first { $0.name == "after" }, "the function after the tricky one is still found")
    }

    func testTraitSignatureSkippedDefaultBodyExtracted() {
        let src = """
        trait Foo {
            fn foo(&self);
            fn bar(&self) { }
        }
        """
        let names = FunctionExtractor.extract(path: "t.rs", content: src).map(\.name)
        XCTAssertEqual(names, ["bar"], "trait method with `;` is not a glyph; a default body is")
    }

    func testWhereClauseWrappedReturnStillFindsBody() {
        let src = """
        fn wrap<T>(x: T) -> T
        where
            T: Clone,
        {
            x
        }
        """
        let wrap = FunctionExtractor.extract(path: "x.rs", content: src).first { $0.name == "wrap" }
        XCTAssertEqual(wrap?.startLine, 1)
        XCTAssertEqual(wrap?.endLine, 6)
    }

    func testOneLineImplMethodDoesNotGrabImplBrace() {
        let src = "impl Foo { fn bar() { } }\n"
        let names = FunctionExtractor.extract(path: "x.rs", content: src).map(\.name)
        XCTAssertEqual(names, ["bar"])
        XCTAssertEqual(FunctionExtractor.extract(path: "x.rs", content: src).first?.endLine, 1)
    }

    func testFunctionPointerTypeIsNotADecl() {
        let src = """
        fn apply(x: fn(i32) -> i32) {
            x(1);
        }
        """
        XCTAssertEqual(FunctionExtractor.extract(path: "x.rs", content: src).map(\.name), ["apply"])
    }

    // MARK: - Imports → foundations

    func testUseExternalCratesAndStd() {
        let src = """
        use serde::Serialize;
        use std::fs;
        use tokio::io;
        """
        let specs = ImportExtractor.extract(path: "x.rs", content: src)
        XCTAssertEqual(Set(specs), [
            ImportSpec(module: "serde", isExternal: true),
            ImportSpec(module: "std", isExternal: true),
            ImportSpec(module: "tokio", isExternal: true),
        ])
    }

    func testUseCrateSuperSelfAreInternal() {
        let src = """
        use crate::foo::bar;
        use super::helper;
        use self::inner;
        """
        let specs = ImportExtractor.extract(path: "x.rs", content: src)
        XCTAssertEqual(specs.count, 3)
        XCTAssertTrue(specs.allSatisfy { !$0.isExternal }, "crate/super/self are in-crate, not buried")
        XCTAssertEqual(Set(specs.map(\.module)), ["crate", "super", "self"])
    }

    func testGroupedUseTakesRoot() {
        let src = "use foo::{a, b};\nuse crate::{x, y};\n"
        let specs = ImportExtractor.extract(path: "x.rs", content: src)
        XCTAssertEqual(specs.first { $0.module == "foo" }?.isExternal, true)
        XCTAssertEqual(specs.first { $0.module == "crate" }?.isExternal, false)
    }

    func testExternCrateIsExternal() {
        let specs = ImportExtractor.extract(path: "x.rs", content: "extern crate foo;\n")
        XCTAssertEqual(specs, [ImportSpec(module: "foo", isExternal: true)])
    }

    func testCommentedUseAndModAreNotImports() {
        let src = """
        // use evil::X;
        mod foo;
        fn bar() {}
        """
        let specs = ImportExtractor.extract(path: "x.rs", content: src)
        XCTAssertTrue(specs.isEmpty, "`// use` is masked; `mod` is a module decl, not a library")
    }

    func testUseInsideAStringIsNotAPackage() {
        // The viewstate tool's error copy: a line-continued JSON string that starts the next
        // physical line with `use close_fits_tab (` — that is English, not a crate.
        let src = #"""
        fn msg() {
            let s = "close a FITS tab \
                     use close_fits_tab (it takes a tabIndex)";
        }
        use serde::Serialize;
        """#
        let specs = ImportExtractor.extract(path: "src/mcp/tools/viewstate.rs", content: src)
        XCTAssertNil(specs.first { $0.module == "close_fits_tab" },
                     "prose `use close_fits_tab (` inside a string is not a crate")
        XCTAssertEqual(specs.first { $0.module == "serde" }?.isExternal, true)
    }

    func testPubUseAndPubCrateUse() {
        let src = """
        pub use serde::Serialize;
        pub(crate) use tokio::sync;
        """
        let specs = ImportExtractor.extract(path: "x.rs", content: src)
        XCTAssertEqual(Set(specs.map(\.module)), ["serde", "tokio"])
        XCTAssertTrue(specs.allSatisfy(\.isExternal))
    }

    func testSiblingModUseIsInternal() {
        // lib.rs / services/mod.rs: `pub mod foo;` then `use foo::` / `pub use foo::` is a
        // re-export of THIS crate's module, not a crates.io package.
        let src = """
        pub mod state;
        pub mod auth_service;
        use state::AppServices;
        pub use auth_service::AuthService;
        use serde::Serialize;
        """
        let specs = ImportExtractor.extract(path: "src/lib.rs", content: src)
        XCTAssertEqual(specs.first { $0.module == "state" }?.isExternal, false)
        XCTAssertEqual(specs.first { $0.module == "auth_service" }?.isExternal, false)
        XCTAssertEqual(specs.first { $0.module == "serde" }?.isExternal, true)
    }

    // MARK: - I/O → heaven

    func testMainEmitsUserEvent() {
        let f = FunctionExtractor.extract(path: "src/main.rs", content: "fn main() {\n}\n").first!
        let refs = ExternalClassifier.classify(f, bodyLines: ["fn main() {", "}"])
        XCTAssertEqual(refs.map(\.channel), [.userEvent])
        XCTAssertEqual(refs.first?.outbound, false)
    }

    func testHandleFnEmitsUserEventOnly() {
        let f = FunctionExtractor.extract(path: "x.rs", content: "fn handle_click() {\n}\n").first!
        XCTAssertEqual(f.kind, .event)
        let refs = ExternalClassifier.classify(f, bodyLines: ["fn handle_click() {", "}"])
        XCTAssertEqual(refs.map(\.channel), [.userEvent])
        XCTAssertEqual(refs.first?.outbound, false)
    }

    func testRustIoTokensHitChannels() {
        let f = FunctionSymbol(name: "work", filePath: "x.rs", startLine: 1, endLine: 4,
                                kind: .impure, isAsync: false, isExported: false)
        XCTAssertEqual(ExternalClassifier.classify(f, bodyLines: ["println!(\"hi\");"]).map(\.channel), [.console])
        XCTAssertEqual(ExternalClassifier.classify(f, bodyLines: ["let f = File::open(p);"]).map(\.channel), [.storage])
        XCTAssertEqual(ExternalClassifier.classify(f, bodyLines: ["let s = TcpStream::connect(a);"]).map(\.channel), [.network])
        XCTAssertEqual(ExternalClassifier.classify(f, bodyLines: ["std::thread::sleep(d);"]).map(\.channel), [.timer])
    }

    func testMaskedRustDropsStringAndCommentEffects() {
        let raw = [
            "fn parse() {",
            "    let doc = r#\"see https://example.com println!(\"x\")\"#;  // File::open(",
            "    let t = \"TcpStream\";",
            "}",
        ]
        let f = FunctionSymbol(name: "parse", filePath: "x.rs", startLine: 1, endLine: 4,
                                kind: .impure, isAsync: false, isExported: false)
        let rawRefs = ExternalClassifier.classify(f, bodyLines: raw)
        XCTAssertFalse(rawRefs.isEmpty, "raw scan sees tokens inside the raw string / comment")

        let masked = FunctionExtractor.maskedLines(raw, path: "x.rs")
        let maskedRefs = ExternalClassifier.classify(f, bodyLines: masked)
        XCTAssertTrue(maskedRefs.isEmpty, "masked: println! / URL / File::open lived in a string/comment")
        XCTAssertFalse(masked.joined().contains("println!"))
        XCTAssertFalse(masked.joined().contains("https://"))
        XCTAssertFalse(masked.joined().contains("File::open"))
        XCTAssertFalse(masked.joined().contains("TcpStream"))
    }

    func testMaskedLinesKeepsRealRustCall() {
        let masked = FunctionExtractor.maskedLines([
            "fn caller() {",
            "    callee();",
            "    let s = r#\"callee()\"#;",
            "}",
        ], path: "x.rs")
        XCTAssertTrue(masked[1].contains("callee()"), "real call kept")
        XCTAssertFalse(masked[2].contains("callee()"), "raw-string occurrence blanked")
    }

    func testCallGraphMaskedRustDropsRawStringCall() {
        let callerSrc = """
        fn caller() {
            let s = r#"callee()"#;
        }
        fn callee() {}
        """
        let fns = FunctionExtractor.extract(path: "x.rs", content: callerSrc)
        let lines = callerSrc.components(separatedBy: "\n")
        let rawEdges = CallGraph.extract(functionsByFile: ["x.rs": fns], contentsByFile: ["x.rs": lines])
        XCTAssertEqual(rawEdges.count, 1, "raw scan sees callee() in the raw string")
        let masked = FunctionExtractor.maskedLines(lines, path: "x.rs")
        let maskedEdges = CallGraph.extract(functionsByFile: ["x.rs": fns], contentsByFile: ["x.rs": masked])
        XCTAssertEqual(maskedEdges.count, 0, "masked: a raw-string-only occurrence is not a real call")
    }

    // MARK: - Mini-crate pipeline (Analyzer extract loop)

    func testMiniCrateThreeStrata() {
        let mainSrc = """
        fn main() {
            run();
        }
        """
        let libSrc = """
        use serde::Serialize;

        pub fn run() {
            println!("hi");
        }
        """
        let files = ["src/main.rs": mainSrc, "src/lib.rs": libSrc]
        var functionsByFile: [String: [FunctionSymbol]] = [:]
        var importsByFile: [String: [ImportSpec]] = [:]
        var maskedByFile: [String: [String]] = [:]
        for (path, content) in files {
            functionsByFile[path] = FunctionExtractor.extract(path: path, content: content)
            importsByFile[path] = ImportExtractor.extract(path: path, content: content)
            maskedByFile[path] = FunctionExtractor.maskedLines(content.components(separatedBy: "\n"), path: path)
        }

        XCTAssertEqual(Set(functionsByFile.values.flatMap { $0.map(\.name) }), ["main", "run"])
        XCTAssertEqual(functionsByFile["src/main.rs"]?.first?.kind, .entry)
        XCTAssertEqual(functionsByFile["src/lib.rs"]?.first?.isExported, true)

        let serde = importsByFile["src/lib.rs"]?.first { $0.module == "serde" }
        XCTAssertEqual(serde?.isExternal, true, "serde is an underground foundation")
        XCTAssertTrue(importsByFile["src/main.rs"]?.isEmpty ?? true)

        let edges = CallGraph.extract(functionsByFile: functionsByFile, contentsByFile: maskedByFile)
        let mainID = functionsByFile["src/main.rs"]!.first!.id
        let runID = functionsByFile["src/lib.rs"]!.first!.id
        XCTAssertTrue(edges.contains { $0.fromID == mainID && $0.toID == runID },
                      "main → run call edge")

        var refs: [ExternalRef] = []
        for (path, syms) in functionsByFile {
            let lines = maskedByFile[path]!
            for s in syms {
                let lo = max(0, s.startLine - 1)
                let hi = min(lines.count, s.endLine)
                refs.append(contentsOf: ExternalClassifier.classify(s, bodyLines: Array(lines[lo..<hi])))
            }
        }
        let byFn = Dictionary(grouping: refs, by: \.functionID)
        XCTAssertEqual(Set(byFn[mainID]?.map(\.channel) ?? []), [.userEvent])
        XCTAssertEqual(Set(byFn[runID]?.map(\.channel) ?? []), [.console])
    }
}
