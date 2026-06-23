import Foundation
import SyntaxCore

// Highlighting-only backends for the common config / build / markup files in a repo. None emit
// diagnostics (these formats don't have a flat "syntax error" notion a lexer can detect false-
// positive-free), so they're FP-free by construction; correctness is token classification, checked
// by unit tests + the Bench no-OOB scan. Mapped onto existing TokenKinds.

// Lexer char predicates live in SyntaxCore.LexChars (single source of truth). These config
// formats allow a hyphen mid-identifier (TOML bare keys, Dockerfile ARG names), the one genuine
// divergence from LexChars.isIdentCont — OR'd in here rather than forked.
private func isIdentStart(_ c: UInt16) -> Bool { LexChars.isIdentStart(c) }
private func isIdentCont(_ c: UInt16) -> Bool { LexChars.isIdentCont(c) || c == 45 }

/// TOML — `# comments`, `[table]`/`[[array]]` headers, `key = value`, the four string forms,
/// numbers, and `true`/`false`.
enum TomlHighlighter {
    static func highlight(_ source: String) -> HighlightResult {
        let s = Array(source.utf16); let n = s.count
        var tokens: [TokenSpan] = []
        func add(_ a: Int, _ b: Int, _ k: TokenKind) { TokenSink.add(&tokens, a, b, k) }
        var i = 0, atLineStart = true
        while i < n {
            let c = s[i]
            if c == 10 { atLineStart = true; i += 1; continue }
            if c == 32 || c == 9 || c == 13 { i += 1; continue }
            if c == 35 { var j = i; while j < n && s[j] != 10 { j += 1 }; add(i, j, .comment); i = j; continue }   // #
            if c == 34 || c == 39 {                                                     // " ' (triple-aware)
                let end = scanQuoted(s, n, i); add(i, end, .string); i = end; atLineStart = false; continue
            }
            if c == 91 && atLineStart {                                                 // [table] / [[array]]
                var j = i; while j < n && s[j] != 10 && s[j] != 35 { j += 1 }
                add(i, j, .type); i = j; atLineStart = false; continue
            }
            if (c >= 48 && c <= 57) || ((c == 43 || c == 45) && i + 1 < n && s[i + 1] >= 48 && s[i + 1] <= 57) {
                var j = i + 1; while j < n && (isIdentCont(s[j]) || s[j] == 46 || s[j] == 58 || s[j] == 43) { j += 1 }
                add(i, j, .number); i = j; atLineStart = false; continue
            }
            if isIdentStart(c) {
                var j = i; while j < n && isIdentCont(s[j]) { j += 1 }
                let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i)
                if atLineStart { add(i, j, .property) }                                 // bare key
                else if word == "true" || word == "false" { add(i, j, .constant) }
                i = j; atLineStart = false; continue
            }
            atLineStart = false; i += 1
        }
        return HighlightResult(tokens: tokens, diagnostics: [])
    }
    /// Quoted string from `start` — TOML `"…"`/`'…'` and triple `"""…"""`/`'''…'''`. `'…'` is literal
    /// (no escapes); `"…"` honors `\`.
    private static func scanQuoted(_ s: [UInt16], _ n: Int, _ start: Int) -> Int {
        let q = s[start]
        let triple = start + 2 < n && s[start + 1] == q && s[start + 2] == q
        var i = start + (triple ? 3 : 1)
        while i < n {
            if q == 34 && s[i] == 92 { i += 2; continue }                              // escape (basic strings only)
            if s[i] == q {
                if triple { if i + 2 < n && s[i + 1] == q && s[i + 2] == q { return i + 3 } else { i += 1; continue } }
                return i + 1
            }
            if !triple && s[i] == 10 { return i }
            i += 1
        }
        return n
    }
}

/// INI / .editorconfig / .gitconfig / .properties — `# ` or `; ` comments, `[section]` headers,
/// `key = value`.
enum IniHighlighter {
    static func highlight(_ source: String) -> HighlightResult {
        let s = Array(source.utf16); let n = s.count
        var tokens: [TokenSpan] = []
        func add(_ a: Int, _ b: Int, _ k: TokenKind) { TokenSink.add(&tokens, a, b, k) }
        var i = 0
        while i < n {
            // process per line
            var p = i; while p < n && (s[p] == 32 || s[p] == 9) { p += 1 }
            var e = p; while e < n && s[e] != 10 { e += 1 }                             // [p, e) = line content
            if p < e {
                let c = s[p]
                if c == 35 || c == 59 { add(p, e, .comment) }                          // # ; comment
                else if c == 91 { add(p, e, .type) }                                   // [section]
                else {
                    var k = p; while k < e && s[k] != 61 && s[k] != 58 { k += 1 }       // key up to = or :
                    if k < e { add(p, k, .property); add(k, k + 1, .operator) }         // key + delimiter
                    // value: scan for a quoted string
                    var v = k + 1
                    while v < e { if s[v] == 34 || s[v] == 39 { let end = scanLineString(s, e, v); add(v, end, .string); v = end } else { v += 1 } }
                }
            }
            i = e + 1
        }
        return HighlightResult(tokens: tokens, diagnostics: [])
    }
    private static func scanLineString(_ s: [UInt16], _ e: Int, _ start: Int) -> Int {
        let q = s[start]; var i = start + 1
        while i < e { if s[i] == 92 { i += 2; continue }; if s[i] == q { return i + 1 }; i += 1 }
        return e
    }
}

/// Dockerfile — `# comments`, leading INSTRUCTION keyword per line, strings.
enum DockerfileHighlighter {
    static let instructions: Set<String> = [
        "FROM", "RUN", "CMD", "LABEL", "MAINTAINER", "EXPOSE", "ENV", "ADD", "COPY", "ENTRYPOINT",
        "VOLUME", "USER", "WORKDIR", "ARG", "ONBUILD", "STOPSIGNAL", "HEALTHCHECK", "SHELL", "AS",
    ]
    static func highlight(_ source: String) -> HighlightResult {
        let s = Array(source.utf16); let n = s.count
        var tokens: [TokenSpan] = []
        func add(_ a: Int, _ b: Int, _ k: TokenKind) { TokenSink.add(&tokens, a, b, k) }
        var i = 0, atLineStart = true
        while i < n {
            let c = s[i]
            if c == 10 { atLineStart = true; i += 1; continue }
            if c == 32 || c == 9 || c == 13 { i += 1; continue }
            if c == 35 { var j = i; while j < n && s[j] != 10 { j += 1 }; add(i, j, .comment); i = j; continue }
            if c == 34 || c == 39 {
                let q = c; var j = i + 1; while j < n && s[j] != q && s[j] != 10 { if s[j] == 92 { j += 1 }; j += 1 }
                add(i, min(j + 1, n), .string); i = min(j + 1, n); atLineStart = false; continue
            }
            if c == 36 {                                                               // $VAR / ${VAR}
                var j = i + 1; if j < n && s[j] == 123 { while j < n && s[j] != 125 { j += 1 }; j = min(j + 1, n) }
                else { while j < n && isIdentCont(s[j]) { j += 1 } }
                add(i, j, .property); i = j; atLineStart = false; continue
            }
            if isIdentStart(c) {
                var j = i; while j < n && (isIdentCont(s[j]) || s[j] == 46) { j += 1 }
                if atLineStart {
                    let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i).uppercased()
                    if Self.instructions.contains(word) { add(i, j, .keyword) }
                }
                i = j; atLineStart = false; continue
            }
            atLineStart = false; i += 1
        }
        return HighlightResult(tokens: tokens, diagnostics: [])
    }
}
