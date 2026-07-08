import Foundation
import SyntaxCore

// Highlighting-only backends for PHP and Ruby. No diagnostics — both have heredocs and (Ruby)
// percent-literals/regex that make a flat delimiter-balance check false-positive-prone, so they're
// highlighting-only (FP-free by construction). Correctness is token classification (unit tests) +
// the Bench no-OOB scan on real repos.

// Lexer char predicates + casing heuristics live in SyntaxCore.LexChars (single source of truth).
// scIsIdentStart/Cont match LexChars exactly; scIsDigit (plain ASCII digit) has no LexChars analogue.
private func scIsIdentStart(_ c: UInt16) -> Bool { LexChars.isIdentStart(c) }
private func scIsIdentCont(_ c: UInt16) -> Bool { LexChars.isIdentCont(c) }
private func scIsDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }

/// PHP — `<?php … ?>` islands (text outside is plain), `//`/`#`/`/* */` comments, `"…"`/`'…'` and
/// heredoc/nowdoc strings, `$variables`, keywords.
enum PhpHighlighter {
    static let keywords: Set<String> = [
        "abstract", "and", "array", "as", "break", "callable", "case", "catch", "class", "clone",
        "const", "continue", "declare", "default", "do", "echo", "else", "elseif", "empty",
        "enddeclare", "endfor", "endforeach", "endif", "endswitch", "endwhile", "enum", "extends",
        "final", "finally", "fn", "for", "foreach", "function", "global", "goto", "if", "implements",
        "include", "include_once", "instanceof", "insteadof", "interface", "isset", "list", "match",
        "namespace", "new", "or", "print", "private", "protected", "public", "readonly", "require",
        "require_once", "return", "static", "switch", "throw", "trait", "try", "unset", "use", "var",
        "while", "xor", "yield", "true", "false", "null", "self", "parent", "void", "int", "float",
        "bool", "string", "object", "mixed", "never", "iterable",
    ]
    static func highlight(_ source: String) -> HighlightResult {
        let s = Array(source.utf16); let n = s.count
        var tokens: [TokenSpan] = []
        func add(_ a: Int, _ b: Int, _ k: TokenKind) { TokenSink.add(&tokens, a, b, k) }
        var i = 0, inPhp = false, prevDot = false
        while i < n {
            if !inPhp {
                if s[i] == 60 && i + 1 < n && s[i + 1] == 63 {                            // <?  (php / =)
                    var j = i + 2; while j < n && scIsIdentCont(s[j]) { j += 1 }; if j < n && s[j] == 61 { j += 1 }
                    add(i, j, .keyword); i = j; inPhp = true; continue
                }
                i += 1; continue                                                          // inline HTML/text
            }
            let c = s[i]
            if c == 63 && i + 1 < n && s[i + 1] == 62 { add(i, i + 2, .keyword); i += 2; inPhp = false; continue }   // ?>
            if c == 32 || c == 9 || c == 10 || c == 13 { i += 1; continue }
            if c == 47 && i + 1 < n && s[i + 1] == 47 { var j = i; while j < n && s[j] != 10 { j += 1 }; add(i, j, .comment); i = j; prevDot = false; continue }
            if c == 35 { var j = i; while j < n && s[j] != 10 { j += 1 }; add(i, j, .comment); i = j; prevDot = false; continue }   // #
            if c == 47 && i + 1 < n && s[i + 1] == 42 { var j = i + 2; while j + 1 < n && !(s[j] == 42 && s[j + 1] == 47) { j += 1 }; add(i, min(j + 2, n), .comment); i = min(j + 2, n); prevDot = false; continue }
            if c == 60 && i + 2 < n && s[i + 1] == 60 && s[i + 2] == 60 {                  // heredoc/nowdoc <<<TAG
                let end = scanHeredoc(s, n, i); add(i, end, .string); i = end; prevDot = false; continue
            }
            if c == 34 || c == 39 || c == 96 {
                let q = c; var j = i + 1
                while j < n { if s[j] == 92 && q != 39 { j += 2; continue }; if s[j] == q { j += 1; break }; if s[j] == 10 && q != 96 { break }; j += 1 }
                add(i, min(j, n), .string); i = min(j, n); prevDot = false; continue
            }
            if c == 36 { var j = i + 1; while j < n && scIsIdentCont(s[j]) { j += 1 }; add(i, max(j, i + 1), .property); i = max(j, i + 1); prevDot = false; continue }   // $var
            if scIsDigit(c) { var j = i + 1; while j < n && (scIsIdentCont(s[j]) || s[j] == 46) { j += 1 }; add(i, j, .number); i = j; prevDot = false; continue }
            if scIsIdentStart(c) {
                var j = i; while j < n && scIsIdentCont(s[j]) { j += 1 }
                let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i)
                let kind: TokenKind = prevDot ? .property : (Self.keywords.contains(word.lowercased()) ? .keyword : (LexChars.isScreamingCase(word) ? .constant : (LexChars.firstIsUpper(word) ? .type : .identifier)))
                add(i, j, kind); i = j; prevDot = false; continue
            }
            prevDot = (c == 45 && i + 1 < n && s[i + 1] == 62)   // -> member access
            i += 1
        }
        return HighlightResult(tokens: tokens, diagnostics: [])
    }
}

/// Ruby — `#` + `=begin/=end` comments, `"…"`/`'…'`/`` `…` `` and `%w/%q/…` strings, heredocs,
/// `:symbols`, `@ivar`/`@@cvar`/`$gvar`, keywords.
enum RubyHighlighter {
    static let keywords: Set<String> = [
        "def", "end", "class", "module", "if", "elsif", "else", "unless", "while", "until", "for",
        "in", "do", "begin", "rescue", "ensure", "retry", "case", "when", "then", "yield", "return",
        "break", "next", "redo", "super", "self", "nil", "true", "false", "and", "or", "not",
        "require", "require_relative", "include", "extend", "attr_accessor", "attr_reader",
        "attr_writer", "raise", "lambda", "proc", "new", "puts", "print", "p", "loop", "defined?",
        "private", "public", "protected", "__method__",
    ]
    static func highlight(_ source: String) -> HighlightResult {
        let s = Array(source.utf16); let n = s.count
        var tokens: [TokenSpan] = []
        func add(_ a: Int, _ b: Int, _ k: TokenKind) { TokenSink.add(&tokens, a, b, k) }
        var i = 0, prevDot = false, atLineStart = true
        while i < n {
            let c = s[i]
            if c == 10 { atLineStart = true; i += 1; continue }
            if c == 32 || c == 9 || c == 13 { i += 1; continue }
            if c == 61 && atLineStart && matchWord(s, n, i, "=begin") {                    // =begin … =end
                var j = i, found = false
                while j < n {
                    if s[j] == 10 && matchWord(s, n, j + 1, "=end") {
                        var k = j + 1; while k < n && s[k] != 10 { k += 1 }
                        add(i, k, .comment); i = k; found = true; break
                    }
                    j += 1
                }
                if !found { add(i, n, .comment); i = n }
                atLineStart = false; continue
            }
            atLineStart = false
            if c == 35 { var j = i; while j < n && s[j] != 10 { j += 1 }; add(i, j, .comment); i = j; continue }
            if c == 34 || c == 39 || c == 96 {
                let q = c; var j = i + 1
                while j < n { if s[j] == 92 && q != 39 { j += 2; continue }; if s[j] == q { j += 1; break }; j += 1 }
                add(i, min(j, n), .string); i = min(j, n); prevDot = false; continue
            }
            if c == 37, i + 1 < n, isPercentLiteral(s[i + 1]), !percentFollowsValue(s, i) {   // %w[…] %q(…) — `x%w` after a value is MODULO
                let end = scanPercentLiteral(s, n, i)
                if end > i + 1 { add(i, end, .string); i = end; prevDot = false; continue }
            }
            if c == 58, i + 1 < n, scIsIdentStart(s[i + 1]) {                              // :symbol
                var j = i + 1; while j < n && scIsIdentCont(s[j]) { j += 1 }; if j < n && (s[j] == 63 || s[j] == 33) { j += 1 }
                add(i, j, .constant); i = j; prevDot = false; continue
            }
            if c == 64 || c == 36 {                                                       // @ivar @@cvar $global
                var j = i + 1; while j < n && (s[j] == 64 || s[j] == 36) { j += 1 }; while j < n && scIsIdentCont(s[j]) { j += 1 }
                add(i, max(j, i + 1), .property); i = max(j, i + 1); prevDot = false; continue
            }
            if scIsDigit(c) { var j = i + 1; while j < n && (scIsIdentCont(s[j]) || s[j] == 46) { j += 1 }; add(i, j, .number); i = j; prevDot = false; continue }
            if scIsIdentStart(c) {
                var j = i; while j < n && scIsIdentCont(s[j]) { j += 1 }; if j < n && (s[j] == 63 || s[j] == 33) { j += 1 }
                let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i)
                let kind: TokenKind = LexChars.classifyWord(word, prevDot: prevDot, keywords: Self.keywords)
                add(i, j, kind); i = j; prevDot = false; continue
            }
            prevDot = (c == 46)
            i += 1
        }
        return HighlightResult(tokens: tokens, diagnostics: [])
    }

    /// `%` is MODULO (not a %-literal) when the previous non-space char closes a value —
    /// identifier/digit or a closing bracket — so `x%w`, `count%2`, `arr[i]%n` stay operators.
    private static func percentFollowsValue(_ s: [UInt16], _ at: Int) -> Bool {
        var j = at - 1
        while j >= 0, s[j] == 32 || s[j] == 9 { j -= 1 }
        guard j >= 0 else { return false }
        let p = s[j]
        return scIsIdentCont(p) || p == 41 || p == 93 || p == 125   // ident/digit, ) ] }
    }

    private static func isPercentLiteral(_ c: UInt16) -> Bool {
        let l: Set<UInt16> = [119, 87, 105, 73, 113, 81, 114, 115]   // w W i I q Q r s — type letters (88 'X' dropped)
        return l.contains(c) || c == 40 || c == 91 || c == 123 || c == 60 || c == 47 || c == 33
    }
    private static func scanPercentLiteral(_ s: [UInt16], _ n: Int, _ start: Int) -> Int {
        var i = start + 1
        if i < n && scIsIdentStart(s[i]) { i += 1 }                      // optional type letter
        guard i < n else { return start + 1 }
        let open = s[i]
        // The delimiter must be a non-identifier char (Ruby's own rule): `%interval` / `x%w y` are
        // MODULO, not literals — declining here (return start+1) leaves `%` as an operator.
        if scIsIdentCont(open) || open == 32 || open == 9 { return start + 1 }
        let close: UInt16 = open == 40 ? 41 : (open == 91 ? 93 : (open == 123 ? 125 : (open == 60 ? 62 : open)))
        i += 1; var depth = 1
        while i < n {
            if s[i] == 92 { i += 2; continue }
            if open != close && s[i] == open { depth += 1 }
            else if s[i] == close { depth -= 1; if depth == 0 { return i + 1 } }
            i += 1
        }
        return n
    }
}

// MARK: shared helpers (PHP heredoc, word match)

private func matchWord(_ s: [UInt16], _ n: Int, _ at: Int, _ word: String) -> Bool {
    let w = Array(word.utf16)
    guard at + w.count <= n else { return false }
    for k in 0..<w.count where s[at + k] != w[k] { return false }
    return true
}

/// PHP heredoc/nowdoc `<<<TAG … TAG;`. Scans to a line consisting of the (optionally indented) tag.
private func scanHeredoc(_ s: [UInt16], _ n: Int, _ start: Int) -> Int {
    var i = start + 3
    while i < n && (s[i] == 32 || s[i] == 9) { i += 1 }
    if i < n && (s[i] == 34 || s[i] == 39) { i += 1 }                   // optional quoting <<<"TAG"/<<<'TAG'
    let tagStart = i
    while i < n && scIsIdentCont(s[i]) { i += 1 }
    let tag = Array(s[tagStart..<i])
    guard !tag.isEmpty else { return i }
    while i < n && s[i] != 10 { i += 1 }                                // rest of the opening line
    // scan lines for a line whose trimmed content == tag
    while i < n {
        i += 1                                                          // past the newline
        var p = i; while p < n && (s[p] == 32 || s[p] == 9) { p += 1 }
        var m = 0; while m < tag.count && p + m < n && s[p + m] == tag[m] { m += 1 }
        if m == tag.count {
            let after = p + m
            if after >= n || !scIsIdentCont(s[after]) {   // PHP 7.3+: closer valid before ANY non-word char (incl. `EOT);`)
                var e = after; while e < n && s[e] != 10 { e += 1 }
                return e
            }
        }
        while i < n && s[i] != 10 { i += 1 }
    }
    return n
}
