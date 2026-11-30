import XCTest
@testable import VerbinalCode

/// The shipping `#include` scan is a byte-level state machine (`extractCScanning`); the readable route
/// through `codeMask` (`extractCReference`) is kept as its oracle. These diff the two.
///
/// This matters because the fast path was adopted for speed — `codeMask` was 510 ms of the 614 ms spent on
/// 8,000 Chromium C files — and a speedup that changes which edges the board draws is not a speedup. The
/// adversarial corpus below is the FP-free bar restated: a commented-out or raw-string `#include` must not
/// become an edge, in either implementation.
///
/// Set `VERBINAL_SCALE_REPO` to additionally diff the two over every C/C++/ObjC file in a real checkout.
final class ImportExtractorCDifferentialTests: XCTestCase {

    private func assertAgree(_ source: String, _ label: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        let fast = ImportExtractor.extractCScanning(source)
        let reference = ImportExtractor.extractCReference(source)
        // `extractCScanning` is deduped by the caller, exactly as the reference is internally.
        var seen = Set<ImportSpec>()
        let fastDeduped = fast.filter { seen.insert($0).inserted }
        XCTAssertEqual(fastDeduped, reference, "\(label): scanner and reference disagree", file: file, line: line)
    }

    func testAgreeOnTheOrdinaryForms() {
        assertAgree("""
        #include <stdio.h>
        #include <gtest/gtest.h>
        #include "base/logging.h"
        #import <Foundation/Foundation.h>
        #   include <vector>
          #\tinclude "x.h"
        """, "ordinary forms")
    }

    func testAgreeOnCommentsAndDirectivesThatNameNoFile() {
        assertAgree("""
        // #include <evil.h>
        /* #include "evil/one.h" */
        /*
         * #include <evil/multiline.h>
         */
        #include FOO_HEADER
        #include <unterminated
        #include ""
        #includes <notadirective.h>
        #define INCLUDE "not/an/include.h"
        #if BUILDFLAG(IS_WIN)
        #include <windows.h>
        #endif
        #include <real.h>
        """, "comments + non-include directives")
    }

    func testAgreeOnRawStringsAndStrings() {
        assertAgree(#"""
        const char* kGenerated = R"(
        #include "evil/fake.h"
        )";
        auto a = R"cpp(#include <evilA>)cpp";
        auto b = u8R"(#include <evilB>)";
        auto c = LR"delim(
        #include <evilC>
        )delim";
        const char* msg = "see base/logging.h for details";
        #include "real/thing.h"
        """#, "raw strings + ordinary strings")
    }

    /// The quirks the scanner deliberately mirrors rather than "fixes": `codeMask` nests block comments
    /// (C's do not), treats a backtick as a line-spanning string, and ends `'`/`"` at end of line. If either
    /// side is ever changed, these fail rather than silently diverging on real code.
    func testAgreeOnCodeMaskQuirks() {
        assertAgree("/* outer /* inner */ #include <a.h>\n#include <b.h>\n", "nested block comment")
        assertAgree("const char* s = `;\n#include <a.h>\n`;\n#include <b.h>\n", "backtick spans lines")
        assertAgree("const char* s = \"unterminated;\n#include <a.h>\n", "unterminated \" ends at EOL")
        assertAgree("char c = '\\'';\n#include <a.h>\n", "escaped quote in a char literal")
        assertAgree("int x = 1'000'000;\n#include <a.h>\n", "C++14 digit separators")
        assertAgree("#include <a.h> /* trailing */ int x;\n", "trailing block comment")
        assertAgree("#include <a.h> // trailing\n", "trailing line comment")
    }

    func testAgreeOnEdgeShapes() {
        assertAgree("", "empty file")
        assertAgree("\n\n\n", "blank lines only")
        assertAgree("#", "a lone hash")
        assertAgree("#include", "directive with no spec")
        assertAgree("#include <", "opener with nothing after it")
        assertAgree("no directives here at all\nint main() { return 0; }\n", "no includes")
        assertAgree("#include <ünïcode/héader.h>\n#include \"ünïcode/ößer.h\"\n", "non-ASCII spec")
        assertAgree("#include <a.h>", "no trailing newline")
        assertAgree("\u{FEFF}#include <a.h>\n", "BOM before the directive")
    }

    /// Non-ASCII must not be mistaken for a delimiter — the byte scan's core safety claim.
    func testAgreeWithMultibyteCharactersAround() {
        assertAgree("""
        // 日本語のコメント #include <evil.h>
        const char* s = "émoji 🎉 and a \\" quote";
        #include <real.h>
        """, "multibyte in comments and strings")
    }

    // MARK: - Differential over a real checkout

    func testAgreeOverRealRepo() throws {
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_SCALE_REPO"],
              FileManager.default.fileExists(atPath: root) else {
            throw XCTSkip("set VERBINAL_SCALE_REPO=<repo path> to diff over a real C/C++ corpus")
        }
        let limit = Int(ProcessInfo.processInfo.environment["VERBINAL_DIFF_FILES"] ?? "") ?? 25_000
        let paths = RepoLoader.workingPaths(root: root, maxFiles: RepoLoader.noFileLimit)
            .lazy.filter { ImportExtractor.isCLike(($0 as NSString).pathExtension.lowercased()) }
            .prefix(limit)

        var checked = 0, mismatches: [String] = []
        for path in paths {
            guard let content = SourceRead.content(fullPath: root + "/" + path) else { continue }
            checked += 1
            let fast = ImportExtractor.extractCScanning(content)
            var seen = Set<ImportSpec>()
            let fastDeduped = fast.filter { seen.insert($0).inserted }
            let reference = ImportExtractor.extractCReference(content)
            if fastDeduped != reference, mismatches.count < 10 {
                mismatches.append("\(path)\n   fast: \(fastDeduped.prefix(6))\n   ref : \(reference.prefix(6))")
            }
        }
        print("=== C include differential: \(checked) files of \(root), \(mismatches.count) mismatches ===")
        for m in mismatches { print("  " + m) }
        XCTAssertGreaterThan(checked, 0, "the corpus should contain C files")
        XCTAssertTrue(mismatches.isEmpty, "scanner must match the reference on every real file")
    }
}
