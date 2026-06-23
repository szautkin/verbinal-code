import Foundation

/// Shared lexer character predicates for the hand-written highlighters (C, C#, Kotlin, Rust, Python, and
/// the table-driven `LexerHighlighter`). Each highlighter previously carried byte-identical copies of these
/// — `isScreamingCase` alone was duplicated nine times across the package — which let the rules silently
/// drift (e.g. C's numeric set quietly diverged from the rest). This is the single source of truth; the few
/// genuine per-language differences are expressed as parameters here, not as forked copies.
public enum LexChars {
    /// Identifier start: an ASCII letter, `_`, or any non-ASCII scalar (`> 127`). (JS/TS additionally allow
    /// `$`; that one outlier is OR'd in at its call site rather than parameterized.)
    public static func isIdentStart(_ c: UInt16) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c > 127
    }
    /// Identifier continuation: an identifier-start char or an ASCII digit.
    public static func isIdentCont(_ c: UInt16) -> Bool { isIdentStart(c) || (c >= 48 && c <= 57) }

    /// True when `w`'s first scalar is an uppercase letter (the Type-name heuristic).
    public static func firstIsUpper(_ w: String) -> Bool {
        w.unicodeScalars.first.map { CharacterSet.uppercaseLetters.contains($0) } == true
    }
    /// SCREAMING_SNAKE_CASE: at least two chars, at least one uppercase letter, and no lowercase letters
    /// (the constant-name heuristic; digits / `_` between the capitals are fine).
    public static func isScreamingCase(_ w: String) -> Bool {
        guard w.count >= 2 else { return false }
        var hasUpper = false
        for ch in w.unicodeScalars {
            if CharacterSet.lowercaseLetters.contains(ch) { return false }
            if CharacterSet.uppercaseLetters.contains(ch) { hasUpper = true }
        }
        return hasUpper
    }

    /// Characters that may appear inside a numeric literal — used by a scanner only to find where a literal
    /// it has already opened ends. Base set: digits, `.`, and ASCII letters (hex digits + exponent/type
    /// suffixes). `underscore` admits digit separators (C# / Kotlin / Rust / Python / JS — but NOT C);
    /// `exponentSign` admits a `+`/`-` (Python's `1e+5`).
    public static func isNumberChar(_ c: UInt16, underscore: Bool = true, exponentSign: Bool = false) -> Bool {
        if (c >= 48 && c <= 57) || c == 46 || (c >= 97 && c <= 122) || (c >= 65 && c <= 90) { return true }
        if underscore && c == 95 { return true }
        if exponentSign && (c == 43 || c == 45) { return true }
        return false
    }

    /// Classify a bare identifier `word` into its token kind — the cascade every brace-language highlighter
    /// shares: a member access (`prevDot`) is a property; a keyword is a keyword; SCREAMING_SNAKE is a
    /// constant; an UpperCamelCase name is a type; otherwise a plain identifier.
    public static func classifyWord(_ word: String, prevDot: Bool, keywords: Set<String>) -> TokenKind {
        if prevDot { return .property }
        if keywords.contains(word) { return .keyword }
        if isScreamingCase(word) { return .constant }
        if firstIsUpper(word) { return .type }
        return .identifier
    }
}
