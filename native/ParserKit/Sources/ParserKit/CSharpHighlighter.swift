import Foundation
import SyntaxCore

/// Pure-Swift C# highlighter + structural checker. C# has four string forms a flat scanner can't
/// handle, each handled here: (1) **verbatim** `@"…"` — `\` is literal, `""` is the only escape,
/// spans lines; (2) **interpolated** `$"…{expr}…"` — `{…}` is brace-aware and recurses into nested
/// strings (`$"{dict["k"]}"`), `{{`/`}}` are literal; (3) **verbatim interpolated** `$@"…"`/`@$"…"`;
/// (4) **raw** `"""…"""` (C# 11) — N opening quotes, body literal (lone `"`, braces), closes on N
/// quotes. Diagnostics are **unterminated string/char/comment only** — like C, delimiter-balance is
/// omitted (the `#if`/`#else`/`#endif` preprocessor can split brace pairs). Validated vs
/// tree-sitter-c-sharp.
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
        let s = Array(source.utf16)
        let n = s.count
        var tokens: [TokenSpan] = []
        var diags: [Diagnostic] = []

        func add(_ a: Int, _ b: Int, _ k: TokenKind) {
            if b > a { tokens.append(TokenSpan(range: NSRange(location: a, length: b - a), kind: k)) }
        }
        func lineOf(_ off: Int) -> Int { var l = 1, k = 0; while k < off && k < n { if s[k] == 10 { l += 1 }; k += 1 }; return l }
        func diag(_ pos: Int, _ msg: String) {
            if diags.count < 50 {
                diags.append(Diagnostic(range: NSRange(location: min(pos, n), length: pos < n ? 1 : 0),
                                        line: lineOf(pos), message: msg, severity: .error))
            }
        }

        var i = 0
        var prevDot = false
        var atLineStart = true
        while i < n {
            let c = s[i]
            if c == 10 { atLineStart = true; i += 1; continue }
            if c == 32 || c == 9 || c == 13 { i += 1; continue }
            if c == 35 && atLineStart {                                  // # preprocessor directive line
                var j = i; while j < n && s[j] != 10 { j += 1 }          // (label/expr free-text — apostrophes,
                add(i, j, .attribute); i = j; continue                  //  braces in #region/#error aren't code)
            }
            atLineStart = false
            if c == 47 && i + 1 < n && s[i + 1] == 47 {                  // // line comment
                var j = i; while j < n && s[j] != 10 { j += 1 }
                add(i, j, .comment); i = j; prevDot = false; continue
            }
            if c == 47 && i + 1 < n && s[i + 1] == 42 {                  // /* block comment */ (not nested)
                var j = i + 2; while j + 1 < n && !(s[j] == 42 && s[j + 1] == 47) { j += 1 }
                let ok = j + 1 < n; let end = ok ? j + 2 : n
                add(i, end, .comment); if !ok { diag(i, "unterminated block comment") }
                i = end; prevDot = false; continue
            }
            if c == 34 || c == 64 || c == 36 {                          // string (opt. @/$ prefix) or @ident
                let pre = Self.stringPrefix(s, n, i)
                if pre.quoteStart >= 0 {
                    let (end, ok) = Self.scanString(s, n, pre.quoteStart, verbatim: pre.verbatim, dollars: pre.dollars)
                    add(i, end, .string); if !ok { diag(i, "unterminated string literal") }
                    i = end; prevDot = false; continue
                }
                if c == 64 && i + 1 < n && isIdentStart(s[i + 1]) {     // @verbatimIdentifier
                    var j = i + 1; while j < n && isIdentCont(s[j]) { j += 1 }
                    add(i, j, .identifier); i = j; prevDot = false; continue
                }
                i += 1; prevDot = false; continue                       // lone @ or $
            }
            if c == 39 {                                               // 'char'
                let (end, ok) = Self.scanChar(s, n, i)
                add(i, end, .string); if !ok { diag(i, "unterminated character literal") }
                i = end; prevDot = false; continue
            }
            if c >= 48 && c <= 57 {                                     // number
                var j = i; while j < n && isNumberChar(s[j]) { j += 1 }
                add(i, j, .number); i = j; prevDot = false; continue
            }
            if isIdentStart(c) {
                var j = i; while j < n && isIdentCont(s[j]) { j += 1 }
                let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i)
                let kind: TokenKind
                if prevDot { kind = .property }
                else if Self.keywords.contains(word) { kind = .keyword }
                else if isScreamingCase(word) { kind = .constant }
                else if firstIsUpper(word) { kind = .type }
                else { kind = .identifier }
                add(i, j, kind); i = j; prevDot = false; continue
            }
            // `()[]{}` are plain punctuation — delimiter-balance is unsafe for C# (preprocessor).
            prevDot = (c == 46)
            i += 1
        }
        return HighlightResult(tokens: tokens, diagnostics: diags)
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

    private static func isIdentStart(_ c: UInt16) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c > 127
    }
    private static func isIdentCont(_ c: UInt16) -> Bool { isIdentStart(c) || (c >= 48 && c <= 57) }
    private static func isNumberChar(_ c: UInt16) -> Bool {
        (c >= 48 && c <= 57) || c == 46 || c == 95 || (c >= 97 && c <= 122) || (c >= 65 && c <= 90)
    }
    private static func firstIsUpper(_ w: String) -> Bool {
        w.unicodeScalars.first.map { CharacterSet.uppercaseLetters.contains($0) } == true
    }
    private static func isScreamingCase(_ w: String) -> Bool {
        guard w.count >= 2 else { return false }
        var hasUpper = false
        for ch in w.unicodeScalars {
            if CharacterSet.lowercaseLetters.contains(ch) { return false }
            if CharacterSet.uppercaseLetters.contains(ch) { hasUpper = true }
        }
        return hasUpper
    }
}
