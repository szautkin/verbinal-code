import Foundation
import SyntaxCore

// Highlighting-only backends for structured config / markup / script files. No diagnostics (FP-free
// by construction); correctness is token classification (unit tests) + the Bench no-OOB scan.

// Lexer char predicates live in SyntaxCore.LexChars (single source of truth). YAML/Shell/CSS/HTML
// identifiers admit a hyphen (CSS `font-size`, HTML `data-x`, YAML keys) — the one divergence from
// LexChars.isIdentCont, OR'd in here. mIsDigit (plain ASCII digit) has no LexChars analogue → local.
private func mIsIdentStart(_ c: UInt16) -> Bool { LexChars.isIdentStart(c) }
private func mIsIdentCont(_ c: UInt16) -> Bool { LexChars.isIdentCont(c) || c == 45 }
private func mIsDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }

/// YAML — `# comments`, `key:` mapping keys, `- ` sequences, quoted scalars, `&anchor`/`*alias`/
/// `!tag`, and `true`/`false`/`null` constants.
enum YamlHighlighter {
    static let consts: Set<String> = ["true", "false", "null", "yes", "no", "on", "off",
                                      "True", "False", "Null", "TRUE", "FALSE", "NULL", "~"]
    static func highlight(_ source: String) -> HighlightResult {
        let s = Array(source.utf16); let n = s.count
        var tokens: [TokenSpan] = []
        func add(_ a: Int, _ b: Int, _ k: TokenKind) { TokenSink.add(&tokens, a, b, k) }
        var i = 0, atLineStart = true
        while i < n {
            let c = s[i]
            if c == 10 { atLineStart = true; i += 1; continue }
            if c == 32 || c == 9 || c == 13 { i += 1; continue }
            if c == 35, i == 0 || s[i - 1] == 32 || s[i - 1] == 9 || s[i - 1] == 10 {    // # comment (space-preceded)
                var j = i; while j < n && s[j] != 10 { j += 1 }; add(i, j, .comment); i = j; continue
            }
            if c == 45, atLineStart, i + 1 >= n || s[i + 1] == 32 || s[i + 1] == 10 {      // - sequence marker
                add(i, i + 1, .punctuation); i += 1; continue                             // (key may follow → keep atLineStart)
            }
            if c == 34 || c == 39 {
                let q = c; var j = i + 1
                while j < n && s[j] != 10 { if q == 34 && s[j] == 92 { j += 2; continue }; if s[j] == q { j += 1; break }; j += 1 }
                add(i, min(j, n), .string); i = min(j, n); atLineStart = false; continue
            }
            if c == 38 || c == 42 || c == 33 {                                            // & * ! anchor/alias/tag
                var j = i + 1; while j < n && (mIsIdentCont(s[j]) || s[j] == 33) { j += 1 }
                add(i, max(j, i + 1), .attribute); i = max(j, i + 1); atLineStart = false; continue
            }
            if mIsIdentStart(c) || mIsDigit(c) || c == 46 {
                var j = i; while j < n && (mIsIdentCont(s[j]) || s[j] == 46) { j += 1 }
                if j < n && s[j] == 58 && (j + 1 >= n || s[j + 1] == 32 || s[j + 1] == 10) {   // key:
                    add(i, j, .property)
                } else {
                    let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i)
                    if Self.consts.contains(word) { add(i, j, .constant) }
                    else if mIsDigit(c) || (c == 46 && j > i + 1) { add(i, j, .number) }
                }
                i = j; atLineStart = false; continue
            }
            atLineStart = false; i += 1
        }
        return HighlightResult(tokens: tokens, diagnostics: [])
    }
}

/// Shell / bash — `# comments`, `'…'`/`"…"` strings, `$var`/`${var}`/`$(…)`, keywords.
enum ShellHighlighter {
    static let keywords: Set<String> = [
        "if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case", "esac",
        "function", "in", "select", "return", "break", "continue", "local", "export", "readonly",
        "declare", "typeset", "unset", "shift", "source", "alias", "echo", "cd", "exit", "set",
        "trap", "eval", "exec", "test", "let",
    ]
    static func highlight(_ source: String) -> HighlightResult {
        let s = Array(source.utf16); let n = s.count
        var tokens: [TokenSpan] = []
        func add(_ a: Int, _ b: Int, _ k: TokenKind) { TokenSink.add(&tokens, a, b, k) }
        var i = 0, cmdPos = true   // a keyword is only meaningful in command position (line start / after ; | & etc.)
        while i < n {
            let c = s[i]
            if c == 10 { cmdPos = true; i += 1; continue }
            if c == 32 || c == 9 || c == 13 { i += 1; continue }
            if c == 35, i == 0 || s[i - 1] == 32 || s[i - 1] == 9 || s[i - 1] == 10 {     // # comment
                var j = i; while j < n && s[j] != 10 { j += 1 }; add(i, j, .comment); i = j; continue
            }
            if c == 39 { var j = i + 1; while j < n && s[j] != 39 { j += 1 }; add(i, min(j + 1, n), .string); i = min(j + 1, n); cmdPos = false; continue }
            if c == 34 {
                var j = i + 1; while j < n && s[j] != 34 { if s[j] == 92 { j += 1 }; j += 1 }
                add(i, min(j + 1, n), .string); i = min(j + 1, n); cmdPos = false; continue
            }
            if c == 96 { var j = i + 1; while j < n && s[j] != 96 { j += 1 }; add(i, min(j + 1, n), .string); i = min(j + 1, n); cmdPos = false; continue }
            if c == 36 {                                                                  // $var / ${...} / $(...)
                var j = i + 1
                if j < n && s[j] == 123 { while j < n && s[j] != 125 { j += 1 }; j = min(j + 1, n) }
                else if j < n && s[j] == 40 { add(i, i + 2, .punctuation); i += 2; cmdPos = true; continue }
                else { while j < n && mIsIdentCont(s[j]) { j += 1 } }
                add(i, max(j, i + 1), .property); i = max(j, i + 1); cmdPos = false; continue
            }
            if mIsIdentStart(c) {
                var j = i; while j < n && mIsIdentCont(s[j]) { j += 1 }
                if cmdPos {
                    let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i)
                    if Self.keywords.contains(word) { add(i, j, .keyword) }
                }
                i = j; cmdPos = false; continue
            }
            cmdPos = (c == 59 || c == 124 || c == 38 || c == 40 || c == 123)              // ; | & ( {  → command position
            i += 1
        }
        return HighlightResult(tokens: tokens, diagnostics: [])
    }
}

/// CSS / SCSS / LESS — `/* */` comments, strings, `@rules`, `#hex`/`#id`, `.class`, property names,
/// numbers + units.
enum CssHighlighter {
    static func highlight(_ source: String) -> HighlightResult {
        let s = Array(source.utf16); let n = s.count
        var tokens: [TokenSpan] = []
        func add(_ a: Int, _ b: Int, _ k: TokenKind) { TokenSink.add(&tokens, a, b, k) }
        var i = 0, depth = 0
        while i < n {
            let c = s[i]
            if c == 32 || c == 9 || c == 10 || c == 13 { i += 1; continue }
            if c == 47 && i + 1 < n && s[i + 1] == 42 {                                   // /* */
                var j = i + 2; while j + 1 < n && !(s[j] == 42 && s[j + 1] == 47) { j += 1 }
                add(i, min(j + 2, n), .comment); i = min(j + 2, n); continue
            }
            if c == 47 && i + 1 < n && s[i + 1] == 47 {                                   // // (SCSS/LESS)
                var j = i; while j < n && s[j] != 10 { j += 1 }; add(i, j, .comment); i = j; continue
            }
            if c == 34 || c == 39 {
                let q = c; var j = i + 1; while j < n && s[j] != q && s[j] != 10 { if s[j] == 92 { j += 1 }; j += 1 }
                add(i, min(j + 1, n), .string); i = min(j + 1, n); continue
            }
            if c == 64 { var j = i + 1; while j < n && mIsIdentCont(s[j]) { j += 1 }; add(i, j, .keyword); i = j; continue }   // @media
            if c == 35 { var j = i + 1; while j < n && (mIsIdentCont(s[j])) { j += 1 }; add(i, j, .constant); i = j; continue }   // #hex / #id
            if c == 46 && i + 1 < n && mIsIdentStart(s[i + 1]) {                          // .class
                var j = i + 1; while j < n && mIsIdentCont(s[j]) { j += 1 }; add(i, j, .type); i = j; continue
            }
            if mIsDigit(c) || (c == 45 && i + 1 < n && mIsDigit(s[i + 1])) {
                var j = i + 1; while j < n && (mIsIdentCont(s[j]) || s[j] == 46 || s[j] == 37) { j += 1 }
                add(i, j, .number); i = j; continue
            }
            if mIsIdentStart(c) {
                var j = i; while j < n && (mIsIdentCont(s[j]) || s[j] == 45) { j += 1 }
                var k = j; while k < n && (s[k] == 32 || s[k] == 9) { k += 1 }
                if depth > 0 && k < n && s[k] == 58 { add(i, j, .property) }              // property: inside a rule
                i = j; continue
            }
            if c == 123 { depth += 1 } else if c == 125 { depth = max(0, depth - 1) }
            i += 1
        }
        return HighlightResult(tokens: tokens, diagnostics: [])
    }
}

/// HTML / XML / SVG — `<!-- -->` comments, tags (`<tag …>`/`</tag>`), attribute names + quoted
/// values, and `&entities;`.
enum HtmlHighlighter {
    static func highlight(_ source: String) -> HighlightResult {
        let s = Array(source.utf16); let n = s.count
        var tokens: [TokenSpan] = []
        func add(_ a: Int, _ b: Int, _ k: TokenKind) { TokenSink.add(&tokens, a, b, k) }
        var i = 0
        while i < n {
            let c = s[i]
            if c == 60 {                                                                  // <
                if i + 3 < n && s[i + 1] == 33 && s[i + 2] == 45 && s[i + 3] == 45 {      // <!--
                    var j = i + 4; while j + 2 < n && !(s[j] == 45 && s[j + 1] == 45 && s[j + 2] == 62) { j += 1 }
                    add(i, min(j + 3, n), .comment); i = min(j + 3, n); continue
                }
                // tag: < or </ then name, then attributes until >
                var j = i + 1; if j < n && (s[j] == 47 || s[j] == 33 || s[j] == 63) { j += 1 }
                let nameStart = j; while j < n && (mIsIdentCont(s[j]) || s[j] == 58) { j += 1 }
                add(i, j, .keyword)                                                       // <tag (incl. </ ! ?)
                _ = nameStart
                while j < n && s[j] != 62 && s[j] != 60 {                                 // attributes until > (or stray <)
                    let a = s[j]
                    if a == 34 || a == 39 { var k = j + 1; while k < n && s[k] != a && s[k] != 10 { k += 1 }; add(j, min(k + 1, n), .string); j = min(k + 1, n); continue }
                    if mIsIdentStart(a) { var k = j; while k < n && (mIsIdentCont(s[k]) || s[k] == 45 || s[k] == 58) { k += 1 }; add(j, k, .property); j = k; continue }
                    j += 1
                }
                if j < n && s[j] == 62 { j += 1 }
                i = j; continue
            }
            if c == 38 {                                                                  // &entity;
                var j = i + 1; while j < n && mIsIdentCont(s[j]) { j += 1 }; if j < n && s[j] == 59 { j += 1 }
                add(i, j, .constant); i = max(j, i + 1); continue
            }
            i += 1                                                                        // text content (plain)
        }
        return HighlightResult(tokens: tokens, diagnostics: [])
    }
}
