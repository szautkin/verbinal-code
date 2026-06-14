import Foundation
import SyntaxCore

/// A complete pure-Swift JSON parser: emits highlight tokens (object keys → .property, string
/// values → .string, numbers → .number, true/false/null → .constant, brackets → .punctuation) and
/// structural diagnostics. JSON's grammar is tiny, so this parses it fully by hand with no false
/// positives — it agrees with tree-sitter on validity (proven in ConformanceTests). This is the
/// first pure-Swift CST-grade backend; the engine for JS/TS/Python follows the same seam.
enum JSONParser {

    /// Recursion cap — past this nesting depth the parser skips iteratively rather than recursing, so
    /// pathological input (`{`×10000) can't overflow the stack. Far beyond any real JSON.
    static let maxDepth = 256

    static func highlight(_ source: String) -> HighlightResult {
        let s = Array(source.utf16)
        var parser = Impl(s: s, tokens: Lexer.run(s))
        parser.parseDocument()
        return HighlightResult(tokens: parser.spans, diagnostics: parser.diags)
    }

    // MARK: tokens

    private enum Tok { case lbrace, rbrace, lbracket, rbracket, colon, comma, string, number, lit, invalid, eof }
    private struct Token { let tok: Tok; let range: NSRange; let valid: Bool }

    private enum Lexer {
        static func run(_ s: [UInt16]) -> [Token] {
            let n = s.count
            var out: [Token] = []
            var i = 0
            func single(_ t: Tok, _ at: Int) -> Token { Token(tok: t, range: NSRange(location: at, length: 1), valid: true) }
            while i < n {
                let c = s[i]
                if c == 32 || c == 9 || c == 10 || c == 13 { i += 1; continue }
                let start = i
                switch c {
                case 123: out.append(single(.lbrace, start)); i += 1
                case 125: out.append(single(.rbrace, start)); i += 1
                case 91:  out.append(single(.lbracket, start)); i += 1
                case 93:  out.append(single(.rbracket, start)); i += 1
                case 58:  out.append(single(.colon, start)); i += 1
                case 44:  out.append(single(.comma, start)); i += 1
                case 34:  // string
                    i += 1
                    var terminated = false
                    while i < n {
                        if s[i] == 92 { i += 2; continue }              // escape
                        if s[i] == 34 { i += 1; terminated = true; break }
                        if s[i] == 10 { break }                          // JSON strings can't span lines
                        i += 1
                    }
                    out.append(Token(tok: .string, range: NSRange(location: start, length: min(i, n) - start), valid: terminated))
                case 45, 48...57:  // - or digit
                    while i < n && isNumberByte(s[i]) { i += 1 }
                    out.append(Token(tok: .number, range: NSRange(location: start, length: i - start),
                                     valid: isValidNumber(s, start, i)))
                case 65...90, 97...122, 95:  // identifier-ish → true/false/null else invalid
                    while i < n && (isLetterByte(s[i]) || s[i] == 95) { i += 1 }
                    let word = String(utf16CodeUnits: Array(s[start..<i]), count: i - start)
                    out.append(Token(tok: .lit, range: NSRange(location: start, length: i - start),
                                     valid: word == "true" || word == "false" || word == "null"))
                default:
                    out.append(single(.invalid, start)); i += 1
                }
            }
            out.append(Token(tok: .eof, range: NSRange(location: n, length: 0), valid: true))
            return out
        }

        static func isNumberByte(_ c: UInt16) -> Bool {
            (c >= 48 && c <= 57) || c == 46 || c == 43 || c == 45 || c == 101 || c == 69   // 0-9 . + - e E
        }
        static func isLetterByte(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }

        /// JSON number: -?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?
        static func isValidNumber(_ s: [UInt16], _ lo: Int, _ hi: Int) -> Bool {
            var i = lo
            func digit() -> Bool { i < hi && s[i] >= 48 && s[i] <= 57 }
            if i < hi && s[i] == 45 { i += 1 }                     // optional -
            if !digit() { return false }
            if s[i] == 48 { i += 1 }                               // leading 0 → no more int digits
            else { while digit() { i += 1 } }
            if i < hi && s[i] == 46 { i += 1; if !digit() { return false }; while digit() { i += 1 } }   // .frac
            if i < hi && (s[i] == 101 || s[i] == 69) {             // exp
                i += 1
                if i < hi && (s[i] == 43 || s[i] == 45) { i += 1 }
                if !digit() { return false }
                while digit() { i += 1 }
            }
            return i == hi
        }
    }

    // MARK: recursive-descent parse (always advances → terminates)

    private struct Impl {
        let s: [UInt16]
        let tokens: [Token]
        var idx = 0
        var spans: [TokenSpan] = []
        var diags: [Diagnostic] = []

        var cur: Token { tokens[idx] }
        mutating func advance() { if idx < tokens.count - 1 { idx += 1 } }
        mutating func emit(_ r: NSRange, _ k: TokenKind) { spans.append(TokenSpan(range: r, kind: k)) }
        mutating func error(_ msg: String) {
            guard diags.count < 50 else { return }
            // Widen a zero-width (EOF) span to 1 char for a visible squiggle, then clamp into bounds.
            let n = s.count
            let loc = min(cur.range.length > 0 ? cur.range.location : max(0, cur.range.location - 1), n)
            let length = min(cur.range.length > 0 ? cur.range.length : 1, max(0, n - loc))
            diags.append(Diagnostic(range: NSRange(location: loc, length: length),
                                    line: lineOf(cur.range.location), message: msg, severity: .error))
        }

        /// Iteratively consume a balanced `{…}`/`[…]` (cur is the opener) without recursing — used
        /// once nesting passes `maxDepth`, so the stack stays bounded on pathological input.
        mutating func skipNested() {
            error("structure nested too deeply")
            var depth = 0
            while cur.tok != .eof {
                switch cur.tok {
                case .lbrace, .lbracket: depth += 1; emit(cur.range, .punctuation)
                case .rbrace, .rbracket: depth -= 1; emit(cur.range, .punctuation)
                case .string:            emit(cur.range, .string)
                case .number:            emit(cur.range, .number)
                case .lit:               emit(cur.range, .constant)
                case .colon, .comma:     emit(cur.range, .punctuation)
                default:                 break
                }
                advance()
                if depth == 0 { return }
            }
        }
        func lineOf(_ off: Int) -> Int {
            var line = 1, i = 0
            while i < off && i < s.count { if s[i] == 10 { line += 1 }; i += 1 }
            return line
        }

        mutating func parseDocument() {
            if cur.tok == .eof { error("empty document"); return }
            parseValue(0)
            if cur.tok != .eof { error("unexpected content after the top-level value") }
        }

        mutating func parseValue(_ depth: Int) {
            switch cur.tok {
            case .lbrace:   if depth >= JSONParser.maxDepth { skipNested() } else { parseObject(depth + 1) }
            case .lbracket: if depth >= JSONParser.maxDepth { skipNested() } else { parseArray(depth + 1) }
            case .string:   if !cur.valid { error("unterminated string") }; emit(cur.range, .string); advance()
            case .number:   if !cur.valid { error("invalid number") }; emit(cur.range, .number); advance()
            case .lit:      if cur.valid { emit(cur.range, .constant) } else { error("expected true, false, or null") }; advance()
            default:        error("expected a value"); advance()   // consume the offending token → progress
            }
        }

        mutating func parseObject(_ depth: Int) {
            emit(cur.range, .punctuation); advance()                  // {
            if cur.tok == .rbrace { emit(cur.range, .punctuation); advance(); return }
            while true {
                if cur.tok == .string {
                    if !cur.valid { error("unterminated string") }
                    emit(cur.range, .property); advance()
                } else { error("expected a string key"); }
                if cur.tok == .colon { emit(cur.range, .punctuation); advance() } else { error("expected ':'") }
                parseValue(depth)
                if cur.tok == .comma {
                    emit(cur.range, .punctuation); advance()
                    if cur.tok == .rbrace { error("trailing comma"); emit(cur.range, .punctuation); advance(); return }
                    continue
                }
                if cur.tok == .rbrace { emit(cur.range, .punctuation); advance(); return }
                if cur.tok == .eof { error("missing closing '}'"); return }
                error("expected ',' or '}'"); advance()               // progress
            }
        }

        mutating func parseArray(_ depth: Int) {
            emit(cur.range, .punctuation); advance()                  // [
            if cur.tok == .rbracket { emit(cur.range, .punctuation); advance(); return }
            while true {
                parseValue(depth)
                if cur.tok == .comma {
                    emit(cur.range, .punctuation); advance()
                    if cur.tok == .rbracket { error("trailing comma"); emit(cur.range, .punctuation); advance(); return }
                    continue
                }
                if cur.tok == .rbracket { emit(cur.range, .punctuation); advance(); return }
                if cur.tok == .eof { error("missing closing ']'"); return }
                error("expected ',' or ']'"); advance()               // progress
            }
        }
    }
}
