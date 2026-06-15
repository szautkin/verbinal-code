import Foundation
import SyntaxCore

/// Pure-Swift Markdown highlighter — block + inline structure mapped onto the `TokenKind`s the
/// editor theme already colors. No diagnostics (Markdown has no syntax errors). Line-oriented: it
/// tracks fenced code blocks, classifies each line's block role, then scans inline spans in prose.
///
/// Mapping: heading → keyword · fenced code → string · inline code → string · **bold** → constant ·
/// *italic* → attribute · blockquote/HR → comment · list marker → keyword · link text → function ·
/// link URL → property.
enum MarkdownHighlighter {

    static func highlight(_ source: String) -> HighlightResult {
        let s = Array(source.utf16)
        let n = s.count
        var tokens: [TokenSpan] = []
        func add(_ a: Int, _ b: Int, _ k: TokenKind) {
            if b > a { tokens.append(TokenSpan(range: NSRange(location: a, length: b - a), kind: k)) }
        }

        var inFence = false
        var fenceChar: UInt16 = 0          // ` or ~ that opened the current fence
        var i = 0
        while i < n {
            var end = i
            while end < n && s[end] != 10 { end += 1 }     // line is [i, end)
            classifyLine(s, i, end, &inFence, &fenceChar, add)
            i = end + 1
        }
        return HighlightResult(tokens: tokens, diagnostics: [])
    }

    private static func classifyLine(_ s: [UInt16], _ start: Int, _ end: Int,
                                     _ inFence: inout Bool, _ fenceChar: inout UInt16,
                                     _ add: (Int, Int, TokenKind) -> Void) {
        var p = start
        while p < end && (s[p] == 32 || s[p] == 9) { p += 1 }   // first non-space

        // Fenced code block: a line whose first non-space run is ≥3 of ` or ~.
        if let (fc, _) = fenceRun(s, p, end) {
            if !inFence { inFence = true; fenceChar = fc; add(start, end, .keyword) }   // opening (info string)
            else if fc == fenceChar { inFence = false; add(start, end, .punctuation) }  // closing
            else { add(start, end, .string) }                                          // mismatched → still code
            return
        }
        if inFence { add(start, end, .string); return }        // code content

        // ATX heading: 1–6 '#' then space or EOL.
        if p < end && s[p] == 35 {
            var h = p
            while h < end && s[h] == 35 { h += 1 }
            if h - p <= 6 && (h >= end || s[h] == 32) { add(start, end, .keyword); return }
        }
        if p < end && s[p] == 62 { add(start, end, .comment); return }   // > blockquote
        if isThematicBreak(s, p, end) { add(start, end, .comment); return }

        // Optional list marker, then inline prose.
        var textStart = p
        if let mEnd = listMarkerEnd(s, p, end) { add(p, mEnd, .keyword); textStart = mEnd }
        scanInline(s, textStart, end, add)
    }

    /// If `[p,end)` begins with ≥3 of the same fence char (` or ~), returns (char, indexAfterRun).
    private static func fenceRun(_ s: [UInt16], _ p: Int, _ end: Int) -> (UInt16, Int)? {
        guard p < end, s[p] == 96 || s[p] == 126 else { return nil }
        let c = s[p]
        var k = p
        while k < end && s[k] == c { k += 1 }
        return (k - p) >= 3 ? (c, k) : nil
    }

    /// A thematic break: only `-`, `*`, or `_` (≥3 of one kind) plus spaces.
    private static func isThematicBreak(_ s: [UInt16], _ p: Int, _ end: Int) -> Bool {
        guard p < end, s[p] == 45 || s[p] == 42 || s[p] == 95 else { return false }
        let c = s[p]
        var count = 0
        for k in p..<end {
            if s[k] == c { count += 1 }
            else if s[k] != 32 && s[k] != 9 { return false }
        }
        return count >= 3
    }

    /// End index of a leading list marker (`- `, `* `, `+ `, `1. `, `2) `), else nil.
    private static func listMarkerEnd(_ s: [UInt16], _ p: Int, _ end: Int) -> Int? {
        if p < end, s[p] == 45 || s[p] == 42 || s[p] == 43, p + 1 < end, s[p + 1] == 32 {
            return p + 1                                       // bullet marker char
        }
        var k = p
        while k < end && s[k] >= 48 && s[k] <= 57 { k += 1 }   // ordered: digits then . or )
        if k > p && k < end && (s[k] == 46 || s[k] == 41), k + 1 < end, s[k + 1] == 32 {
            return k + 1
        }
        return nil
    }

    private static func scanInline(_ s: [UInt16], _ start: Int, _ end: Int,
                                   _ add: (Int, Int, TokenKind) -> Void) {
        var j = start
        while j < end {
            let c = s[j]
            if c == 92 { j += 2; continue }                    // backslash escape
            if c == 96 {                                       // `inline code`
                var k = j + 1
                while k < end && s[k] != 96 { k += 1 }
                if k < end { add(j, k + 1, .string); j = k + 1; continue }
                j += 1; continue
            }
            if c == 42 || c == 95 {                            // * _ : ** bold ** or * italic *
                if j + 1 < end && s[j + 1] == c {              // bold
                    var k = j + 2
                    while k + 1 < end && !(s[k] == c && s[k + 1] == c) { k += 1 }
                    if k + 1 < end && s[k] == c && s[k + 1] == c { add(j, k + 2, .constant); j = k + 2; continue }
                    j += 1; continue
                } else {                                       // italic
                    var k = j + 1
                    while k < end && s[k] != c && s[k] != 10 { k += 1 }
                    if k < end && k > j + 1 && s[k] == c { add(j, k + 1, .attribute); j = k + 1; continue }
                    j += 1; continue
                }
            }
            if c == 33 || c == 91 {                            // ![alt](url) image / [text](url) link
                let textOpen = (c == 33) ? j + 1 : j
                if textOpen < end && s[textOpen] == 91 {
                    var k = textOpen + 1, depth = 1
                    while k < end, s[k] != 10 {
                        if s[k] == 91 { depth += 1 } else if s[k] == 93 { depth -= 1; if depth == 0 { break } }
                        k += 1
                    }
                    var advanceTo = max(j + 1, k)              // at least past the scanned `[…]`
                    if k < end, s[k] == 93, k + 1 < end, s[k + 1] == 40 {   // ](
                        var u = k + 2
                        while u < end && s[u] != 41 && s[u] != 10 { u += 1 }
                        if u < end && s[u] == 41 {
                            add(j, k + 1, .function)           // [text] (and the ! if image)
                            add(k + 1, u + 1, .property)       // (url)
                            j = u + 1; continue
                        }
                        advanceTo = max(advanceTo, u)         // ...and past the scanned `(…)` url
                    }
                    // Not a link: resume past everything we scanned, never at j+1 — otherwise a line of
                    // many `[`/`![…](` rescans to end-of-line each time (O(n²)).
                    j = advanceTo; continue
                }
                j += 1; continue
            }
            j += 1
        }
    }
}
