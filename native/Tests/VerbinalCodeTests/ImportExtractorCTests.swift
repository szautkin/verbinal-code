import XCTest
@testable import VerbinalCode

/// C / C++ / ObjC `#include` → import edges. The angle-vs-quote spelling IS the library-vs-project signal
/// (the preprocessor's own rule, not a heuristic), so these tests pin both halves: which spelling lands in
/// the basement as a library, which one resolves to a repo file and feeds base clustering, and — the
/// FP-free bar — that comments and C++ raw strings can never manufacture either.
///
/// NOTE: C stays outside `FunctionExtractor`'s scope (see `FunctionExtractorScopeTests`); this is import
/// edges only, so a C repo gets islands, ribbons and a package basement but still no function glyphs.
final class ImportExtractorCTests: XCTestCase {

    // MARK: - Angle includes → libraries (basement)

    func testAngleIncludeIsExternal() {
        let src = """
        #include <stdio.h>
        #include <vector>
        """
        XCTAssertEqual(Set(ImportExtractor.extract(path: "a.c", content: src)), [
            ImportSpec(module: "stdio.h", isExternal: true),
            ImportSpec(module: "vector", isExternal: true),
        ])
    }

    func testAngleIncludeIsNamedByItsLibraryNotItsHeader() {
        // One resistor per LIBRARY in the basement, not one per header — `gtest/gtest.h` and
        // `gtest/gtest-spi.h` are the same dependency.
        let src = """
        #include <gtest/gtest.h>
        #include <gtest/gtest-spi.h>
        #include <absl/strings/str_cat.h>
        """
        let specs = ImportExtractor.extract(path: "a.cc", content: src)
        XCTAssertEqual(specs.map(\.module), ["gtest", "absl"], "collapsed per library, deduped, in order")
        XCTAssertTrue(specs.allSatisfy(\.isExternal))
    }

    func testAnglePathThatNamesNoLibraryKeepsItsSpec() {
        let src = """
        #include </usr/include/x.h>
        #include <../sibling.h>
        """
        XCTAssertEqual(ImportExtractor.extract(path: "a.c", content: src).map(\.module),
                       ["/usr/include/x.h", "../sibling.h"],
                       "an absolute/relative angle spec names no library — kept verbatim, no invented name")
    }

    // MARK: - Quoted includes → project files (clustering)

    func testQuotedIncludeIsInternalAndKeepsItsFullSpec() {
        // The full spec is what `BaseClustering.resolveInternalImport` resolves — it must NOT be
        // collapsed to a top component the way an angle include is.
        let src = """
        #include "base/logging.h"
        #include "../common/util.h"
        """
        XCTAssertEqual(ImportExtractor.extract(path: "net/socket.cc", content: src), [
            ImportSpec(module: "base/logging.h", isExternal: false),
            ImportSpec(module: "../common/util.h", isExternal: false),
        ])
    }

    // MARK: - Directive spelling

    func testObjCImportDirective() {
        let src = """
        #import <Foundation/Foundation.h>
        #import "AppDelegate.h"
        """
        XCTAssertEqual(ImportExtractor.extract(path: "App.mm", content: src), [
            ImportSpec(module: "Foundation", isExternal: true),
            ImportSpec(module: "AppDelegate.h", isExternal: false),
        ])
    }

    func testWhitespaceBetweenHashAndKeywordIsLegal() {
        let src = """
        #   include <vector>
          #\tinclude "x.h"
        """
        XCTAssertEqual(ImportExtractor.extract(path: "a.cpp", content: src).map(\.module), ["vector", "x.h"])
    }

    func testMacroAndMalformedFormsNameNoFile() {
        let src = """
        #include FOO_HEADER
        #include <unterminated
        #include ""
        #includes <notadirective.h>
        #define INCLUDE "not/an/include.h"
        """
        XCTAssertTrue(ImportExtractor.extract(path: "a.c", content: src).isEmpty,
                      "a macro include names no file; malformed/adjacent spellings are not includes")
    }

    func testCoversTheCFamilyExtensions() {
        for ext in ["c", "h", "cc", "cpp", "cxx", "hpp", "hh", "hxx", "inl", "ipp", "m", "mm"] {
            XCTAssertEqual(ImportExtractor.extract(path: "a.\(ext)", content: "#include <vector>\n").map(\.module),
                           ["vector"], ".\(ext) is a C-family source file")
        }
        XCTAssertTrue(ImportExtractor.extract(path: "a.txt", content: "#include <vector>\n").isEmpty,
                      "the language gate is by extension, not content")
    }

    // MARK: - FP-free bar: comments and raw strings never manufacture an edge

    func testCommentedOutIncludesAreNotImports() {
        let src = """
        // #include <evil.h>
        /* #include "evil/one.h" */
        /*
         * #include <evil/multiline.h>
         */
        #include <real.h>
        """
        XCTAssertEqual(ImportExtractor.extract(path: "a.cc", content: src).map(\.module), ["real.h"],
                       "line, inline-block and multi-line-block comments are all masked")
    }

    func testIncludeInsideACppRawStringIsNotAnImport() {
        // A codegen/shader fixture embeds verbatim source. `R"(…)"` spans lines, so without raw-string
        // handling the embedded directive reads as code at line start — the one way string text could
        // invent an edge here (ordinary string text must be KEPT, since the spec itself is quoted).
        let src = #"""
        const char* kGenerated = R"(
        #include "evil/fake.h"
        #include <evil>
        )";
        #include "real/thing.h"
        """#
        XCTAssertEqual(ImportExtractor.extract(path: "gen.cc", content: src).map(\.module), ["real/thing.h"])
    }

    func testRawStringWithCustomDelimiterAndPrefix() {
        let src = #"""
        auto a = R"cpp(#include <evilA>)cpp";
        auto b = u8R"(#include <evilB>)";
        auto c = LR"delim(
        #include <evilC>
        )delim";
        #include <real>
        """#
        XCTAssertEqual(ImportExtractor.extract(path: "gen.cpp", content: src).map(\.module), ["real"],
                       "delimiters and L/u8/u/U encoding prefixes all close correctly")
    }

    func testOrdinaryStringTextSurvivesSoTheSpecIsStillRead() {
        // The mirror of the above: `blankStrings` must stay false for C, or the quoted spec vanishes.
        let src = """
        const char* msg = "see base/logging.h for details";
        #include "base/logging.h"
        """
        XCTAssertEqual(ImportExtractor.extract(path: "a.cc", content: src),
                       [ImportSpec(module: "base/logging.h", isExternal: false)],
                       "prose mentioning a header is not a directive; the real directive still reads")
    }

    func testConditionalIncludesAreKept() {
        let src = """
        #if BUILDFLAG(IS_WIN)
        #include <windows.h>
        #else
        #include <unistd.h>
        #endif
        """
        XCTAssertEqual(Set(ImportExtractor.extract(path: "a.cc", content: src).map(\.module)), ["windows.h", "unistd.h"],
                       "a platform-conditional include is a real declared dependency, not a phantom")
    }

    // MARK: - Resolution → file→file edges

    func testQuotedIncludeResolvesAgainstIncluderDirThenRepoRoot() {
        let known: Set<String> = [
            "base/logging.h", "net/socket.h", "net/socket.cc", "common/util.h",
        ]
        // 1. the includer's own directory first (the `"…"` search the standard specifies)
        XCTAssertEqual(BaseClustering.resolveInternalImport(importer: "net/socket.cc", spec: "socket.h", known: known),
                       "net/socket.h")
        // 2. then the include path, which for a checkout is the repo root (`-I.`)
        XCTAssertEqual(BaseClustering.resolveInternalImport(importer: "net/socket.cc", spec: "base/logging.h", known: known),
                       "base/logging.h")
        // `..` walks out of the includer's directory
        XCTAssertEqual(BaseClustering.resolveInternalImport(importer: "net/socket.cc", spec: "../common/util.h", known: known),
                       "common/util.h")
        // a system header / a generated header that isn't checked in resolves to nothing → no edge
        XCTAssertNil(BaseClustering.resolveInternalImport(importer: "net/socket.cc", spec: "stdio.h", known: known))
        XCTAssertNil(BaseClustering.resolveInternalImport(importer: "net/socket.cc", spec: "net/socket.mojom.h", known: known))
    }

    func testIncluderDirWinsOverRepoRoot() {
        // Both candidates exist; the preprocessor searches the includer's directory first.
        let known: Set<String> = ["util.h", "net/util.h"]
        XCTAssertEqual(BaseClustering.resolveInternalImport(importer: "net/socket.cc", spec: "util.h", known: known),
                       "net/util.h")
    }

    /// The root-relative search is enabled by the IMPORTER's language. Applying it to every language would
    /// let a JS `import "react"` bind to a stray root-level `react.js` — a false internal edge.
    func testRootRelativeSearchIsCOnlyAndDoesNotLeakIntoJS() {
        let known: Set<String> = ["react.js", "store/api.ts"]
        XCTAssertNil(BaseClustering.resolveInternalImport(importer: "src/a.ts", spec: "react", known: known),
                     "a bare JS specifier is an npm package, never a repo file")
        XCTAssertNil(BaseClustering.resolveInternalImport(importer: "src/a.ts", spec: "store/api", known: known))
    }

    // MARK: - End to end: includes drive the archipelago

    /// The payoff — on a C repo the include graph now supplies the structural signal that base clustering
    /// bundles into inter-island ribbons. Before this, a C/C++ repo produced no imports AND no functions, so
    /// `fileEdges` had nothing at all to work with.
    func testIncludeGraphProducesBaseLinks() {
        let files: [FileEntry] = [
            FileEntry(path: "base/logging.cc", loc: 300, bytes: 6000),
            FileEntry(path: "base/logging.h", loc: 120, bytes: 2400),
            FileEntry(path: "net/socket.cc", loc: 300, bytes: 6000),
            FileEntry(path: "net/socket.h", loc: 120, bytes: 2400),
            FileEntry(path: "ui/window.cc", loc: 300, bytes: 6000),
            FileEntry(path: "ui/window.h", loc: 120, bytes: 2400),
        ]
        let sources: [String: String] = [
            "net/socket.cc": "#include \"net/socket.h\"\n#include \"base/logging.h\"\n#include <vector>\n",
            "ui/window.cc":  "#include \"ui/window.h\"\n#include \"base/logging.h\"\n#include <gtest/gtest.h>\n",
            "base/logging.cc": "#include \"base/logging.h\"\n",
        ]
        var importsByFile: [String: [ImportSpec]] = [:]
        for (path, content) in sources { importsByFile[path] = ImportExtractor.extract(path: path, content: content) }

        let g = CodeGraph.build(repo: RepoModel(root: "/r", files: files), functionsByFile: [:],
                                importsByFile: importsByFile, callEdges: [], externalRefs: [])

        // Resolved quoted includes become file→file edges — with no call graph in play at all.
        let (directed, _, _) = BaseClustering.fileEdges(g, knownFiles: Set(files.map(\.path)))
        XCTAssertTrue(directed.contains { $0.from == "net/socket.cc" && $0.to == "base/logging.h" },
                      "net depends on base via a quoted include")
        XCTAssertTrue(directed.contains { $0.from == "ui/window.cc" && $0.to == "base/logging.h" })
        XCTAssertFalse(directed.contains { $0.from == "net/socket.cc" && $0.to.hasPrefix("ui/") },
                       "net and ui never include each other")

        // Angle includes stay libraries: module nodes tagged external, never file edges.
        XCTAssertEqual(g.node(NodeID.module("gtest"))?.detail, "external")
        XCTAssertEqual(g.node(NodeID.module("vector"))?.detail, "external")
        XCTAssertEqual(g.node(NodeID.module("base/logging.h"))?.detail, "internal")

        // …and the partition bundles them into ribbons pointing at the shared base.
        let p = BaseClustering.cluster(g)
        XCTAssertTrue(p.links.contains { $0.from == "base:net" && $0.to == "base:base" },
                      "net → base ribbon, derived purely from #include")
    }
}
