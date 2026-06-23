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
///
/// The scan skeleton (whitespace / `#` directive with `inDirective` diag-suppression / splice-aware
/// comments / digit-separator numbers / identifier) is the shared `LexCore.run`; the `#` directive
/// matcher, the C++ raw-string prefix, and the splice-aware string / bounded char scanners below are
/// C-specific. Validated against tree-sitter-c.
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
        LexCore.run(source, profile: cpp ? cppProfile : cProfile)
    }

    private static let cProfile = makeProfile(cpp: false)
    private static let cppProfile = makeProfile(cpp: true)

    /// Build the driver profile for C (`cpp: false`) or C++ (`cpp: true`). `cpp` selects the keyword
    /// set and enables the raw-string identifier prefix; everything else is identical.
    private static func makeProfile(cpp: Bool) -> LexCore.LanguageProfile {
        let keywords = cpp ? cppKeywords : Self.keywords
        return LexCore.LanguageProfile(
            keywords: keywords,
            nestedBlockComments: false,
            balanceBrackets: false,                 // C emits NO bracket diags (preprocessor)
            lineCommentSpliceAware: true,           // `\`<NL> continues a `//`
            numberUnderscore: false,                // C uses `'` digit separators, not `_`
            cDigitSeparators: true,
            directives: true,
            directiveMatcher: cDirective,
            preLiteralMatchers: [],
            stringQuote: 34,
            stringScanner: { s, n, i in let r = scanString(s, n, i); return (r.end, r.terminated) },
            // Bounded char: a stray `'` is no token and NO diag (emit=isChar, wantDiag always false).
            charScanner: { s, n, i in let r = scanChar(s, n, i); return (r.end, r.isChar, false) },
            charDiagMessage: "",                    // unused (C never emits a char diag)
            identPrefixMatcher: cpp ? cppRawStringPrefix : nil,
            lifetimeMatcher: nil,
            clearLineStartBeforeComments: false,    // C keeps atLineStart across leading comments
            directiveSetsLineStartFalseAfterComments: true)
    }

    // MARK: custom matchers

    /// `# preprocessor directive`. `#error`/`#warning` is free-text → the whole logical line is
    /// `.comment` (no diag-suppressing state). Any other directive emits `#name` as `.attribute` and
    /// enters the `inDirective` state so the driver suppresses unterminated string/comment diags on
    /// the rest of the line (`#pragma message("x`). Replicates the original `#` branch exactly.
    private static let cDirective: LexCore.DirectiveMatcher = { s, n, i, sink in
        guard s[i] == 35 else { return nil }
        var j = i + 1
        while j < n && (s[j] == 32 || s[j] == 9) { j += 1 }
        var d = j
        while d < n && isAlpha(s[d]) { d += 1 }
        let name = String(utf16CodeUnits: Array(s[j..<d]), count: d - j)
        if name == "error" || name == "warning" {              // free-text: skip the whole line
            let end = LexCore.endOfLogicalLine(s, n, i)
            sink.add(i, end, .comment)
            return LexCore.DirectiveResult(newIndex: end, entersDirective: false)
        }
        sink.add(i, d, .attribute)
        return LexCore.DirectiveResult(newIndex: d, entersDirective: true)
    }

    /// At an identifier word (C++ only): `(L|u|U|u8)?R` immediately followed by `"` is a raw string
    /// `R"delim(…)delim"`. Declines (nil) otherwise so the driver classifies the bare word.
    /// Replicates the original cpp raw-string check in the identifier branch.
    private static let cppRawStringPrefix: LexCore.LexMatcher = { s, n, i, sink in
        var j = i; while j < n && isIdentCont(s[j]) { j += 1 }
        let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i)
        if j < n, s[j] == 34, Self.rawStringPrefixes.contains(word) {   // C++ R"delim(...)delim"
            let (end, ok) = scanRawString(s, n, j)
            sink.add(i, end, .string)
            if !ok { sink.diag(i, "unterminated raw string literal") }
            return end
        }
        return nil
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

    // MARK: predicates

    private static func isAlpha(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
    // Lexer char predicates live in SyntaxCore.LexChars (single source of truth). C number literals do
    // NOT use `_` digit separators (the profile sets `numberUnderscore:false` / `cDigitSeparators:true`).
    private static func isIdentCont(_ c: UInt16) -> Bool { LexChars.isIdentCont(c) }
}
