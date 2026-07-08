import Foundation
import ParserKit

/// The PURE text-editing brain behind the Code panel's typing features: auto-indent, Tab/⇧Tab block
/// shift, ⌘/ comment toggle, and the line operations (move/duplicate/delete). Every function is
/// string+NSRange in → `Edit` out, so the whole surface is unit-testable without an NSTextView;
/// `EditorTextView` merely routes commands here and applies the result in one undo group.
enum IndentEngine {
    /// One atomic buffer change: replace `range` with `replacement`, then select `selection`
    /// (coordinates in the POST-edit string).
    struct Edit: Equatable {
        var range: NSRange
        var replacement: String
        var selection: NSRange
    }

    // MARK: indent unit

    /// The file's indentation unit: "\t" if any line is tab-indented, else the smallest positive
    /// leading-space count seen (clamped 2…8). A file with no indented lines defaults to 4 spaces.
    static func indentUnit(for text: String) -> String {
        var minSpaces = Int.max
        // Cap the scan: this runs on EVERY Tab/Return, and grapheme-walking a multi-MB file cost
        // ~93ms per keystroke. The first 64K characters decide the style in any real file.
        for line in text.prefix(65_536).split(separator: "\n", omittingEmptySubsequences: true) {
            if line.first == "\t" { return "\t" }
            guard line.first == " " else { continue }
            let n = line.prefix(while: { $0 == " " }).count
            if n < line.count { minSpaces = min(minSpaces, n) }   // ignore whitespace-only lines
        }
        if minSpaces == Int.max { return String(repeating: " ", count: 4) }
        return String(repeating: " ", count: min(max(minSpaces, 2), 8))
    }

    // MARK: newline auto-indent

    /// What Return should INSERT at `caret`: "\n" + the current line's leading whitespace, one unit
    /// deeper when the line (up to the caret) ends with an opener — `{ ( [`, or `:` in Python.
    static func newlineInsertion(text: String, caret: Int, language: Language) -> String {
        let ns = text as NSString
        let caret = max(0, min(caret, ns.length))
        let line = ns.lineRange(for: NSRange(location: caret, length: 0))
        let head = ns.substring(with: NSRange(location: line.location, length: caret - line.location))
        let leading = head.prefix(while: { $0 == " " || $0 == "\t" })
        var indent = String(leading)
        if let last = head.trimmingCharacters(in: .whitespaces).last {
            let openers: Set<Character> = language == .python ? ["{", "(", "[", ":"] : ["{", "(", "["]
            if openers.contains(last) { indent += indentUnit(for: text) }
        }
        return "\n" + indent
    }

    // MARK: block shift (Tab / ⇧Tab / ⌘] / ⌘[)

    /// Indent (or outdent) every line the selection touches by one unit. Outdent removes a leading
    /// tab or up to unit-width spaces. Selection follows the shifted block.
    static func shift(text: String, selection: NSRange, outdent: Bool) -> Edit {
        let unit = indentUnit(for: text)
        return transformLines(text: text, selection: selection) { line in
            if outdent {
                if line.hasPrefix("\t") { return String(line.dropFirst()) }
                var drop = 0
                while drop < unit.count, drop < line.count,
                      line[line.index(line.startIndex, offsetBy: drop)] == " " { drop += 1 }
                return String(line.dropFirst(drop))
            } else {
                return line.isEmpty ? line : unit + line
            }
        }
    }

    // MARK: comment toggle (⌘/)

    /// The language's LINE-comment prefix, or nil where line comments don't exist (the toggle no-ops).
    static func commentPrefix(for language: Language) -> String? {
        switch language {
        case .python, .ruby, .shell, .yaml, .toml, .dockerfile, .ini: return "#"
        case .html, .markdown, .json, .plain:                         return nil
        case .css:                                                    return nil   // block comments only
        default:                                                      return "//"  // C family + Swift/JS/TS/Go/Kotlin/Rust/Java/C#/PHP
        }
    }

    /// Toggle line comments across the selection: if EVERY non-blank line is commented, uncomment
    /// (prefix + one optional space removed); else comment every non-blank line after its leading
    /// whitespace. nil when the language has no line comments.
    static func toggleComment(text: String, selection: NSRange, language: Language) -> Edit? {
        guard let prefix = commentPrefix(for: language) else { return nil }
        let ns = text as NSString
        let block = ns.lineRange(for: clamp(selection, ns.length))
        let lines = ns.substring(with: block).components(separatedBy: "\n")
        func isBlank(_ s: String) -> Bool { s.allSatisfy { $0 == " " || $0 == "\t" || $0 == "\r" } }
        let nonBlank = lines.filter { !isBlank($0) }
        let allCommented = !nonBlank.isEmpty && nonBlank.allSatisfy {
            $0.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix(prefix)
        }
        return transformLines(text: text, selection: selection) { line in
            if isBlank(line) { return line }
            let ws = line.prefix(while: { $0 == " " || $0 == "\t" })
            var body = String(line.dropFirst(ws.count))
            if allCommented {
                body = String(body.dropFirst(prefix.count))
                if body.first == " " { body = String(body.dropFirst()) }
            } else {
                body = prefix + " " + body
            }
            return ws + body
        }
    }

    // MARK: line operations

    /// Swap the selection's line block with the line above/below. nil at the buffer boundary.
    static func moveLines(text: String, selection: NSRange, up: Bool) -> Edit? {
        let ns = text as NSString
        let block = ns.lineRange(for: clamp(selection, ns.length))
        if up {
            guard block.location > 0 else { return nil }
            let prev = ns.lineRange(for: NSRange(location: block.location - 1, length: 0))
            let blockStr = normalizedLine(ns.substring(with: block))
            let prevStr = normalizedLine(ns.substring(with: prev))
            let union = NSRange(location: prev.location, length: prev.length + block.length)
            let hadFinalNewline = endsWithLF(ns.substring(with: union))
            let repl = blockStr + prevStr
            let replacement = hadFinalNewline ? repl : String(repl.dropLast())
            return Edit(range: union, replacement: replacement,
                        selection: NSRange(location: prev.location, length: blockStr.utf16.count))
        } else {
            let end = NSMaxRange(block)
            guard end < ns.length else { return nil }
            let next = ns.lineRange(for: NSRange(location: end, length: 0))
            let blockStr = normalizedLine(ns.substring(with: block))
            let nextStr = normalizedLine(ns.substring(with: next))
            let union = NSRange(location: block.location, length: block.length + next.length)
            let hadFinalNewline = endsWithLF(ns.substring(with: union))
            let repl = nextStr + blockStr
            let replacement = hadFinalNewline ? repl : String(repl.dropLast())
            return Edit(range: union, replacement: replacement,
                        selection: NSRange(location: block.location + nextStr.utf16.count, length: blockStr.utf16.count))
        }
    }

    /// Duplicate the selection's line block below itself; the caret/selection moves to the copy.
    static func duplicateLines(text: String, selection: NSRange) -> Edit {
        let ns = text as NSString
        let block = ns.lineRange(for: clamp(selection, ns.length))
        let blockStr = normalizedLine(ns.substring(with: block))
        let insertion = "\(blockStr)"
        // Replace the block with block+copy (block normalized to end in \n so the copy starts on its own line).
        return Edit(range: block, replacement: blockStr + insertion,
                    selection: NSRange(location: block.location + blockStr.utf16.count,
                                       length: max(0, insertion.utf16.count - 1)))
    }

    /// Delete the selection's line block; the caret lands at the start of what followed.
    static func deleteLines(text: String, selection: NSRange) -> Edit {
        let ns = text as NSString
        let block = ns.lineRange(for: clamp(selection, ns.length))
        return Edit(range: block, replacement: "", selection: NSRange(location: block.location, length: 0))
    }

    // MARK: typing intelligence — smart pairs (auto-close / type-over / wrap / pair-delete / block-Return)

    /// What typing `typed` should do INSTEAD of a plain insert, or nil for the default.
    enum PairAction: Equatable {
        case edit(Edit)     // apply as one undoable change
        case stepOver       // the closer already sits at the caret — just move over it (no edit, no undo entry)
    }

    private static let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}",
                                                        "\"": "\"", "'": "'", "`": "`"]
    private static let closers = Set(")]}")

    /// Smart-pair typing, IntelliJ rules:
    ///   • an OPENER with a selection WRAPS it (the selection stays selected inside);
    ///   • an opener at a boundary (before whitespace / a closer / EOL) inserts the PAIR, caret inside —
    ///     before a word it inserts plain (you're typing around existing code, not opening a region);
    ///   • a CLOSER (or quote) whose twin already sits at the caret STEPS OVER it;
    ///   • a QUOTE also refuses to pair right after a word character or its own kind (appending to
    ///     `it's` or after a closing quote shouldn't spawn `''`).
    static func pairAction(text: String, selection: NSRange, typed: String,
                           language: Language) -> PairAction? {
        guard typed.count == 1, let ch = typed.first else { return nil }
        let ns = text as NSString
        let sel = clamp(selection, ns.length)
        let isQuote = ch == "\"" || ch == "'" || ch == "`"

        // Type-over: the very character being typed is already at the caret (closers + quotes).
        if sel.length == 0, closers.contains(ch) || isQuote,
           sel.location < ns.length, ns.character(at: sel.location) == ch.utf16.first! {
            return .stepOver
        }
        guard let close = pairs[ch] else { return nil }

        if sel.length > 0 {   // wrap the selection (openers AND quotes)
            let inner = ns.substring(with: sel)
            return .edit(Edit(range: sel, replacement: String(ch) + inner + String(close),
                              selection: NSRange(location: sel.location + 1, length: sel.length)))
        }

        // Pair only at a boundary: next is EOL / whitespace / a closer / a quote.
        if sel.location < ns.length {
            let next = ns.character(at: sel.location)
            let nextOK = next == 0x0A || next == 0x0D || next == 0x20 || next == 0x09
                || closers.contains(Character(UnicodeScalar(next) ?? " "))
                || next == 0x22 || next == 0x27 || next == 0x60 || next == 0x2C || next == 0x3B || next == 0x3A
            guard nextOK else { return nil }
        }
        if isQuote, sel.location > 0 {   // no pair right after a word char or the same quote
            let prev = ns.character(at: sel.location - 1)
            let isWord = (prev >= 48 && prev <= 57) || (prev >= 65 && prev <= 90)
                || (prev >= 97 && prev <= 122) || prev == 95
            if isWord || prev == ch.utf16.first! { return nil }
        }
        return .edit(Edit(range: sel, replacement: String(ch) + String(close),
                          selection: NSRange(location: sel.location + 1, length: 0)))
    }

    /// Backspace inside an EMPTY pair — `(|)`, `"|"` … — deletes BOTH halves; nil for a normal delete.
    static func pairedBackspace(text: String, selection: NSRange) -> Edit? {
        guard selection.length == 0, selection.location > 0 else { return nil }
        let ns = text as NSString
        guard selection.location < ns.length else { return nil }
        let prev = Character(UnicodeScalar(ns.character(at: selection.location - 1)) ?? " ")
        let next = ns.character(at: selection.location)
        guard let close = pairs[prev], close.utf16.first! == next else { return nil }
        return Edit(range: NSRange(location: selection.location - 1, length: 2), replacement: "",
                    selection: NSRange(location: selection.location - 1, length: 0))
    }

    /// Return BETWEEN a bracket pair — `{|}` and friends — expands the block: open line kept, an
    /// indented body line for the caret, the closer moved to its own line at the original indent.
    static func blockNewline(text: String, caret: Int, language: Language) -> Edit? {
        let ns = text as NSString
        guard caret > 0, caret < ns.length else { return nil }
        let prev = Character(UnicodeScalar(ns.character(at: caret - 1)) ?? " ")
        guard let close = pairs[prev], prev != "\"", prev != "'", prev != "`",
              close.utf16.first! == ns.character(at: caret) else { return nil }
        let line = ns.lineRange(for: NSRange(location: caret, length: 0))
        let head = ns.substring(with: NSRange(location: line.location, length: caret - line.location))
        let indent = String(head.prefix(while: { $0 == " " || $0 == "\t" }))
        let unit = indentUnit(for: text)
        let body = "\n" + indent + unit
        return Edit(range: NSRange(location: caret, length: 0), replacement: body + "\n" + indent,
                    selection: NSRange(location: caret + (body as NSString).length, length: 0))
    }

    // MARK: navigation intelligence — occurrences, expand-selection, completion candidates

    /// Whole-word occurrences of `name` outside `excluded` spans (string/comment tokens) — the
    /// under-caret usage highlight. Library-scan hops; capped so a pathological file can't stall a
    /// selection change.
    static func occurrences(of name: String, in text: String, excluded: [NSRange] = [],
                            cap: Int = 200) -> [NSRange] {
        let ns = text as NSString
        guard !name.isEmpty, ns.length > 0 else { return [] }
        let sorted = excluded.sorted { $0.location < $1.location }
        // Word characters include NON-ASCII letters/digits: `runé` and `run数` are legal identifiers
        // in Python 3/JS/Swift, and treating é as a boundary would rename their `run` prefix into a
        // DIFFERENT identifier. Unpaired surrogates count as word chars too — refusing a boundary
        // (under-matching) is the safe direction for a rename.
        func isWord(_ c: unichar) -> Bool {
            if (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 { return true }
            guard c > 127 else { return false }
            guard let scalar = Unicode.Scalar(c) else { return true }   // surrogate half → assume word
            return CharacterSet.alphanumerics.contains(scalar) || CharacterSet.nonBaseCharacters.contains(scalar)
        }
        var out: [NSRange] = []
        var at = 0
        while at < ns.length, out.count < cap {
            let r = ns.range(of: name, options: [], range: NSRange(location: at, length: ns.length - at))
            guard r.location != NSNotFound else { break }
            at = r.location + 1
            if r.location > 0, isWord(ns.character(at: r.location - 1)) { continue }
            if NSMaxRange(r) < ns.length, isWord(ns.character(at: NSMaxRange(r))) { continue }
            if inExcluded(r.location, sorted) { continue }
            out.append(r)
            at = NSMaxRange(r)
        }
        return out
    }

    /// One step of IntelliJ's Extend Selection: the SMALLEST strictly-larger range among — the
    /// identifier at the caret, each enclosing bracket pair's inside then the pair itself (walking
    /// outward), the current line block, the whole document. nil when already at the whole document.
    static func expandedSelection(text: String, current: NSRange, excluded: [NSRange] = []) -> NSRange? {
        let ns = text as NSString
        guard ns.length > 0 else { return nil }
        let sel = clamp(current, ns.length)
        func contains(_ outer: NSRange, _ inner: NSRange) -> Bool {
            inner.location >= outer.location && NSMaxRange(inner) <= NSMaxRange(outer)
        }
        var candidates: [NSRange] = []
        if sel.length == 0, let (_, r) = identifierAt(text: text, caret: sel.location) { candidates.append(r) }
        // Enclosing pairs, walking outward (bounded levels).
        var probe = sel
        for _ in 0..<32 {
            guard let (open, close) = enclosingPair(text: ns, around: probe, excluded: excluded) else { break }
            candidates.append(NSRange(location: open + 1, length: close - open - 1))   // inside
            let outer = NSRange(location: open, length: close - open + 1)              // with the pair
            candidates.append(outer)
            probe = outer
        }
        candidates.append(ns.lineRange(for: sel))
        candidates.append(NSRange(location: 0, length: ns.length))
        return candidates
            .filter { contains($0, sel) && $0.length > sel.length }
            .min { $0.length < $1.length }
    }

    /// Buffer identifiers starting with `prefix` (the word being completed itself excluded), ordered
    /// by frequency then name — the LOCAL half of completion; the analyzer's repo-wide function names
    /// join it at the delegate. Scanned on demand (⌃Space), not per keystroke.
    static func completionCandidates(in text: String, prefix: String, excluding: NSRange,
                                     cap: Int = 40) -> [String] {
        rankedIdentifiers(in: text, prefix: prefix, excluding: excluding, memberOnly: false, cap: cap)
    }

    /// Words observed in MEMBER position — immediately after a `.` — anywhere in the buffer. The
    /// honest approximation of member completion until the analyzer resolves types: after `x.` you
    /// are offered what the code actually accesses on things, frequency-ranked, instead of every
    /// word in the file.
    static func memberCandidates(in text: String, prefix: String, excluding: NSRange,
                                 cap: Int = 40) -> [String] {
        rankedIdentifiers(in: text, prefix: prefix, excluding: excluding, memberOnly: true, cap: cap)
    }

    private static func rankedIdentifiers(in text: String, prefix: String, excluding: NSRange,
                                          memberOnly: Bool, cap: Int) -> [String] {
        guard !prefix.isEmpty else { return [] }
        let ns = text as NSString
        var counts: [String: Int] = [:]
        var i = 0
        func isWordStart(_ c: unichar) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 }
        func isWord(_ c: unichar) -> Bool { isWordStart(c) || (c >= 48 && c <= 57) }
        while i < ns.length {
            guard isWordStart(ns.character(at: i)) else { i += 1; continue }
            var j = i + 1
            while j < ns.length, isWord(ns.character(at: j)) { j += 1 }
            let r = NSRange(location: i, length: j - i)
            defer { i = j }
            if memberOnly, r.location == 0 || ns.character(at: r.location - 1) != 0x2E { continue }   // needs a '.' before
            if NSIntersectionRange(r, excluding).length > 0 || r == excluding { continue }
            let word = ns.substring(with: r)
            if word.hasPrefix(prefix), word != prefix { counts[word, default: 0] += 1 }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(cap).map(\.key)
    }

    /// The nearest bracket pair strictly ENCLOSING `sel`: scan backward for an unmatched opener
    /// (per-family depth, excluded spans skipped), then require its mate to close at/after the
    /// selection's end. Bounded backward walk.
    private static func enclosingPair(text ns: NSString, around sel: NSRange,
                                      excluded: [NSRange]) -> (open: Int, close: Int)? {
        let sorted = excluded.sorted { $0.location < $1.location }
        var depth: [unichar: Int] = [:]          // per OPENER family
        let openOf: [unichar: unichar] = [41: 40, 93: 91, 125: 123]
        var i = sel.location - 1
        var steps = 0
        while i >= 0, steps < 200_000 {
            defer { i -= 1; steps += 1 }
            if inExcluded(i, sorted) { continue }
            let c = ns.character(at: i)
            if let opener = openOf[c] { depth[opener, default: 0] += 1; continue }
            guard c == 40 || c == 91 || c == 123 else { continue }
            if depth[c, default: 0] > 0 { depth[c]! -= 1; continue }
            // An unmatched opener before the selection — enclosing iff its mate closes at/after the end.
            let text = ns as String
            if let (_, mate) = matchBracket(text: text, caret: i + 1, excluded: excluded),
               mate.location >= NSMaxRange(sel), mate.location > i {
                return (i, mate.location)
            }
            // Mate missing or inside the selection: not enclosing; keep walking out.
        }
        return nil
    }

    /// Binary search: is UTF-16 position `i` inside any of the location-sorted `ranges`?
    private static func inExcluded(_ i: Int, _ ranges: [NSRange]) -> Bool {
        var lo = 0, hi = ranges.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let r = ranges[mid]
            if i < r.location { hi = mid - 1 }
            else if i >= NSMaxRange(r) { lo = mid + 1 }
            else { return true }
        }
        return false
    }

    // MARK: caret readout + bracket matching (display-only consumers — the status line + pair highlight)

    /// UTF-16 range covering 1-based `lines` (inclusive; line numbers clamp into the buffer, so a
    /// range past EOF lands on the last line). Walks by lineRange hops — no per-line array (the old
    /// spotlight path materialized EVERY line range of the file on each refresh). nil for an empty
    /// buffer. Shared by the spotlight and ⌘L Go-to-Line, which each hand-rolled this walk before.
    static func rangeOfLines(_ lines: ClosedRange<Int>, in text: String) -> NSRange? {
        let ns = text as NSString
        guard ns.length > 0 else { return nil }
        var start = 0, line = 1
        while line < lines.lowerBound {                     // walk to the CLAMPED first line
            let next = NSMaxRange(ns.lineRange(for: NSRange(location: start, length: 0)))
            if next >= ns.length { break }                  // ran out of lines → the last one
            start = next; line += 1
        }
        var range = ns.lineRange(for: NSRange(location: start, length: 0))
        while line < lines.upperBound, NSMaxRange(range) < ns.length {   // extend to the CLAMPED last line
            let next = ns.lineRange(for: NSRange(location: NSMaxRange(range), length: 0))
            range = NSRange(location: range.location, length: NSMaxRange(next) - range.location)
            line += 1
        }
        return range
    }

    /// The identifier (`[A-Za-z_][A-Za-z0-9_]*`) covering `caret` — or immediately LEFT of it, so a
    /// caret parked right after a name still resolves. nil on whitespace/punctuation or a pure
    /// number. Drives Jump-to-Definition / Find-Callers.
    static func identifierAt(text: String, caret: Int) -> (name: String, range: NSRange)? {
        let ns = text as NSString
        let len = ns.length
        guard len > 0 else { return nil }
        func isWord(_ c: unichar) -> Bool {
            (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
        }
        var i = max(0, min(caret, len))
        if i >= len || !isWord(ns.character(at: i)) {
            guard i > 0, isWord(ns.character(at: i - 1)) else { return nil }
            i -= 1
        }
        var lo = i, hi = i
        while lo > 0, isWord(ns.character(at: lo - 1)) { lo -= 1 }
        while hi + 1 < len, isWord(ns.character(at: hi + 1)) { hi += 1 }
        let first = ns.character(at: lo)
        guard !(first >= 48 && first <= 57) else { return nil }   // a bare number isn't an identifier
        let r = NSRange(location: lo, length: hi - lo + 1)
        return (ns.substring(with: r), r)
    }

    /// 1-based (line, column) of `caret`; column counts UTF-16 units from the line start. Scans by
    /// newline hops (each a fast library scan), so cost is O(caret) with no per-character Swift work
    /// — cheap enough for every selection change under the editor's 2 MB file cap.
    static func lineCol(text: String, caret: Int) -> (line: Int, col: Int) {
        let ns = text as NSString
        let c = max(0, min(caret, ns.length))
        var line = 1, i = 0, lineStart = 0
        while i < c {
            let r = ns.range(of: "\n", options: [], range: NSRange(location: i, length: c - i))
            if r.location == NSNotFound { break }
            line += 1
            i = r.location + 1
            lineStart = i
        }
        return (line, c - lineStart + 1)
    }

    /// The bracket PAIR at the caret: the bracket immediately BEFORE the caret (preferred — the one
    /// just typed or passed) or immediately after, plus its mate found by same-family depth counting
    /// (a `)` only pairs with `(`; braces/brackets don't interfere, matching Xcode). Positions inside
    /// `excluded` ranges (string/comment token spans) are ignored both as candidates and during the
    /// scan, so a paren in a string literal can't steal the match. nil when the caret isn't at a
    /// bracket or no mate exists within `cap` scanned positions (a runaway-scan guard, not a feature).
    static func matchBracket(text: String, caret: Int, excluded: [NSRange] = [],
                             cap: Int = 200_000) -> (NSRange, NSRange)? {
        let ns = text as NSString
        let len = ns.length
        guard len > 0 else { return nil }
        let opens: [unichar: unichar] = [40: 41, 91: 93, 123: 125]    // ( [ {  →  ) ] }
        let closes: [unichar: unichar] = [41: 40, 93: 91, 125: 123]   // ) ] }  →  ( [ {
        let sorted = excluded.sorted { $0.location < $1.location }
        func isExcluded(_ i: Int) -> Bool { inExcluded(i, sorted) }   // shared binary search

        func mateOf(_ idx: Int) -> NSRange? {
            let ch = ns.character(at: idx)
            let forward = opens[ch] != nil
            guard let mate = forward ? opens[ch] : closes[ch] else { return nil }
            var depth = 0, steps = 0, i = idx
            while steps < cap {
                i += forward ? 1 : -1
                guard i >= 0, i < len else { return nil }
                steps += 1
                if isExcluded(i) { continue }
                let c = ns.character(at: i)
                if c == ch { depth += 1 }
                else if c == mate {
                    if depth == 0 { return NSRange(location: i, length: 1) }
                    depth -= 1
                }
            }
            return nil
        }
        // Candidates: the bracket LEFT of the caret first (the one just typed/passed), then the one
        // under it — falling through so an unmatched left bracket doesn't hide a matched right one.
        for idx in [caret - 1, caret] where idx >= 0 && idx < len {
            let ch = ns.character(at: idx)
            guard opens[ch] != nil || closes[ch] != nil, !isExcluded(idx) else { continue }
            if let mate = mateOf(idx) { return (NSRange(location: idx, length: 1), mate) }
        }
        return nil
    }

    // MARK: shared plumbing

    /// Apply a per-line transform to every line the selection touches; the edit selects the whole
    /// transformed block (predictable for repeated shifts/toggles).
    private static func transformLines(text: String, selection: NSRange,
                                       _ transform: (String) -> String) -> Edit {
        let ns = text as NSString
        let block = ns.lineRange(for: clamp(selection, ns.length))
        let original = ns.substring(with: block)
        let hadFinalNewline = endsWithLF(original)
        var lines = original.components(separatedBy: "\n")
        if hadFinalNewline { lines.removeLast() }   // the trailing "" from the final \n
        let out = lines.map(transform).joined(separator: "\n") + (hadFinalNewline ? "\n" : "")
        return Edit(range: block, replacement: out,
                    selection: NSRange(location: block.location, length: max(0, out.utf16.count - (hadFinalNewline ? 1 : 0))))
    }

    /// Whether the string's LAST UTF-16 unit is a linefeed — `hasSuffix("\n")` is false for CRLF
    /// ("\r\n" is one grapheme), which silently corrupted move/duplicate on CRLF files.
    static func endsWithLF(_ s: String) -> Bool { s.utf16.last == 0x0A }   // internal: MoveFunction reuses it (CRLF-safe)

    /// A line block that always ends in exactly one \n (the last line of a file may lack one).
    private static func normalizedLine(_ s: String) -> String { endsWithLF(s) ? s : s + "\n" }

    /// Clamp an NSRange into a buffer of `len` UTF-16 units. Internal on purpose: the editor
    /// coordinator and EditorTextView sanitize ranges the same way — ONE impl, not three copies.
    static func clamp(_ r: NSRange, _ len: Int) -> NSRange {
        let lo = max(0, min(r.location, len))
        let hi = max(lo, min(NSMaxRange(r), len))
        return NSRange(location: lo, length: hi - lo)
    }
}
