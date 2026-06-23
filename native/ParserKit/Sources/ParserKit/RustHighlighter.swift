import Foundation
import SyntaxCore

/// Pure-Swift Rust highlighter + structural checker. Rust is hostile to a flat scanner in three
/// ways, each handled here: (1) **lifetimes/labels** (`'a`, `'static`, `'outer:`) look like an
/// unterminated char literal — disambiguated precisely (`'`+ident-not-closed-by-`'` is a lifetime;
/// `'x'` / `'\n'` is a char); (2) **raw strings** `r#"…"#` / `br#"…"#` / `cr#"…"#` whose body is
/// literal and ends only at `"` + the SAME number of `#`; (3) **nested** `/* */` comments. Strings
/// are multiline. Because Rust has no preprocessor, it earns the FULL safe diagnostic set:
/// delimiter-balance + unterminated string/raw-string/char/comment. The scan skeleton (whitespace /
/// comments / number / identifier / brackets) is the shared `LexCore.run`; the lifetime/label,
/// raw-string-prefix, and string/char scanners below are Rust-specific. Validated against
/// tree-sitter-rust.
enum RustHighlighter {

    static let keywords: Set<String> = [
        "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum",
        "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move",
        "mut", "pub", "ref", "return", "self", "Self", "static", "struct", "super", "trait", "true",
        "type", "union", "unsafe", "use", "where", "while", "abstract", "become", "box", "do",
        "final", "macro", "override", "priv", "try", "typeof", "unsized", "virtual", "yield", "gen",
        "default", "macro_rules", "bool", "char", "str", "u8", "u16", "u32", "u64", "u128", "usize",
        "i8", "i16", "i32", "i64", "i128", "isize", "f32", "f64",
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
        preLiteralMatchers: [],
        stringQuote: 34,
        stringScanner: { s, n, i in let r = scanString(s, n, i); return (r.end, r.terminated) },
        charScanner: { s, n, i in let r = scanChar(s, n, i); return (r.end, true, !r.terminated) },
        charDiagMessage: "unterminated character literal",
        identPrefixMatcher: { s, n, i, sink in rustIdentPrefix(s, n, i, sink) },
        lifetimeMatcher: { s, n, i, sink in rustLifetime(s, n, i, sink) },
        clearLineStartBeforeComments: false,
        directiveSetsLineStartFalseAfterComments: false)

    // MARK: custom matchers

    /// At a `'`, claim a lifetime/label (`.attribute`) when the next char is an ASCII letter/`_` and
    /// it is NOT immediately closed by `'` (which would be a char literal). Declines otherwise so the
    /// generic char branch runs. Replicates the original `'` lifetime pre-check exactly.
    private static func rustLifetime(_ s: [UInt16], _ n: Int, _ i: Int, _ sink: LexCore.LexSink) -> Int? {
        if i + 1 < n, isLifetimeStart(s[i + 1]), !(i + 2 < n && s[i + 2] == 39) {
            var j = i + 1; while j < n && isIdentCont(s[j]) { j += 1 }
            sink.add(i, j, .attribute); return j   // lifetime/label
        }
        return nil
    }

    /// At an identifier word, claim a prefixed string/char literal: `r`/`br`/`cr` + (optional `#`s) +
    /// `"` is a raw string; `b"`/`c"` is a byte/C string; `b'` is a byte char. Declines (nil)
    /// otherwise so the driver classifies the bare word. Replicates the original ident-branch prefix
    /// logic exactly (including requiring a next char `j < n`).
    private static func rustIdentPrefix(_ s: [UInt16], _ n: Int, _ i: Int, _ sink: LexCore.LexSink) -> Int? {
        var j = i; while j < n && isIdentCont(s[j]) { j += 1 }
        let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i)
        guard j < n else { return nil }
        let nx = s[j]
        // Raw string r/br/cr followed by (optional #s) then `"`. NOTE: `r#ident` with NO `"` is a RAW
        // IDENTIFIER (e.g. r#match, r#type), not a string — fall through.
        if word == "r" || word == "br" || word == "cr" {
            var p = j; while p < n && s[p] == 35 { p += 1 }
            if p < n && s[p] == 34 {
                let (end, ok) = scanRawString(s, n, j)
                sink.add(i, end, .string); if !ok { sink.diag(i, "unterminated raw string literal") }
                return end
            }
        }
        if (word == "b" || word == "c") && nx == 34 {       // byte / C string
            let (end, ok) = scanString(s, n, j)
            sink.add(i, end, .string); if !ok { sink.diag(i, "unterminated string literal") }
            return end
        }
        if word == "b" && nx == 39 {                        // byte char b'x'
            let (end, ok) = scanChar(s, n, j)
            sink.add(i, end, .string); if !ok { sink.diag(i, "unterminated character literal") }
            return end
        }
        return nil
    }

    // MARK: scanners

    /// `"…"` — multiline (a newline does NOT terminate; only EOF leaves it unterminated).
    private static func scanString(_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, terminated: Bool) {
        var i = start + 1
        while i < n {
            if s[i] == 92 { i += 2; continue }
            if s[i] == 34 { return (i + 1, true) }
            i += 1
        }
        return (n, false)
    }

    /// `r#…#"…"#…#` — `start` is the first `#` or `"`. The body ends only at `"` followed by exactly
    /// the opening number of `#`. Body is fully literal.
    private static func scanRawString(_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, terminated: Bool) {
        var i = start
        var hashes = 0
        while i < n && s[i] == 35 { hashes += 1; i += 1 }
        guard i < n, s[i] == 34 else { return (i, false) }
        i += 1
        while i < n {
            if s[i] == 34 {
                var k = i + 1, m = 0
                while m < hashes, k < n, s[k] == 35 { k += 1; m += 1 }
                if m == hashes { return (k, true) }
            }
            i += 1
        }
        return (n, false)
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

    // Lexer char predicates: SyntaxCore.LexChars (single source of truth). isLifetimeStart below stays
    // Rust-specific (ASCII-only, excludes >127).
    private static func isIdentCont(_ c: UInt16) -> Bool { LexChars.isIdentCont(c) }
    /// A lifetime/label name starts with an ASCII letter or `_` (Unicode lifetimes are vanishingly
    /// rare; excluding `>127` keeps emoji/multibyte char literals from being read as lifetimes).
    private static func isLifetimeStart(_ c: UInt16) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
    }
}
