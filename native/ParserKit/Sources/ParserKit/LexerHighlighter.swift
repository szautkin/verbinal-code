import Foundation
import SyntaxCore

/// A pure-Swift, lexer-only highlighter for languages without a full parser yet (JS/TS/Python).
/// It produces token colors — keywords, strings, comments, numbers, identifiers/types — but no
/// diagnostics (a tokenizer can't reliably detect syntax errors; that arrives with the engine).
///
/// Scans the source in UTF-16 units so it emits `NSRange`s directly (no byte↔UTF-16 conversion).
struct LexerHighlighter {

    struct Grammar {
        let keywords: Set<String>
        let lineComment: String
        let blockComment: (open: String, close: String)?
        let tripleQuotes: Bool        // triple-quoted strings (Python """/''' ; Java text blocks """)
        let regexLiterals: Bool       // JS/TS `/regex/` scanning (an expression-position `/`)
        let backtickStrings: Bool     // backtick-delimited strings (JS template literals; Go raw strings)
        let rawBacktick: Bool         // backtick strings are RAW — Go: `\` is literal, multiline, close on next `\``
        let diagnostics: Bool         // emit delimiter-balance + unterminated diagnostics. ON only for
                                      // Java/Go (proven FP-free). OFF for JS/TS — JSX text apostrophes,
                                      // JSX bracket/arrow balance, and template-literal interpolation
                                      // make a flat-lexer diagnostic false-positive-prone (a real-repo
                                      // sweep over JSX/webpack/prisma flushed out dozens of FPs); JS/TS
                                      // diagnostics need a real parser, so they're highlighting-only.
        let stringPrefixes: Bool      // Python string-literal prefixes (f"…", rb'…') — Python only

        static let javascript = Grammar(
            keywords: [
                "abstract", "any", "as", "asserts", "async", "await", "boolean", "break", "case",
                "catch", "class", "const", "continue", "debugger", "declare", "default", "delete",
                "do", "else", "enum", "export", "extends", "false", "finally", "for", "from",
                "function", "get", "if", "implements", "import", "in", "infer", "instanceof",
                "interface", "is", "keyof", "let", "namespace", "never", "new", "null", "number",
                "object", "of", "override", "private", "protected", "public", "readonly", "return",
                "satisfies", "set", "static", "string", "super", "switch", "symbol", "this", "throw",
                "true", "try", "type", "typeof", "undefined", "unique", "unknown", "var", "void",
                "while", "with", "yield",
            ],
            lineComment: "//", blockComment: ("/*", "*/"), tripleQuotes: false,
            regexLiterals: true, backtickStrings: true, rawBacktick: false,
            diagnostics: false, stringPrefixes: false)   // JS/TS: highlighting-only (see `diagnostics`)

        static let python = Grammar(
            keywords: [
                "False", "None", "True", "and", "as", "assert", "async", "await", "break", "case",
                "class", "continue", "def", "del", "elif", "else", "except", "finally", "for",
                "from", "global", "if", "import", "in", "is", "lambda", "match", "nonlocal", "not",
                "or", "pass", "raise", "return", "try", "while", "with", "yield",
            ],
            lineComment: "#", blockComment: nil, tripleQuotes: true,
            regexLiterals: false, backtickStrings: false, rawBacktick: false,
            diagnostics: false, stringPrefixes: true)

        static let java = Grammar(
            keywords: [
                "abstract", "assert", "boolean", "break", "byte", "case", "catch", "char", "class",
                "const", "continue", "default", "do", "double", "else", "enum", "exports", "extends",
                "final", "finally", "float", "for", "goto", "if", "implements", "import", "instanceof",
                "int", "interface", "long", "module", "native", "new", "non-sealed", "open", "opens",
                "package", "permits", "private", "protected", "provides", "public", "record",
                "requires", "return", "sealed", "short", "static", "strictfp", "super", "switch",
                "synchronized", "this", "throw", "throws", "to", "transient", "transitive", "try",
                "uses", "var", "void", "volatile", "while", "with", "yield", "true", "false", "null",
            ],
            lineComment: "//", blockComment: ("/*", "*/"), tripleQuotes: true,
            regexLiterals: false, backtickStrings: false, rawBacktick: false,
            diagnostics: true, stringPrefixes: false)

        static let go = Grammar(
            keywords: [
                "break", "case", "chan", "const", "continue", "default", "defer", "else",
                "fallthrough", "for", "func", "go", "goto", "if", "import", "interface", "map",
                "package", "range", "return", "select", "struct", "switch", "type", "var", "nil",
                "true", "false", "iota", "bool", "byte", "rune", "string", "error", "int", "int8",
                "int16", "int32", "int64", "uint", "uint8", "uint16", "uint32", "uint64", "uintptr",
                "float32", "float64", "complex64", "complex128", "any", "comparable", "append",
                "cap", "clear", "close", "complex", "copy", "delete", "imag", "len", "make", "max",
                "min", "new", "panic", "print", "println", "real", "recover",
            ],
            lineComment: "//", blockComment: ("/*", "*/"), tripleQuotes: false,
            regexLiterals: false, backtickStrings: true, rawBacktick: true,
            diagnostics: true, stringPrefixes: false)
    }

    let grammar: Grammar

    func highlight(_ source: String) -> HighlightResult {
        let s = Array(source.utf16)
        let n = s.count
        var tokens: [TokenSpan] = []
        tokens.reserveCapacity(n / 6)
        // Delimiter-balance diagnostics: brackets are tracked only in real code (strings/comments/
        // regex/templates are consumed by their scanners), so an imbalance is a genuine error with
        // no false positives — a safe subset of full parsing.
        var diags: [Diagnostic] = []
        var brackets: [(open: UInt16, pos: Int)] = []

        let lc = Array(grammar.lineComment.utf16)
        let bcOpen = grammar.blockComment.map { Array($0.open.utf16) }
        let bcClose = grammar.blockComment.map { Array($0.close.utf16) }

        func matches(_ pat: [UInt16], at idx: Int) -> Bool {
            guard idx + pat.count <= n else { return false }
            for k in 0..<pat.count where s[idx + k] != pat[k] { return false }
            return true
        }
        func add(_ start: Int, _ end: Int, _ kind: TokenKind) {
            if end > start { tokens.append(TokenSpan(range: NSRange(location: start, length: end - start), kind: kind)) }
        }

        var i = 0
        var prevDot = false   // member-access lookbehind: an identifier after `.` is a property
        var regexOK = true    // JS/TS: is a `/` here the start of a regex literal (vs. division)?
        while i < n {
            let c = s[i]
            if c == 32 || c == 9 || c == 10 || c == 13 { i += 1; continue }   // whitespace (keeps state)

            if !lc.isEmpty, matches(lc, at: i) {                              // line comment (state unchanged)
                var j = i
                while j < n && s[j] != 10 { j += 1 }
                add(i, j, .comment); i = j; prevDot = false; continue
            }
            if let open = bcOpen, let close = bcClose, matches(open, at: i) { // block comment (state unchanged)
                var j = i + open.count
                while j < n && !matches(close, at: j) { j += 1 }
                let terminated = j < n
                let end = terminated ? j + close.count : n
                add(i, end, .comment)
                if grammar.diagnostics && !terminated && diags.count < 50 { diags.append(diagAt(i, s, "unterminated block comment")) }
                i = end; prevDot = false; continue
            }
            if grammar.regexLiterals, c == 47, regexOK,                      // JS/TS regex literal
               let end = scanRegexEnd(s, n, start: i) {
                add(i, end, .string); i = end; prevDot = false; regexOK = false; continue
            }
            if c == 64 {                                                     // @decorator / @attribute
                var j = i + 1
                while j < n && (s[j] == 32 || s[j] == 9) { j += 1 }          // optional ws after @
                if j < n && isIdentStart(s[j]) {
                    while j < n && (isIdentCont(s[j]) || s[j] == 46) { j += 1 }   // dotted chain
                    while j > i + 1 && s[j - 1] == 46 { j -= 1 }             // trim trailing dot
                    add(i, j, .attribute); i = j
                } else { i += 1 }
                prevDot = false; regexOK = false; continue
            }
            // Python string prefix (f"…", rb'…', etc.): keep the prefix inside the string token.
            if grammar.stringPrefixes, isPrefixLetter(c) {
                var k = i, p = 0
                while k < n && p < 2 && isPrefixLetter(s[k]) { k += 1; p += 1 }
                if k < n && (s[k] == 34 || s[k] == 39) {
                    let (end, _) = scanStringEnd(s, n, start: k, quote: s[k])
                    add(i, end, .string); i = end; prevDot = false; regexOK = false; continue
                }
            }
            if c == 34 || c == 39 || (grammar.backtickStrings && c == 96) {   // " ' `
                let (end, terminated) = scanStringEnd(s, n, start: i, quote: c)
                add(i, end, .string)
                if grammar.diagnostics && !terminated && diags.count < 50 {
                    diags.append(diagAt(i, s, "unterminated string literal"))
                }
                i = end; prevDot = false; regexOK = false; continue
            }
            if c >= 48 && c <= 57 {                                           // number
                var j = i
                while j < n && isNumberChar(s[j]) { j += 1 }
                add(i, j, .number); i = j; prevDot = false; regexOK = false; continue
            }
            if isIdentStart(c) {
                var j = i
                while j < n && isIdentCont(s[j]) { j += 1 }
                let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i)
                let kind: TokenKind
                kind = LexChars.classifyWord(word, prevDot: prevDot, keywords: grammar.keywords)
                add(i, j, kind); i = j; prevDot = false
                regexOK = Self.regexAllowingKeywords.contains(word)          // a regex may follow `return`, `typeof`, …
                continue
            }
            // Delimiter-balance (JS/TS, Java). Safe because strings/comments/regex/templates are
            // consumed by their scanners, so a stray bracket here is genuine code. (Python's lexer
            // is excluded — handled instead by the dedicated PythonHighlighter.)
            if grammar.diagnostics {
                if c == 40 || c == 91 || c == 123 {                  // ( [ {
                    brackets.append((c, i))
                } else if c == 41 || c == 93 || c == 125 {           // ) ] }
                    let open: UInt16 = c == 41 ? 40 : (c == 93 ? 91 : 123)
                    if brackets.last?.open == open { brackets.removeLast() }
                    else if diags.count < 50 { diags.append(bracketDiag(c, i, s, closing: true)) }
                }
            }
            prevDot = (c == 46)                  // `.` → next identifier is a member
            regexOK = !(c == 41 || c == 93)      // a regex can't follow `)` or `]` (those end a value)
            i += 1
        }
        for b in brackets where diags.count < 50 { diags.append(bracketDiag(b.open, b.pos, s, closing: false)) }
        return HighlightResult(tokens: tokens, diagnostics: diags)
    }

    /// Index just past the end of a string literal beginning at `start`, and whether it was properly
    /// terminated (a closing quote/backtick — not a newline or EOF). Pure (no token mutation) so it
    /// can't overlap the caller's access to the token array.
    private func scanStringEnd(_ s: [UInt16], _ n: Int, start: Int, quote: UInt16) -> (end: Int, terminated: Bool) {
        // Triple-quoted string / Java text block. Honor `\` escapes so an escaped `\"` (or `\"""`)
        // doesn't count toward the closing `"""`.
        if grammar.tripleQuotes, (quote == 34 || quote == 39), start + 2 < n,
           s[start + 1] == quote, s[start + 2] == quote {
            var j = start + 3
            while j < n {
                if s[j] == 92 { j += 2; continue }                                              // escape
                if j + 2 < n && s[j] == quote && s[j + 1] == quote && s[j + 2] == quote { return (j + 3, true) }
                j += 1
            }
            return (n, false)
        }
        // Go raw string: backtick-delimited, no escape processing, multiline; closes on the next `.
        if quote == 96 && grammar.rawBacktick {
            var j = start + 1
            while j < n { if s[j] == 96 { return (j + 1, true) }; j += 1 }
            return (n, false)
        }
        // JS/TS template literal: `${…}` is CODE that can itself contain nested `…` templates, so a
        // flat "close on the next backtick" mis-terminated at the inner backtick.
        if quote == 96 {
            var j = start + 1
            while j < n {
                let ch = s[j]
                if ch == 92 { j += 2; continue }                              // escape
                if ch == 96 { return (j + 1, true) }                          // closed
                if ch == 36 && j + 1 < n && s[j + 1] == 123 {                 // ${ … } substitution
                    j = Self.scanTemplateSubst(s, n, j + 2, depth: 0); continue
                }
                j += 1
            }
            return (min(j, n), false)
        }
        var j = start + 1
        while j < n {
            let ch = s[j]
            if ch == 92 { j += 2; continue }                  // escape (also line continuation `\`+NL)
            if ch == quote { return (j + 1, true) }           // closed
            if ch == 10 && quote != 96 { return (j, false) }  // unterminated single-line string
            j += 1
        }
        return (min(j, n), false)                             // EOF without a close
    }

    /// Consume a template `${…}` substitution starting just after `${`, returning the index past its
    /// closing `}`. Brace-aware, recursing into nested strings/templates (depth-capped at 16 so a
    /// pathological input can't blow the stack — a hostile-input soundness guard).
    static func scanTemplateSubst(_ s: [UInt16], _ n: Int, _ start: Int, depth: Int) -> Int {
        guard depth < 16 else { var j = start; while j < n && s[j] != 125 { j += 1 }; return min(j + 1, n) }
        var j = start, braces = 1
        while j < n {
            let ch = s[j]
            if ch == 123 { braces += 1; j += 1; continue }
            if ch == 125 { braces -= 1; j += 1; if braces == 0 { return j }; continue }
            if ch == 96 {                                                     // nested template
                j += 1
                while j < n {
                    if s[j] == 92 { j += 2; continue }
                    if s[j] == 96 { j += 1; break }
                    if s[j] == 36 && j + 1 < n && s[j + 1] == 123 { j = scanTemplateSubst(s, n, j + 2, depth: depth + 1); continue }
                    j += 1
                }
                continue
            }
            if ch == 34 || ch == 39 {                                        // nested quote
                let q = ch; j += 1
                while j < n { if s[j] == 92 { j += 2; continue }; if s[j] == q || s[j] == 10 { j += 1; break }; j += 1 }
                continue
            }
            j += 1
        }
        return min(j, n)
    }

    private func diagAt(_ pos: Int, _ s: [UInt16], _ message: String) -> Diagnostic {
        var line = 1, k = 0
        while k < pos && k < s.count { if s[k] == 10 { line += 1 }; k += 1 }
        return Diagnostic(range: NSRange(location: min(pos, max(0, s.count - 1)), length: 1), line: line,
                          message: message, severity: .error)
    }

    private func bracketDiag(_ ch: UInt16, _ pos: Int, _ s: [UInt16], closing: Bool) -> Diagnostic {
        let c = Character(UnicodeScalar(ch) ?? " ")
        return diagAt(pos, s, closing ? "unbalanced '\(c)'" : "unclosed '\(c)'")
    }

    /// JS/TS keywords after which a `/` begins a regex literal (an expression position).
    static let regexAllowingKeywords: Set<String> = [
        "return", "typeof", "instanceof", "in", "of", "new", "delete", "void", "do", "else",
        "yield", "await", "case", "throw",
    ]

    /// Index just past a JS/TS regex literal `/…/flags`, or nil if `/` doesn't start one (newline
    /// before the close, or unterminated). Honors `\` escapes and `[…]` classes (which may hold `/`).
    private func scanRegexEnd(_ s: [UInt16], _ n: Int, start: Int) -> Int? {
        var j = start + 1
        guard j < n else { return nil }
        var inClass = false
        while j < n {
            let ch = s[j]
            if ch == 10 { return nil }                       // newline → not a regex
            if ch == 92 { j += 2; continue }                 // escape
            if ch == 91 { inClass = true }                   // [
            else if ch == 93 { inClass = false }             // ]
            else if ch == 47 && !inClass {                   // closing /
                j += 1
                while j < n && isIdentCont(s[j]) { j += 1 }  // flags
                return j
            }
            j += 1
        }
        return nil   // unterminated → treat the `/` as division
    }

    // Lexer char predicates: SyntaxCore.LexChars. This (JS/TS/Java/Go) backend additionally allows `$` in
    // identifiers, so isIdentStart OR's it in and isIdentCont builds on the local (dollar-aware) start.
    private func isIdentStart(_ c: UInt16) -> Bool { LexChars.isIdentStart(c) || c == 36 }
    private func isIdentCont(_ c: UInt16) -> Bool { isIdentStart(c) || (c >= 48 && c <= 57) }
    private func isNumberChar(_ c: UInt16) -> Bool { LexChars.isNumberChar(c) }
    // Python string-literal prefix letters: r R b B u U f F.
    private func isPrefixLetter(_ c: UInt16) -> Bool {
        c == 114 || c == 82 || c == 98 || c == 66 || c == 117 || c == 85 || c == 102 || c == 70
    }
}
