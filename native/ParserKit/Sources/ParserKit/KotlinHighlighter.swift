import Foundation
import SyntaxCore

/// Pure-Swift Kotlin highlighter + structural checker. Kotlin defeats the flat shared lexer in four
/// ways, each handled here: (1) `${…}`/`$id` string interpolation (brace-aware, recurses into nested
/// strings — like `PythonHighlighter` f-strings); (2) **raw** `"""…"""` strings (no escapes; a run of
/// ≥3 quotes closes, extra leading quotes are content); (3) **nested** `/* … */` block comments;
/// (4) backtick `` `identifiers` `` (raw, no string/bracket semantics inside). Emits the same safe,
/// false-positive-free diagnostic subset as the other backends: delimiter-balance + unterminated
/// strings/chars/block-comments. Validated against tree-sitter-kotlin.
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
            if c == 47 && i + 1 < n && s[i + 1] == 47 {                  // // line comment
                var j = i; while j < n && s[j] != 10 { j += 1 }
                add(i, j, .comment); i = j; prevDot = false; continue
            }
            if c == 47 && i + 1 < n && s[i + 1] == 42 {                  // /* nested block comment */
                let (end, ok) = scanBlockComment(s, n, i)
                add(i, end, .comment)
                if !ok { diag(i, "unterminated block comment") }
                i = end; prevDot = false; continue
            }
            if c == 34 {                                                // " string or """ raw string
                let triple = (i + 2 < n && s[i + 1] == 34 && s[i + 2] == 34)
                let (end, ok) = scanString(s, n, quoteStart: i, triple: triple)
                add(i, end, .string)
                if !ok { diag(i, "unterminated string literal") }
                i = end; prevDot = false; continue
            }
            if c == 96 {                                                // `backtick identifier`
                let (end, ok) = scanBacktick(s, n, i)
                add(i, end, .identifier)
                if !ok { diag(i, "unterminated backtick identifier") }
                i = end; prevDot = false; continue
            }
            if c == 39 {                                                // 'char'
                let (end, ok) = scanChar(s, n, i)
                add(i, end, .string)
                if !ok { diag(i, "unterminated character literal") }
                i = end; prevDot = false; continue
            }
            if c == 64 {                                                // @annotation (with optional use-site target)
                var j = i + 1
                while j < n && (isIdentCont(s[j]) || s[j] == 58 || s[j] == 46) { j += 1 }
                while j > i + 1 && (s[j - 1] == 58 || s[j - 1] == 46) { j -= 1 }
                if j > i + 1 { add(i, j, .attribute); i = j } else { i += 1 }
                prevDot = false; continue
            }
            if c >= 48 && c <= 57 {                                      // number
                var j = i; while j < n && isNumberChar(s[j]) { j += 1 }
                add(i, j, .number); i = j; prevDot = false; continue
            }
            if isIdentStart(c) {                                        // identifier / keyword / type / constant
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

    private static func scanBlockComment(_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, terminated: Bool) {
        var i = start + 2
        var depth = 1
        while i < n {
            if i + 1 < n && s[i] == 47 && s[i + 1] == 42 { depth += 1; i += 2; continue }     // /*
            if i + 1 < n && s[i] == 42 && s[i + 1] == 47 { depth -= 1; i += 2; if depth == 0 { return (i, true) }; continue }   // */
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
