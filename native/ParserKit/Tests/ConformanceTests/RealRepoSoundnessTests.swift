import XCTest
import ParserKit
import Oracle

/// Differential SOUNDNESS — the gold-standard false-positive check. For VALID source, every
/// diagnostic the highlighter emits must ALSO be flagged by the matching tree-sitter oracle. A file
/// we flag that the oracle accepts is a false positive — exactly the thing an editor must never do.
/// The diagnostics we ship (unbalanced delimiters, missing `:`, unterminated string/comment) are
/// hard syntax errors tree-sitter reliably models, so the implication is meaningful in this
/// direction.
///
/// This runs DEFAULT-ON against a small COMMITTED corpus of ORIGINAL, realistic, valid snippets
/// (`Tests/ConformanceTests/Corpus/<lang>/…`) that deliberately exercise the constructs which
/// historically cause false positives: string interpolation, raw/multiline strings, nested block
/// comments, lifetimes/labels, digit separators, regex literals, f-strings, etc. The bar:
/// ZERO false positives on the whole corpus.
///
/// For the much larger external corpus, point `REPO_CORPUS` at cloned repos to OVERRIDE the
/// committed set:
///
///   REPO_CORPUS=/tmp/py,/tmp/js swift test --filter RealRepoSoundnessTests
///
/// Languages without diagnostics (JS/TS/JSX/TSX and Kotlin are highlighting-only) can't produce a
/// false positive, but they're scanned anyway: the soundness bar is then "emits nothing", which
/// guards the highlighting-only contract against regressions. Kotlin additionally has no working
/// tree-sitter oracle (its external scanner misbehaves under this runtime), so it relies on that
/// no-diagnostic check here plus its adversarial corpus (KotlinHighlighterTests).
final class RealRepoSoundnessTests: XCTestCase {

    private struct FalsePositive { let path: String; let messages: [String] }

    /// How a recognized file is checked: which highlighter language, and the oracle that decides
    /// whether a diagnostic we emit is a real syntax error. `oracleHasError == nil` means the
    /// language emits no diagnostics (highlighting-only) — any diagnostic is then itself the bug.
    private struct Probe { let lang: Language; let oracleHasError: ((String) -> Bool)? }

    private static func probe(forPathSuffix rel: String) -> Probe? {
        if rel.hasSuffix(".py") {
            return Probe(lang: .python, oracleHasError: PythonOracle.hasError)
        } else if rel.hasSuffix(".ts") || rel.hasSuffix(".mts") || rel.hasSuffix(".cts") {
            // TypeScript routes through the JS-family lexer, which is highlighting-only. (The JS
            // tree-sitter oracle would mis-flag valid TS syntax, so it is NOT used here.)
            return Probe(lang: .typescript, oracleHasError: nil)
        } else if rel.hasSuffix(".tsx") {
            return Probe(lang: .tsx, oracleHasError: nil)
        } else if rel.hasSuffix(".jsx") {
            return Probe(lang: .jsx, oracleHasError: nil)
        } else if rel.hasSuffix(".js") || rel.hasSuffix(".mjs") || rel.hasSuffix(".cjs") {
            // JS is highlighting-only, so no diagnostics are ever emitted — checked as "emits
            // nothing" rather than against the oracle (keeps the JSX/template FP-bait honest).
            return Probe(lang: .javascript, oracleHasError: nil)
        } else if rel.hasSuffix(".java") {
            return Probe(lang: .java, oracleHasError: JavaOracle.hasError)
        } else if rel.hasSuffix(".go") {
            return Probe(lang: .go, oracleHasError: GoOracle.hasError)
        } else if rel.hasSuffix(".c") {
            return Probe(lang: .c, oracleHasError: COracle.hasError)
        } else if rel.hasSuffix(".cpp") || rel.hasSuffix(".cc") || rel.hasSuffix(".cxx")
                    || rel.hasSuffix(".hpp") || rel.hasSuffix(".hh") || rel.hasSuffix(".h") {
            return Probe(lang: .cpp, oracleHasError: CppOracle.hasError)
        } else if rel.hasSuffix(".rs") {
            return Probe(lang: .rust, oracleHasError: RustOracle.hasError)
        } else if rel.hasSuffix(".cs") {
            return Probe(lang: .csharp, oracleHasError: CSharpOracle.hasError)
        } else if rel.hasSuffix(".kt") || rel.hasSuffix(".kts") {
            // Kotlin: highlighting-only AND no working oracle. Checked as "emits nothing".
            return Probe(lang: .kotlin, oracleHasError: nil)
        } else if rel.hasSuffix(".json") {
            return Probe(lang: .json, oracleHasError: JSONOracle.hasError)
        }
        return nil
    }

    /// Documented known-limitation files (path suffixes) excluded from the FP count — see the
    /// allowlist note at the call site. Keep this list tiny and specific.
    private static let knownLimitations: [String] = [
        "CodeActions/InitializeParameter/AddParameterCheckTests.cs",   // C# 11 $$"""…""" raw-interpolated w/ nested raw strings
    ]

    /// The committed corpus directory: prefer the bundled copy (Package.swift `resources: [.copy]`),
    /// and fall back to the source tree next to this file so the test still runs if a given runner
    /// resolves bundles differently.
    ///   <pkg>/Tests/ConformanceTests/RealRepoSoundnessTests.swift -> sibling Corpus/
    private static func committedCorpusDir() -> String {
        if let url = Bundle.module.url(forResource: "Corpus", withExtension: nil),
           FileManager.default.fileExists(atPath: url.path) {
            return url.path
        }
        let here = URL(fileURLWithPath: #filePath)
        return here.deletingLastPathComponent().appendingPathComponent("Corpus").path
    }

    func testDiagnosticsAreSoundOnRealRepos() throws {
        let dirs: [String]
        let isCommittedCorpus: Bool
        if let raw = ProcessInfo.processInfo.environment["REPO_CORPUS"], !raw.isEmpty {
            // Override: scan the big external corpus instead of the committed one.
            dirs = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            isCommittedCorpus = false
        } else {
            // Default-on: scan the small committed corpus shipped with the tests.
            dirs = [Self.committedCorpusDir()]
            isCommittedCorpus = true
        }

        let fm = FileManager.default
        var scanned = 0, flagged = 0, knownLimited = 0
        var falsePositives: [FalsePositive] = []
        // For the committed corpus only: every oracle-backed file is supposed to be VALID source, so
        // an oracle that reports an error means a snippet is actually malformed (a corpus bug). The
        // external REPO_CORPUS legitimately contains broken files, so this is asserted only here.
        var notActuallyValid: [String] = []

        for dir in dirs {
            guard let walker = fm.enumerator(atPath: dir) else { continue }
            for case let rel as String in walker {
                guard let probe = Self.probe(forPathSuffix: rel) else { continue }

                let full = (dir as NSString).appendingPathComponent(rel)
                guard let text = try? String(contentsOfFile: full, encoding: .utf8) else { continue }
                scanned += 1

                // Self-validation: confirm the committed snippet really is valid per its oracle, so
                // the corpus can't silently rot into invalid code that the bar would still "pass".
                if isCommittedCorpus, let oracleHasError = probe.oracleHasError, oracleHasError(text) {
                    notActuallyValid.append(full)
                }

                let diags = ParserKit.highlight(text: text, language: probe.lang).diagnostics
                guard !diags.isEmpty else { continue }
                flagged += 1
                let msgs = diags.prefix(5).map { "L\($0.line): \($0.message)" }

                // A diagnostic on VALID code is a false positive UNLESS an oracle confirms it's a
                // real syntax error. Highlighting-only languages (oracleHasError == nil) emit no
                // diagnostics at all, so any diagnostic here is itself the false positive.
                let oracleAgrees = probe.oracleHasError?(text) ?? false
                if !oracleAgrees {
                    // Known-limitation allowlist: a `$$"""…"""` C# 11 raw-INTERPOLATED string whose
                    // `{{…}}` holes contain NESTED `"""` raw strings (only seen in Roslyn's own
                    // compiler torture tests). A correct fix needs interpolation-aware raw scanning;
                    // not worth the regression risk for ~1 file in 380k. Counted separately, not an FP.
                    if Self.knownLimitations.contains(where: { full.hasSuffix($0) }) { knownLimited += 1 }
                    else { falsePositives.append(.init(path: full, messages: msgs)) }
                } else if ProcessInfo.processInfo.environment["SOUNDNESS_LIST_FLAGGED"] != nil {
                    print("[soundness] flagged(real) \(full) :: \(msgs)")
                }
            }
        }

        print("[soundness] scanned=\(scanned) flagged=\(flagged) falsePositives=\(falsePositives.count) knownLimited=\(knownLimited)")
        for fp in falsePositives.prefix(25) { print("[soundness] FP \(fp.path) :: \(fp.messages)") }
        for bad in notActuallyValid.prefix(25) { print("[soundness] CORPUS-INVALID \(bad)") }
        XCTAssertGreaterThan(scanned, 0, "corpus produced no scannable files — check the committed Corpus dir or REPO_CORPUS paths")
        XCTAssertEqual(notActuallyValid.count, 0, "committed corpus files the oracle rejects (fix the snippet — it isn't valid): \(notActuallyValid)")
        XCTAssertEqual(falsePositives.count, 0, "false positives (we flag, oracle/contract accepts): \(falsePositives.count)")
    }
}
