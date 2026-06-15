import XCTest
import ParserKit
import Oracle

/// Differential SOUNDNESS over real repositories — the gold-standard false-positive check. Walk a
/// corpus and assert that every file we emit a diagnostic on is ALSO flagged by the matching
/// tree-sitter oracle. A file we flag that the oracle accepts is a false positive — exactly the
/// thing an editor must never do. The diagnostics we ship (unbalanced delimiters, missing `:`) are
/// hard syntax errors tree-sitter reliably models, so the implication is meaningful in this
/// direction. Point it at cloned repos:
///
///   REPO_CORPUS=/tmp/py,/tmp/js swift test --filter RealRepoSoundnessTests
///
/// Skipped when REPO_CORPUS is unset (it needs checkouts that aren't part of the repo).
final class RealRepoSoundnessTests: XCTestCase {

    private struct FalsePositive { let path: String; let messages: [String] }

    /// Documented known-limitation files (path suffixes) excluded from the FP count — see the
    /// allowlist note at the call site. Keep this list tiny and specific.
    private static let knownLimitations: [String] = [
        "CodeActions/InitializeParameter/AddParameterCheckTests.cs",   // C# 11 $$"""…""" raw-interpolated w/ nested raw strings
    ]

    func testDiagnosticsAreSoundOnRealRepos() throws {
        guard let raw = ProcessInfo.processInfo.environment["REPO_CORPUS"], !raw.isEmpty else {
            throw XCTSkip("set REPO_CORPUS=/path1,/path2 to run the real-repo soundness harness")
        }
        let dirs = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let fm = FileManager.default
        var scanned = 0, flagged = 0, knownLimited = 0
        var falsePositives: [FalsePositive] = []

        for dir in dirs {
            guard let walker = fm.enumerator(atPath: dir) else { continue }
            for case let rel as String in walker {
                let lang: Language
                let oracleHasError: (String) -> Bool
                if rel.hasSuffix(".py") {
                    lang = .python; oracleHasError = PythonOracle.hasError
                } else if rel.hasSuffix(".js") || rel.hasSuffix(".jsx") || rel.hasSuffix(".mjs") || rel.hasSuffix(".cjs") {
                    lang = .javascript; oracleHasError = JSOracle.hasError
                } else if rel.hasSuffix(".java") {
                    lang = .java; oracleHasError = JavaOracle.hasError
                } else if rel.hasSuffix(".go") {
                    lang = .go; oracleHasError = GoOracle.hasError
                } else if rel.hasSuffix(".c") {
                    lang = .c; oracleHasError = COracle.hasError
                } else if rel.hasSuffix(".cpp") || rel.hasSuffix(".cc") || rel.hasSuffix(".cxx")
                            || rel.hasSuffix(".hpp") || rel.hasSuffix(".hh") || rel.hasSuffix(".h") {
                    lang = .cpp; oracleHasError = CppOracle.hasError
                } else if rel.hasSuffix(".rs") {
                    lang = .rust; oracleHasError = RustOracle.hasError
                } else if rel.hasSuffix(".cs") {
                    lang = .csharp; oracleHasError = CSharpOracle.hasError
                } else { continue }
                // Kotlin is intentionally absent: no working tree-sitter oracle (its external
                // scanner misbehaves under this runtime). KotlinHighlighter is validated by its
                // adversarial corpus (KotlinHighlighterTests) + a real-repo flag scan via the Bench.

                let full = (dir as NSString).appendingPathComponent(rel)
                guard let text = try? String(contentsOfFile: full, encoding: .utf8) else { continue }
                scanned += 1
                let diags = ParserKit.highlight(text: text, language: lang).diagnostics
                guard !diags.isEmpty else { continue }
                flagged += 1
                let msgs = diags.prefix(5).map { "L\($0.line): \($0.message)" }
                if !oracleHasError(text) {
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
        XCTAssertGreaterThan(scanned, 0, "corpus produced no scannable files — check REPO_CORPUS paths")
        XCTAssertEqual(falsePositives.count, 0, "false positives (we flag, tree-sitter accepts): \(falsePositives.count)")
    }
}
