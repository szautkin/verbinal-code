import Foundation
import SyntaxCore

/// Pure-Swift C / C++ highlighter + structural checker (C++ via `cpp: true`, which switches the
/// keyword set and enables raw string literals `R"delim(…)delim"`). C defeats the flat shared lexer
/// in ways the adversarial review pinned down, each handled here: (1) **C23 digit separators**
/// (`1'000`,
/// `0xDE'AD`) — the `'` between digits is consumed by the number scanner, so it never opens a
/// phantom char literal; (2) **bounded char-literal scan** — a `'` that doesn't close nearby is
/// treated as a stray apostrophe (no phantom string, no diagnostic); (3) **`#error`/`#warning`
/// free-text** — the rest of the line is skipped (apostrophes/brackets there aren't code);
/// (4) **line-comment splices** and **string line-continuations** (`\`+newline).
///
/// Diagnostics are limited to **unterminated strings and block comments**. Delimiter-balance is
/// deliberately NOT emitted for C: the preprocessor routinely produces lexically-unbalanced braces
/// in valid code — macros that continue a `{` opened by another macro (`embedCommonNumericalConfig`
/// … `} }`), and `#if`/`#else`/`#endif` branches that split a brace pair — so a flat balance check
/// cannot be false-positive-free without preprocessing (tree-sitter-c has the same blind spot).
/// Validated against tree-sitter-c.
enum CHighlighter {

    static let keywords: Set<String> = [
        "auto", "break", "case", "char", "const", "continue", "default", "do", "double", "else",
        "enum", "extern", "float", "for", "goto", "if", "inline", "int", "long", "register",
        "restrict", "return", "short", "signed", "sizeof", "static", "struct", "switch", "typedef",
        "union", "unsigned", "void", "volatile", "while", "_Alignas", "_Alignof", "_Atomic", "_Bool",
        "_Complex", "_Generic", "_Imaginary", "_Noreturn", "_Static_assert", "_Thread_local",
        "alignas", "alignof", "bool", "true", "false", "static_assert", "thread_local", "constexpr",
        "nullptr", "typeof", "typeof_unqual", "_BitInt", "asm", "__asm__", "__attribute__",
        "__attribute", "__declspec", "__restrict", "__restrict__", "__inline", "__inline__",
        "__volatile__", "__extension__", "__thread", "size_t", "ssize_t", "ptrdiff_t", "intptr_t",
        "uintptr_t", "wchar_t", "char8_t", "char16_t", "char32_t", "int8_t", "int16_t", "int32_t",
        "int64_t", "uint8_t", "uint16_t", "uint32_t", "uint64_t", "max_align_t", "NULL", "FILE",
    ]

    static let cppKeywords: Set<String> = [
        "alignas", "alignof", "and", "and_eq", "asm", "auto", "bitand", "bitor", "bool", "break",
        "case", "catch", "char", "char8_t", "char16_t", "char32_t", "class", "co_await", "co_return",
        "co_yield", "compl", "concept", "const", "consteval", "constexpr", "constinit", "const_cast",
        "continue", "decltype", "default", "delete", "do", "double", "dynamic_cast", "else", "enum",
        "explicit", "export", "extern", "false", "final", "float", "for", "friend", "goto", "if",
        "inline", "int", "long", "mutable", "namespace", "new", "noexcept", "not", "not_eq",
        "nullptr", "operator", "or", "or_eq", "override", "private", "protected", "public",
        "register", "reinterpret_cast", "requires", "return", "short", "signed", "sizeof", "static",
        "static_assert", "static_cast", "struct", "switch", "template", "this", "thread_local",
        "throw", "true", "try", "typedef", "typeid", "typename", "union", "unsigned", "using",
        "virtual", "void", "volatile", "wchar_t", "while", "xor", "xor_eq", "int8_t", "int16_t",
        "int32_t", "int64_t", "uint8_t", "uint16_t", "uint32_t", "uint64_t", "intptr_t", "uintptr_t",
        "size_t", "ssize_t", "ptrdiff_t", "nullptr_t", "max_align_t",
    ]
    /// Encoding-prefix forms that introduce a C++ raw string literal: (L|u|U|u8)?R immediately
    /// followed by `"`.
    private static let rawStringPrefixes: Set<String> = ["R", "LR", "uR", "UR", "u8R"]

    static func highlight(_ source: String, cpp: Bool = false) -> HighlightResult {
        let s = Array(source.utf16)
        let n = s.count
        let keywords = cpp ? cppKeywords : Self.keywords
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
        // End of a logical line: a newline NOT preceded by a backslash continuation.
        func endOfLogicalLine(_ from: Int) -> Int {
            var j = from
            while j < n {
                let c = s[j]
                if c == 10 { return j }
                if c == 92 && j + 1 < n && s[j + 1] == 10 { j += 2; continue }                      // \<NL>
                if c == 92 && j + 2 < n && s[j + 1] == 13 && s[j + 2] == 10 { j += 3; continue }    // \<CRLF>
                j += 1
            }
            return n
        }

        var i = 0
        var prevDot = false
        var atLineStart = true
        var inDirective = false   // inside a `#…` line: the preprocessor is lenient about unterminated
                                  // strings/comments (e.g. `#pragma message("x`), so don't flag them
        while i < n {
            let c = s[i]
            if c == 10 { atLineStart = true; inDirective = false; i += 1; continue }
            if c == 32 || c == 9 || c == 13 { i += 1; continue }

            if c == 35 && atLineStart {                                 // # preprocessor directive
                var j = i + 1
                while j < n && (s[j] == 32 || s[j] == 9) { j += 1 }
                var d = j
                while d < n && isAlpha(s[d]) { d += 1 }
                let name = String(utf16CodeUnits: Array(s[j..<d]), count: d - j)
                if name == "error" || name == "warning" {              // free-text: skip the whole line
                    let end = endOfLogicalLine(i)
                    add(i, end, .comment); i = end; atLineStart = false; continue
                }
                add(i, d, .attribute); i = d; atLineStart = false; inDirective = true; prevDot = false; continue
            }

            if c == 47 && i + 1 < n && s[i + 1] == 47 {                 // // line comment (splice-aware)
                let end = endOfLogicalLine(i)
                add(i, end, .comment); i = end; prevDot = false; continue
            }
            if c == 47 && i + 1 < n && s[i + 1] == 42 {                 // /* block comment */
                let (end, ok) = scanBlock(s, n, i)
                add(i, end, .comment); if !ok && !inDirective { diag(i, "unterminated block comment") }
                i = end; prevDot = false; continue
            }
            // A leading `/* */` comment is whitespace for directive purposes (`/* c */ #define X "x`),
            // so a `#` stays a line-start directive past it — only real code below clears atLineStart.
            atLineStart = false
            if c == 34 {                                               // "string" (escapes incl. \<NL>)
                let (end, ok) = scanString(s, n, i)
                add(i, end, .string); if !ok && !inDirective { diag(i, "unterminated string literal") }
                i = end; prevDot = false; continue
            }
            if c == 39 {                                               // 'char' — bounded; stray ' is harmless
                let (end, isChar) = scanChar(s, n, i)
                if isChar { add(i, end, .string); i = end } else { i += 1 }
                prevDot = false; continue
            }
            if c >= 48 && c <= 57 {                                     // number (with ' digit separators)
                var j = i
                while j < n {
                    let ch = s[j]
                    if isNumberChar(ch) { j += 1 }
                    else if ch == 39 && j > i && j + 1 < n && isHexDigit(s[j - 1]) && isHexDigit(s[j + 1]) { j += 1 }
                    else if (ch == 43 || ch == 45) && j > i && isExponent(s[j - 1]) { j += 1 }
                    else { break }
                }
                add(i, j, .number); i = j; prevDot = false; continue
            }
            if isIdentStart(c) {
                var j = i; while j < n && isIdentCont(s[j]) { j += 1 }
                let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i)
                if cpp, j < n, s[j] == 34, Self.rawStringPrefixes.contains(word) {   // C++ R"delim(...)delim"
                    let (end, ok) = scanRawString(s, n, j)
                    add(i, end, .string)
                    if !ok { diag(i, "unterminated raw string literal") }
                    i = end; prevDot = false; continue
                }
                let kind: TokenKind
                if prevDot { kind = .property }
                else if keywords.contains(word) { kind = .keyword }
                else if isScreamingCase(word) { kind = .constant }
                else if firstIsUpper(word) { kind = .type }
                else { kind = .identifier }
                add(i, j, kind); i = j; prevDot = false; continue
            }
            // `()[]{}` are plain punctuation here — delimiter-balance is unsafe for C (preprocessor).
            prevDot = (c == 46)
            i += 1
        }
        return HighlightResult(tokens: tokens, diagnostics: diags)
    }

    // MARK: scanners

    /// `"…"` string. `\` escapes the next char — including a newline (line continuation), so a string
    /// can legally span lines via `\`+NL; a bare newline ends an unterminated string.
    private static func scanString(_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, terminated: Bool) {
        var i = start + 1
        while i < n {
            let c = s[i]
            if c == 92 {                                            // backslash escape / line continuation
                if i + 2 < n && s[i + 1] == 13 && s[i + 2] == 10 { i += 3 }   // \ + CRLF (don't strand the LF)
                else { i += 2 }
                continue
            }
            if c == 10 { return (i, false) }
            if c == 34 { return (i + 1, true) }
            i += 1
        }
        return (n, false)
    }

    /// `'…'` char literal, BOUNDED: a real char literal is short (`'a'`, `'\n'`, `'\x41'`, `'ab'`).
    /// If no closing `'` is found close by (or before a newline), this isn't a char literal — the
    /// caller treats the `'` as a stray apostrophe (no token, no diagnostic). This is what keeps
    /// apostrophes in identifiers-adjacent text / leftover preprocessor text from false-flagging.
    private static func scanChar(_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, isChar: Bool) {
        var i = start + 1
        var count = 0
        while i < n && count < 12 {
            let c = s[i]
            if c == 10 { return (start + 1, false) }
            if c == 92 { i += 2; count += 1; continue }
            if c == 39 { return (i + 1, true) }
            i += 1; count += 1
        }
        return (start + 1, false)
    }

    /// C++ raw string `R"delim(…)delim"` — `start` is the opening `"`. The body is fully literal
    /// (may hold unbalanced delimiters, lone quotes, `\`, `*/`); it ends only at `)delim"`.
    private static func scanRawString(_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, terminated: Bool) {
        var i = start + 1
        var delim: [UInt16] = []
        while i < n, s[i] != 40, s[i] != 10, s[i] != 92, delim.count <= 16 { delim.append(s[i]); i += 1 }   // d-chars until (
        guard i < n, s[i] == 40 else { return (i, false) }
        i += 1                                                          // past (
        while i < n {
            if s[i] == 41 {                                            // ) — does )delim" follow?
                var k = i + 1, m = 0
                while m < delim.count, k < n, s[k] == delim[m] { k += 1; m += 1 }
                if m == delim.count, k < n, s[k] == 34 { return (k + 1, true) }
            }
            i += 1
        }
        return (n, false)
    }

    private static func scanBlock(_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, terminated: Bool) {
        var i = start + 2
        while i < n {
            if i + 1 < n && s[i] == 42 && s[i + 1] == 47 { return (i + 2, true) }
            i += 1
        }
        return (n, false)
    }

    // MARK: predicates

    private static func isAlpha(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
    private static func isHexDigit(_ c: UInt16) -> Bool {
        (c >= 48 && c <= 57) || (c >= 97 && c <= 102) || (c >= 65 && c <= 70)
    }
    private static func isExponent(_ c: UInt16) -> Bool { c == 101 || c == 69 || c == 112 || c == 80 }  // e E p P
    private static func isIdentStart(_ c: UInt16) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c > 127
    }
    private static func isIdentCont(_ c: UInt16) -> Bool { isIdentStart(c) || (c >= 48 && c <= 57) }
    private static func isNumberChar(_ c: UInt16) -> Bool {
        (c >= 48 && c <= 57) || c == 46 || (c >= 97 && c <= 122) || (c >= 65 && c <= 90)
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
