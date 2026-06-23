import Foundation
import SyntaxCore

/// Pure-Swift C# highlighter + structural checker. C# has four string forms a flat scanner can't
/// handle, each handled here: (1) **verbatim** `@"…"` — `\` is literal, `""` is the only escape,
/// spans lines; (2) **interpolated** `$"…{expr}…"` — `{…}` is brace-aware and recurses into nested
/// strings (`$"{dict["k"]}"`), `{{`/`}}` are literal; (3) **verbatim interpolated** `$@"…"`/`@$"…"`;
/// (4) **raw** `"""…"""` (C# 11) — N opening quotes, body literal (lone `"`, braces), closes on N
/// quotes. Diagnostics are **unterminated string/char/comment only** — like C, delimiter-balance is
/// omitted (the `#if`/`#else`/`#endif` preprocessor can split brace pairs). The scan skeleton
/// (whitespace / `#` directive / comments / number / identifier) is the shared `LexCore.run`; the
/// combined `"`/`@`/`$` string-or-identifier matcher and the string/char scanners below are
/// C#-specific. Validated vs tree-sitter-c-sharp.
enum CSharpHighlighter {

    static let keywords: Set<String> = [
        "abstract", "as", "base", "bool", "break", "byte", "case", "catch", "char", "checked",
        "class", "const", "continue", "decimal", "default", "delegate", "do", "double", "else",
        "enum", "event", "explicit", "extern", "false", "finally", "fixed", "float", "for",
        "foreach", "goto", "if", "implicit", "in", "int", "interface", "internal", "is", "lock",
        "long", "namespace", "new", "null", "object", "operator", "out", "override", "params",
        "private", "protected", "public", "readonly", "ref", "return", "sbyte", "sealed", "short",
        "sizeof", "stackalloc", "static", "string", "struct", "switch", "this", "throw", "true",
        "try", "typeof", "uint", "ulong", "unchecked", "unsafe", "ushort", "using", "virtual",
        "void", "volatile", "while", "async", "await", "dynamic", "get", "set", "init", "var",
        "when", "where", "with", "yield", "record", "nameof", "nint", "nuint", "partial", "global",
        "required", "scoped", "file", "managed", "unmanaged", "notnull",
    ]

    static func highlight(_ source: String) -> HighlightResult {
        LexCore.run(source, profile: profile)
    }

    private static let profile = LexCore.LanguageProfile(
        keywords: keywords,
        nestedBlockComments: false,
        balanceBrackets: false,                 // C# emits NO bracket diags (preprocessor)
        lineCommentSpliceAware: false,
        numberUnderscore: true,
        cDigitSeparators: false,
        directives: true,
        directiveMatcher: csharpDirective,
        preLiteralMatchers: [csharpStringOrAt],
        stringQuote: nil,                       // C# fully owns `"` in csharpStringOrAt
        stringScanner: nil,
        charScanner: { s, n, i in let r = scanChar(s, n, i); return (r.end, true, !r.terminated) },
        charDiagMessage: "unterminated character literal",
        identPrefixMatcher: nil,
        lifetimeMatcher: nil,
        clearLineStartBeforeComments: true,     // C# clears atLineStart BEFORE comments
        directiveSetsLineStartFalseAfterComments: false)

    // MARK: custom matchers

    /// `# preprocessor directive line` — the whole line is `.attribute` (label/expr free-text:
    /// apostrophes/braces in `#region`/`#error` aren't code). Does NOT enter a diag-suppressing
    /// directive state (C#, unlike C, still flags unterminated strings/comments elsewhere).
    private static let csharpDirective: LexCore.DirectiveMatcher = { s, n, i, sink in
        guard s[i] == 35 else { return nil }
        var j = i; while j < n && s[j] != 10 { j += 1 }
        sink.add(i, j, .attribute)
        return LexCore.DirectiveResult(newIndex: j, entersDirective: false)
    }

    /// At `"`/`@`/`$`: an optional `@`/`$` prefix run then a `"` is a string (verbatim/interpolated/
    /// raw); a `@` before an identifier is a verbatim identifier; a lone `@`/`$` is skipped. Fires
    /// only on those three first chars; always claims for them. Replicates the original combined
    /// string-or-`@`-identifier branch exactly.
    private static let csharpStringOrAt: LexCore.LexMatcher = { s, n, i, sink in
        let c = s[i]
        guard c == 34 || c == 64 || c == 36 else { return nil }
        let pre = stringPrefix(s, n, i)
        if pre.quoteStart >= 0 {
            let (end, ok) = scanString(s, n, pre.quoteStart, verbatim: pre.verbatim, dollars: pre.dollars)
            sink.add(i, end, .string); if !ok { sink.diag(i, "unterminated string literal") }
            return end
        }
        if c == 64 && i + 1 < n && isIdentStart(s[i + 1]) {     // @verbatimIdentifier
            var j = i + 1; while j < n && isIdentCont(s[j]) { j += 1 }
            sink.add(i, j, .identifier)
            return j
        }
        return i + 1                                            // lone @ or $
    }

    // MARK: string forms

    /// At `i`, scan an optional `@`/`$` prefix run; if a `"` follows, return its index plus the
    /// flags. Otherwise `quoteStart == -1` (it's an `@`-identifier or a lone `@`/`$`).
    private static func stringPrefix(_ s: [UInt16], _ n: Int, _ i: Int) -> (verbatim: Bool, dollars: Int, quoteStart: Int) {
        var p = i, dollars = 0, verbatim = false
        while p < n, s[p] == 64 || s[p] == 36 {
            if s[p] == 36 { dollars += 1 } else { verbatim = true }
            p += 1
        }
        return (p < n && s[p] == 34) ? (verbatim, dollars, p) : (false, 0, -1)
    }

    /// Scan a string starting at the run of opening quotes `quoteStart`. ≥3 quotes → raw string;
    /// otherwise a single-quote regular/verbatim/interpolated string.
    /// Cap on nested-interpolation recursion — prevents a stack overflow on pathological input.
    private static let maxInterpDepth = 48

    private static func scanString(_ s: [UInt16], _ n: Int, _ quoteStart: Int, verbatim: Bool, dollars: Int, depth: Int = 0) -> (end: Int, terminated: Bool) {
        // Raw-string / empty-string quote-run detection applies ONLY when NOT verbatim: in a verbatim
        // string `@"…"` a run like `@"""` is `@"` + `""` (an escaped quote), not a `"""` raw delimiter.
        if !verbatim {
            var q = quoteStart; while q < n && s[q] == 34 { q += 1 }
            let open = q - quoteStart
            if open >= 3 {                                              // raw string """…"""
                // KNOWN LIMITATION: this raw scan isn't interpolation-aware, so a `$$"""…"""` raw-
                // INTERPOLATED string whose `{{…}}` holes contain NESTED `"""` raw strings (e.g.
                // `…Replace("""…""", …)`) closes at the inner `"""`. Only Roslyn's own compiler
                // torture tests do this; a correct fix needs full hole-aware raw scanning.
                var i = q
                while i < n {
                    if s[i] == 34 {
                        var k = i; while k < n && s[k] == 34 { k += 1 }
                        if k - i >= open { return (i + open, true) }
                        i = k
                    } else { i += 1 }
                }
                return (n, false)
            }
            if open == 2 { return (quoteStart + 2, true) }              // "" empty string
        }
        var i = quoteStart + 1
        while i < n {
            let c = s[i]
            if !verbatim && c == 92 { i += 2; continue }                // escape (non-verbatim only)
            if c == 34 {
                if verbatim && i + 1 < n && s[i + 1] == 34 { i += 2; continue }   // "" escaped quote
                return (i + 1, true)
            }
            if dollars > 0 && c == 123 {                                // { interpolation
                if i + 1 < n && s[i + 1] == 123 { i += 2; continue }    // {{ literal
                i = scanInterpolation(s, n, i + 1, depth: depth); continue
            }
            if dollars > 0 && c == 125 {                                // } (}} literal / stray)
                if i + 1 < n && s[i + 1] == 125 { i += 2; continue }
                i += 1; continue
            }
            if c == 10 && !verbatim { return (i, false) }               // non-verbatim strings are single-line
            i += 1
        }
        return (n, false)
    }

    /// Body of `{…}` interpolation (after `{`). Brace-aware; recurses into nested strings/chars.
    private static func scanInterpolation(_ s: [UInt16], _ n: Int, _ start: Int, depth: Int = 0) -> Int {
        var i = start, braces = 1
        while i < n && braces > 0 {
            let c = s[i]
            if c == 123 { braces += 1; i += 1 }
            else if c == 125 { braces -= 1; i += 1 }
            else if c == 34 || c == 64 || c == 36 {
                let pre = stringPrefix(s, n, i)
                if pre.quoteStart >= 0 && depth < maxInterpDepth {
                    i = scanString(s, n, pre.quoteStart, verbatim: pre.verbatim, dollars: pre.dollars, depth: depth + 1).end
                } else { i += 1 }
            }
            else if c == 39 { i = scanChar(s, n, i).end }
            else { i += 1 }
        }
        return i
    }

    private static func scanChar(_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, terminated: Bool) {
        var i = start + 1
        while i < n {
            if s[i] == 92 { i += 2; continue }
            if s[i] == 10 { return (i, false) }
            if s[i] == 39 { return (i + 1, true) }
            i += 1
        }
        return (n, false)
    }

    // MARK: predicates

    // Lexer char predicates live in SyntaxCore.LexChars (single source of truth).
    private static func isIdentStart(_ c: UInt16) -> Bool { LexChars.isIdentStart(c) }
    private static func isIdentCont(_ c: UInt16) -> Bool { LexChars.isIdentCont(c) }
}
