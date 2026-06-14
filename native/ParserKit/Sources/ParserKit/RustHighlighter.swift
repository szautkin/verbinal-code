import Foundation
import SyntaxCore

/// Pure-Swift Rust highlighter + structural checker. Rust is hostile to a flat scanner in three
/// ways, each handled here: (1) **lifetimes/labels** (`'a`, `'static`, `'outer:`) look like an
/// unterminated char literal — disambiguated precisely (`'`+ident-not-closed-by-`'` is a lifetime;
/// `'x'` / `'\n'` is a char); (2) **raw strings** `r#"…"#` / `br#"…"#` / `cr#"…"#` whose body is
/// literal and ends only at `"` + the SAME number of `#`; (3) **nested** `/* */` comments. Strings
/// are multiline. Because Rust has no preprocessor, it earns the FULL safe diagnostic set:
/// delimiter-balance + unterminated string/raw-string/char/comment. Validated against tree-sitter-rust.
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
        let s = Array(source.utf16)
        let n = s.count
        var tokens: [TokenSpan] = []
        var diags: [Diagnostic] = []
        var brackets: [(open: UInt16, pos: Int)] = []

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
        while i < n {
            let c = s[i]
            if c == 32 || c == 9 || c == 10 || c == 13 { i += 1; continue }
            if c == 47 && i + 1 < n && s[i + 1] == 47 {                  // // line comment (and /// doc)
                var j = i; while j < n && s[j] != 10 { j += 1 }
                add(i, j, .comment); i = j; prevDot = false; continue
            }
            if c == 47 && i + 1 < n && s[i + 1] == 42 {                  // /* nested block comment */
                let (end, ok) = scanBlockComment(s, n, i)
                add(i, end, .comment); if !ok { diag(i, "unterminated block comment") }
                i = end; prevDot = false; continue
            }
            if c == 34 {                                                // "multiline string"
                let (end, ok) = scanString(s, n, i)
                add(i, end, .string); if !ok { diag(i, "unterminated string literal") }
                i = end; prevDot = false; continue
            }
            if c == 39 {                                                // ' — lifetime/label or char
                // A lifetime starts with an ASCII letter or `_` (NOT a `>127` surrogate, so an emoji
                // char literal like '🎈' isn't mistaken for one) and is not closed by `'` next.
                if i + 1 < n, isLifetimeStart(s[i + 1]), !(i + 2 < n && s[i + 2] == 39) {
                    var j = i + 1; while j < n && isIdentCont(s[j]) { j += 1 }
                    add(i, j, .attribute); i = j; prevDot = false; continue   // lifetime/label
                }
                let (end, ok) = scanChar(s, n, i)
                add(i, end, .string); if !ok { diag(i, "unterminated character literal") }
                i = end; prevDot = false; continue
            }
            if c >= 48 && c <= 57 {                                     // number (with _ separators, suffixes)
                var j = i; while j < n && isNumberChar(s[j]) { j += 1 }
                add(i, j, .number); i = j; prevDot = false; continue
            }
            if isIdentStart(c) {                                        // identifier / keyword / string prefix
                var j = i; while j < n && isIdentCont(s[j]) { j += 1 }
                let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i)
                if j < n {
                    let nx = s[j]
                    // Raw string r/br/cr followed by (optional #s) then `"`. NOTE: `r#ident` with NO
                    // `"` is a RAW IDENTIFIER (e.g. r#match, r#type), not a string — fall through.
                    if word == "r" || word == "br" || word == "cr" {
                        var p = j; while p < n && s[p] == 35 { p += 1 }
                        if p < n && s[p] == 34 {
                            let (end, ok) = scanRawString(s, n, j)
                            add(i, end, .string); if !ok { diag(i, "unterminated raw string literal") }
                            i = end; prevDot = false; continue
                        }
                    }
                    if (word == "b" || word == "c") && nx == 34 {       // byte / C string
                        let (end, ok) = scanString(s, n, j)
                        add(i, end, .string); if !ok { diag(i, "unterminated string literal") }
                        i = end; prevDot = false; continue
                    }
                    if word == "b" && nx == 39 {                        // byte char b'x'
                        let (end, ok) = scanChar(s, n, j)
                        add(i, end, .string); if !ok { diag(i, "unterminated character literal") }
                        i = end; prevDot = false; continue
                    }
                }
                let kind: TokenKind
                if prevDot { kind = .property }
                else if Self.keywords.contains(word) { kind = .keyword }
                else if isScreamingCase(word) { kind = .constant }
                else if firstIsUpper(word) { kind = .type }
                else { kind = .identifier }
                add(i, j, kind); i = j; prevDot = false; continue
            }
            if c == 40 || c == 91 || c == 123 { brackets.append((c, i)) }
            else if c == 41 || c == 93 || c == 125 {
                let open: UInt16 = c == 41 ? 40 : (c == 93 ? 91 : 123)
                if brackets.last?.open == open { brackets.removeLast() } else { diag(i, "unbalanced delimiter") }
            }
            prevDot = (c == 46)
            i += 1
        }
        for b in brackets { diag(b.pos, "unclosed delimiter") }
        return HighlightResult(tokens: tokens, diagnostics: diags)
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

    private static func scanBlockComment(_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, terminated: Bool) {
        var i = start + 2
        var depth = 1
        while i < n {
            if i + 1 < n && s[i] == 47 && s[i + 1] == 42 { depth += 1; i += 2; continue }
            if i + 1 < n && s[i] == 42 && s[i + 1] == 47 { depth -= 1; i += 2; if depth == 0 { return (i, true) }; continue }
            i += 1
        }
        return (n, false)
    }

    // MARK: predicates

    private static func isIdentStart(_ c: UInt16) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c > 127
    }
    /// A lifetime/label name starts with an ASCII letter or `_` (Unicode lifetimes are vanishingly
    /// rare; excluding `>127` keeps emoji/multibyte char literals from being read as lifetimes).
    private static func isLifetimeStart(_ c: UInt16) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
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
