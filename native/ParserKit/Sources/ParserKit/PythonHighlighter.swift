import Foundation
import SyntaxCore

/// Pure-Swift Python highlighter + structural checker. Tokenizes correctly — including PEP-701
/// brace-aware f-strings and triple-quoted strings — and reports a high-confidence, **false-
/// positive-free** subset of syntax errors: unbalanced delimiters, and compound statements missing
/// their `:`. Validated against tree-sitter-python (ConformanceTests) and on real repos.
enum PythonHighlighter {

    static let keywords: Set<String> = [
        "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class",
        "continue", "def", "del", "elif", "else", "except", "finally", "for", "from", "global",
        "if", "import", "in", "is", "lambda", "nonlocal", "not", "or", "pass", "raise", "return",
        "try", "while", "with", "yield",
    ]
    /// Hard keywords that ALWAYS introduce a compound statement requiring `:` at bracket depth 0.
    /// (`match`/`case` are soft keywords — ambiguous with identifiers — and are excluded.)
    static let compound: Set<String> = [
        "def", "class", "if", "elif", "else", "for", "while", "with", "try", "except", "finally",
    ]   // `async` is handled separately (only compound when followed by def/for/with), since legacy
        // code uses `async` as an identifier.

    static func highlight(_ source: String) -> HighlightResult {
        let s = Array(source.utf16)
        let n = s.count
        var tokens: [TokenSpan] = []
        var diags: [Diagnostic] = []
        var brackets: [(open: UInt16, pos: Int)] = []

        // Per-logical-line state (for the missing-colon check).
        var lineFirstWord: String?
        var lineSecondWord: String?
        var lineHasContent = false
        var lineHasColon = false
        var lineStartPos = 0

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
        func endLogicalLine() {
            if lineHasContent, let w = lineFirstWord, !lineHasColon {
                let needsColon: Bool
                if w == "async" { needsColon = lineSecondWord.map { ["def", "for", "with"].contains($0) } ?? false }
                else { needsColon = Self.compound.contains(w) }
                if needsColon { diag(lineStartPos, "compound statement is missing its ':'") }
            }
            lineFirstWord = nil; lineSecondWord = nil; lineHasContent = false; lineHasColon = false
        }
        func startContent(_ pos: Int, word: String?) {
            if !lineHasContent { lineHasContent = true; lineStartPos = pos; lineFirstWord = word }
        }

        var i = 0
        var prevDot = false
        while i < n {
            let c = s[i]
            if c == 10 {                                    // newline → logical-line break at depth 0
                if brackets.isEmpty { endLogicalLine() }
                i += 1; continue
            }
            if c == 32 || c == 9 || c == 13 { i += 1; continue }
            if c == 92 {                                    // backslash: line continuation if before a newline
                var j = i + 1
                while j < n && (s[j] == 32 || s[j] == 9 || s[j] == 13) { j += 1 }
                if j < n && s[j] == 10 { i = j + 1; continue }
                i += 1; continue
            }
            if c == 35 {                                    // # comment
                var j = i; while j < n && s[j] != 10 { j += 1 }
                add(i, j, .comment); i = j; continue
            }
            // String (optional prefix r/b/u/f/t, single or triple quote).
            if c == 34 || c == 39 || isPrefixLetter(c) {
                if let (end, terminated) = scanQuoted(s, n, at: i) {
                    add(i, end, .string)
                    if !terminated { diag(i, "unterminated string literal") }
                    startContent(i, word: nil); i = end; prevDot = false; continue
                }
                // a prefix letter that wasn't a string → it's an identifier; fall through.
            }
            if c >= 48 && c <= 57 {                         // number
                var j = i; while j < n && isNumberChar(s[j]) { j += 1 }
                add(i, j, .number); startContent(i, word: nil); i = j; prevDot = false; continue
            }
            if isIdentStart(c) {                            // identifier / keyword / type / constant
                var j = i; while j < n && isIdentCont(s[j]) { j += 1 }
                let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i)
                let kind: TokenKind
                if prevDot { kind = .property }
                else if Self.keywords.contains(word) { kind = .keyword }
                else if isScreamingCase(word) { kind = .constant }
                else if firstIsUpper(word) { kind = .type }
                else { kind = .identifier }
                add(i, j, kind)
                let wasFirst = !lineHasContent
                startContent(i, word: word)
                if !wasFirst && lineFirstWord != nil && lineSecondWord == nil { lineSecondWord = word }
                i = j; prevDot = false; continue
            }
            if c == 64 {                                    // @decorator
                var j = i + 1
                while j < n && (s[j] == 32 || s[j] == 9) { j += 1 }
                if j < n && isIdentStart(s[j]) {
                    while j < n && (isIdentCont(s[j]) || s[j] == 46) { j += 1 }
                    while j > i + 1 && s[j - 1] == 46 { j -= 1 }
                    add(i, j, .attribute); startContent(i, word: nil); i = j
                } else { i += 1 }
                prevDot = false; continue
            }
            // Punctuation / operators.
            startContent(i, word: nil)
            if c == 40 || c == 91 || c == 123 { brackets.append((c, i)) }
            else if c == 41 || c == 93 || c == 125 {
                let open: UInt16 = c == 41 ? 40 : (c == 93 ? 91 : 123)
                if brackets.last?.open == open { brackets.removeLast() } else { diag(i, "unbalanced delimiter") }
            }
            else if c == 58 && brackets.isEmpty { lineHasColon = true }   // `:` at depth 0
            prevDot = (c == 46)
            i += 1
        }
        endLogicalLine()
        for b in brackets { diag(b.pos, "unclosed delimiter") }
        return HighlightResult(tokens: tokens, diagnostics: diags)
    }

    // MARK: string scanners

    /// Scan any string literal beginning at `pos` (optional r/b/u/f/t prefix + single/triple quote).
    /// Dispatches to the brace-aware f/t scanner or the plain scanner. Returns nil when `pos` is a
    /// prefix letter NOT followed by a quote (i.e. it's actually an identifier). Mutually recursive
    /// with `scanFString` so nested f-strings work to any depth (PEP 701).
    private static func scanQuoted(_ s: [UInt16], _ n: Int, at pos: Int, depth: Int = 0) -> (end: Int, terminated: Bool)? {
        var k = pos, p = 0, interp = false
        while k < n && p < 2 && isPrefixLetter(s[k]) {
            if s[k] == 102 || s[k] == 70 || s[k] == 116 || s[k] == 84 { interp = true }   // f/F or t/T
            k += 1; p += 1
        }
        guard k < n && (s[k] == 34 || s[k] == 39) else { return nil }
        let q = s[k]
        let triple = (k + 2 < n && s[k + 1] == q && s[k + 2] == q)
        return interp ? scanFString(s, n, quoteStart: k, quote: q, triple: triple, depth: depth)
                      : scanString(s, n, quoteStart: k, quote: q, triple: triple)
    }

    /// Cap on nested-interpolation recursion — prevents a stack overflow on pathological input like
    /// `f"{f"{f"{…` repeated thousands of times. Far beyond any real code.
    private static let maxInterpDepth = 48

    /// End of a plain/raw/triple string, and whether it closed properly. `\` never terminates (even
    /// raw strings can't close on `\"`); a `\`+newline is a valid in-string line continuation.
    private static func scanString(_ s: [UInt16], _ n: Int, quoteStart: Int, quote: UInt16, triple: Bool) -> (end: Int, terminated: Bool) {
        var i = quoteStart + (triple ? 3 : 1)
        while i < n {
            let c = s[i]
            if c == 92 { i += 2; continue }
            if triple {
                if c == quote && i + 2 < n && s[i + 1] == quote && s[i + 2] == quote { return (i + 3, true) }
                i += 1
            } else {
                if c == 10 { return (i, false) }         // unterminated single-line
                if c == quote { return (i + 1, true) }
                i += 1
            }
        }
        return (n, false)                                // EOF without a close
    }

    /// End of an f-string — brace-aware (PEP 701): `{…}` interpolations are consumed, including
    /// nested strings of the SAME quote, so the f-string ends at the right quote and inner braces
    /// don't leak into delimiter-balance.
    private static func scanFString(_ s: [UInt16], _ n: Int, quoteStart: Int, quote: UInt16, triple: Bool, depth: Int = 0) -> (end: Int, terminated: Bool) {
        var i = quoteStart + (triple ? 3 : 1)
        func atClose() -> Bool {
            if triple { return s[i] == quote && i + 2 < n && s[i + 1] == quote && s[i + 2] == quote }
            return s[i] == quote
        }
        while i < n {
            let c = s[i]
            if c == 92 {                                    // backslash escape — but `\` never escapes a
                if i + 1 < n && (s[i + 1] == 123 || s[i + 1] == 125) { i += 1 }   // brace; `{{`/`}}` still pair
                else { i += 2 }
                continue
            }
            if !triple && c == 10 { return (i, false) }
            if atClose() { return (triple ? i + 3 : i + 1, true) }
            if c == 123 {                                   // {
                if i + 1 < n && s[i + 1] == 123 { i += 2; continue }     // {{ literal
                i += 1
                var braceDepth = 1                          // brace nesting WITHIN this interpolation
                while i < n && braceDepth > 0 {             // (must NOT shadow the `depth` recursion param)
                    let cc = s[i]
                    if cc == 123 { braceDepth += 1; i += 1 }
                    else if cc == 125 { braceDepth -= 1; i += 1 }
                    else if cc == 34 || cc == 39 || isPrefixLetter(cc) { // nested string — recurse (handles f/t + same-quote)
                        if depth < maxInterpDepth, let r = scanQuoted(s, n, at: i, depth: depth + 1) { i = r.end } else { i += 1 }
                    } else { i += 1 }
                }
                continue
            }
            if c == 125 { if i + 1 < n && s[i + 1] == 125 { i += 2; continue }; i += 1; continue }   // }} or stray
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
        (c >= 48 && c <= 57) || c == 46 || c == 95 || (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c == 43 || c == 45
    }
    private static func isPrefixLetter(_ c: UInt16) -> Bool {   // r R b B u U f F t T
        c == 114 || c == 82 || c == 98 || c == 66 || c == 117 || c == 85
            || c == 102 || c == 70 || c == 116 || c == 84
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
