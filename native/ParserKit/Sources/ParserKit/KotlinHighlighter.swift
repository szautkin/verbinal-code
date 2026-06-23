import Foundation
import SyntaxCore

/// Pure-Swift Kotlin highlighter + structural checker. Kotlin defeats the flat shared lexer in four
/// ways, each handled here: (1) `${…}`/`$id` string interpolation (brace-aware, recurses into nested
/// strings — like `PythonHighlighter` f-strings); (2) **raw** `"""…"""` strings (no escapes; a run of
/// ≥3 quotes closes, extra leading quotes are content); (3) **nested** `/* … */` block comments;
/// (4) backtick `` `identifiers` `` (raw, no string/bracket semantics inside). Emits the same safe,
/// false-positive-free diagnostic subset as the other backends: delimiter-balance + unterminated
/// strings/chars/block-comments. The scan skeleton (whitespace / comments / number / identifier /
/// brackets) is the shared `LexCore.run`; the `@`annotation, backtick, and string/char scanners
/// below are Kotlin-specific. Validated against tree-sitter-kotlin.
enum KotlinHighlighter {

    static let keywords: Set<String> = [
        "package", "import", "class", "interface", "object", "fun", "val", "var", "typealias",
        "constructor", "by", "where", "this", "super", "if", "else", "when", "try", "catch",
        "finally", "for", "do", "while", "throw", "return", "continue", "break", "as", "is", "in",
        "out", "dynamic", "public", "private", "protected", "internal", "enum", "sealed",
        "annotation", "data", "inner", "value", "abstract", "final", "open", "const", "lateinit",
        "vararg", "noinline", "crossinline", "override", "inline", "external", "suspend", "tailrec",
        "operator", "infix", "reified", "expect", "actual", "companion", "init", "get", "set",
        "field", "true", "false", "null",
    ]

    static func highlight(_ source: String) -> HighlightResult {
        LexCore.run(source, profile: profile)
    }

    private static let profile = LexCore.LanguageProfile(
        keywords: keywords,
        nestedBlockComments: true,
        balanceBrackets: true,
        lineCommentSpliceAware: false,
        numberUnderscore: true,
        cDigitSeparators: false,
        directives: false,
        directiveMatcher: nil,
        preLiteralMatchers: [kotlinAnnotation, kotlinBacktick],
        stringQuote: 34,
        stringScanner: { s, n, i in
            let triple = (i + 2 < n && s[i + 1] == 34 && s[i + 2] == 34)
            let r = scanString(s, n, quoteStart: i, triple: triple)
            return (r.end, r.terminated)
        },
        charScanner: { s, n, i in let r = scanChar(s, n, i); return (r.end, true, !r.terminated) },
        charDiagMessage: "unterminated character literal",
        identPrefixMatcher: nil,
        lifetimeMatcher: nil,
        clearLineStartBeforeComments: false,
        directiveSetsLineStartFalseAfterComments: false)

    // MARK: custom matchers

    /// `@annotation` (with optional use-site target like `@get:`, `@field:`). Fires only on `@`;
    /// emits `.attribute` for the trimmed name, or just steps past a lone `@`. Always claims when the
    /// char is `@` (returns the new index), declines otherwise. Replicates the original `@` branch.
    private static let kotlinAnnotation: LexCore.LexMatcher = { s, n, i, sink in
        guard s[i] == 64 else { return nil }
        var j = i + 1
        while j < n && (isIdentCont(s[j]) || s[j] == 58 || s[j] == 46) { j += 1 }
        while j > i + 1 && (s[j - 1] == 58 || s[j - 1] == 46) { j -= 1 }
        if j > i + 1 { sink.add(i, j, .attribute); return j } else { return i + 1 }
    }

    /// `` `backtick identifier` `` (raw — no string/bracket semantics inside). Fires only on a
    /// backtick; emits `.identifier` and diags an unterminated one. Replicates the original branch.
    private static let kotlinBacktick: LexCore.LexMatcher = { s, n, i, sink in
        guard s[i] == 96 else { return nil }
        let (end, ok) = scanBacktick(s, n, i)
        sink.add(i, end, .identifier)
        if !ok { sink.diag(i, "unterminated backtick identifier") }
        return end
    }

    // MARK: scanners

    /// `"…"` (regular: `\` escapes, single-line) or `"""…"""` (raw: no escapes, multiline). Both
    /// support `${…}` interpolation. Returns the index past the close and whether it closed.
    /// Cap on nested-interpolation recursion — prevents a stack overflow on pathological input.
    private static let maxInterpDepth = 48

    private static func scanString(_ s: [UInt16], _ n: Int, quoteStart: Int, triple: Bool, depth: Int = 0) -> (end: Int, terminated: Bool) {
        var i = quoteStart + (triple ? 3 : 1)
        while i < n {
            let c = s[i]
            if !triple && c == 92 { i += 2; continue }                  // escape (regular only)
            if c == 36 && i + 1 < n && s[i + 1] == 123 {                // ${ interpolation
                i = scanInterpolation(s, n, i + 2, depth: depth); continue
            }
            if triple {
                if c == 34 {                                            // run of ≥3 quotes closes (extras are content)
                    var k = i; while k < n && s[k] == 34 { k += 1 }
                    let run = k - i
                    if run >= 3 { return (i + run, true) }
                    i = k; continue
                }
                i += 1
            } else {
                if c == 10 { return (i, false) }                        // regular strings are single-line
                if c == 34 { return (i + 1, true) }
                i += 1
            }
        }
        return (n, false)
    }

    /// Body of a `${…}` interpolation starting just after `${`. Brace-depth tracked; recurses into
    /// nested strings/chars/backticks (which may hold braces and quotes). Returns the index past `}`.
    private static func scanInterpolation(_ s: [UInt16], _ n: Int, _ start: Int, depth: Int = 0) -> Int {
        var i = start
        var braces = 1
        while i < n && braces > 0 {
            let c = s[i]
            if c == 123 { braces += 1; i += 1 }
            else if c == 125 { braces -= 1; i += 1 }
            else if c == 34 {
                if depth < maxInterpDepth {
                    let triple = (i + 2 < n && s[i + 1] == 34 && s[i + 2] == 34)
                    i = scanString(s, n, quoteStart: i, triple: triple, depth: depth + 1).end
                } else { i += 1 }
            }
            else if c == 39 { i = scanChar(s, n, i).end }
            else if c == 96 { i = scanBacktick(s, n, i).end }
            else if c == 47 && i + 1 < n && s[i + 1] == 47 { while i < n && s[i] != 10 { i += 1 } }   // // comment
            else { i += 1 }
        }
        return i
    }

    private static func scanChar(_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, terminated: Bool) {
        var i = start + 1
        while i < n {
            let c = s[i]
            if c == 92 { i += 2; continue }
            if c == 10 { return (i, false) }
            if c == 39 { return (i + 1, true) }
            i += 1
        }
        return (n, false)
    }

    private static func scanBacktick(_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, terminated: Bool) {
        var i = start + 1
        while i < n {
            if s[i] == 96 { return (i + 1, true) }
            if s[i] == 10 { return (i, false) }
            i += 1
        }
        return (n, false)
    }

    // MARK: predicates

    // Lexer char predicates live in SyntaxCore.LexChars (single source of truth).
    private static func isIdentCont(_ c: UInt16) -> Bool { LexChars.isIdentCont(c) }
}
