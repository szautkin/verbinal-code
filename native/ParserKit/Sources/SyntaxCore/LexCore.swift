import Foundation

/// The shared scan-loop driver for the brace-family hand-written highlighters (C, C++, C#, Kotlin,
/// Rust). Every one of these previously carried a byte-for-byte copy of the same `while i < n`
/// dispatch — whitespace → comments → string → char → number → identifier → (brackets) — diverging
/// only in a handful of genuine, per-language ways: nested vs. flat block comments, delimiter
/// balancing, digit separators, a `#` preprocessor line, the exact string/char/raw-string scanners,
/// and a couple of `atLineStart` ordering quirks. Those four ~190-line copies drifted independently
/// (a fix to one had to be repeated four times). This driver owns the shared skeleton; each backend
/// supplies a `LanguageProfile` of flags plus a few VERBATIM scanner closures, so the hand-tuned
/// per-language bodies — and therefore every emitted `TokenKind` and `Diagnostic` — are preserved
/// exactly. The public `ParserKit.highlight(...)` seam (and its tree-sitter differential oracle) is
/// unchanged; this is a purely internal de-duplication.
public enum LexCore {

    // MARK: emit seam

    /// What a profile closure uses to emit. `add` forwards to `TokenSink.add`; `diag` forwards to
    /// `TokenSink.diag` (with the driver's `cap`). Closures never touch the token/diag arrays
    /// directly, so the overflow cap and squiggle clamp stay in one place. These two closures capture
    /// one `run` call's local arrays, so the sink is NOT `Sendable` and is created fresh per call; it
    /// is passed (never captured) into the `@Sendable` matcher closures, which only read it.
    public struct LexSink {
        public var add: (Int, Int, TokenKind) -> Void
        public var diag: (Int, String) -> Void
        public init(add: @escaping (Int, Int, TokenKind) -> Void,
                    diag: @escaping (Int, String) -> Void) {
            self.add = add
            self.diag = diag
        }
    }

    /// A custom matcher consulted at a fixed dispatch slot. Returns `nil` to decline (the driver
    /// falls through to the next branch), or the new `i` (having emitted via the sink) to claim.
    /// `@Sendable` so a profile can be stored in a `static let`; it captures only other statics and
    /// receives the per-call `sink` as a (non-captured) parameter.
    public typealias LexMatcher = @Sendable (_ s: [UInt16], _ n: Int, _ i: Int, _ sink: LexSink) -> Int?

    /// Result of the `#` directive slot: where to resume, and whether the line entered a real
    /// preprocessor directive (C only — it then suppresses unterminated string/comment diags until
    /// the next newline). `entersDirective` is always false for C# (which does not suppress).
    public struct DirectiveResult: Sendable {
        public let newIndex: Int
        public let entersDirective: Bool
        public init(newIndex: Int, entersDirective: Bool) {
            self.newIndex = newIndex
            self.entersDirective = entersDirective
        }
    }
    /// The `#`-at-line-start matcher (slot 2). Distinct from `LexMatcher` only because it reports the
    /// `entersDirective` flag back to the driver.
    public typealias DirectiveMatcher =
        @Sendable (_ s: [UInt16], _ n: Int, _ i: Int, _ sink: LexSink) -> DirectiveResult?

    /// `"` scanner: returns the index past the close and whether it terminated. The generic string
    /// branch emits a `.string` span and, unless suppressed by an active C directive, an
    /// "unterminated string literal" diag when `!ok`.
    public typealias StringScanner = @Sendable (_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, ok: Bool)
    /// `'` scanner: returns the index past the literal, whether to emit a `.string` token, and
    /// whether to emit a char diag. C returns `emit=false` for a stray apostrophe (no token, no
    /// diag) and never sets `wantDiag`; C#/Kotlin/Rust always emit and set `wantDiag = !terminated`.
    public typealias CharScanner =
        @Sendable (_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, emit: Bool, wantDiag: Bool)

    // MARK: profile

    /// The per-language configuration of the shared driver. Booleans toggle the genuine structural
    /// differences; the closures carry each language's VERBATIM scanner bodies. `Sendable` so a
    /// backend can hold its profile in a `static let` (the closures are pure — they capture only
    /// other statics).
    public struct LanguageProfile: Sendable {
        public let keywords: Set<String>
        public let nestedBlockComments: Bool        // Kotlin/Rust true; C/C# false
        public let balanceBrackets: Bool            // Kotlin/Rust true; C/C# false (preprocessor)
        public let lineCommentSpliceAware: Bool     // C true (`\`<NL> continues `//`); others false
        public let numberUnderscore: Bool           // C false; C#/Kotlin/Rust true
        public let cDigitSeparators: Bool           // C only: `'`-between-hex + exponent sign
        public let directives: Bool                 // C/C# only: `#` at line start

        // The `#` directive slot (only consulted when `directives && atLineStart`).
        public let directiveMatcher: DirectiveMatcher?
        // Ordered matchers tried at the top of the "not whitespace/comment" region, in order, each
        // before the generic string/char branches. C#: @/$/`"""` string + `@`ident. Kotlin:
        // `@`annotation + backtick. (Rust handles its prefixes via identPrefixMatcher/lifetime.)
        public let preLiteralMatchers: [LexMatcher]

        // Generic `"` string (skipped when `stringScanner == nil`; C# owns `"` in its preLiteral).
        public let stringQuote: UInt16?
        public let stringScanner: StringScanner?
        // Generic `'` char.
        public let charScanner: CharScanner?
        public let charDiagMessage: String          // "unterminated character literal"

        // Tried at the identifier slot AFTER the word is scanned but BEFORE classifyWord:
        // C++ `R"…"`, Rust `r#`/`br`/`cr`/`b"`/`c"`/`b'`. Receives `i` at word start; declines (nil)
        // to fall through to classifyWord.
        public let identPrefixMatcher: LexMatcher?
        // Rust only: at `'`, claim a lifetime/label (.attribute) before the generic char branch.
        public let lifetimeMatcher: LexMatcher?

        // atLineStart ordering forks (only meaningful with `directives`):
        //  C#: cleared right after the directive slot, BEFORE the comment branches.
        public let clearLineStartBeforeComments: Bool
        //  C: kept across leading comments; cleared only AFTER the comment branches.
        public let directiveSetsLineStartFalseAfterComments: Bool

        public init(keywords: Set<String>,
                    nestedBlockComments: Bool,
                    balanceBrackets: Bool,
                    lineCommentSpliceAware: Bool,
                    numberUnderscore: Bool,
                    cDigitSeparators: Bool,
                    directives: Bool,
                    directiveMatcher: DirectiveMatcher?,
                    preLiteralMatchers: [LexMatcher],
                    stringQuote: UInt16?,
                    stringScanner: StringScanner?,
                    charScanner: CharScanner?,
                    charDiagMessage: String,
                    identPrefixMatcher: LexMatcher?,
                    lifetimeMatcher: LexMatcher?,
                    clearLineStartBeforeComments: Bool,
                    directiveSetsLineStartFalseAfterComments: Bool) {
            self.keywords = keywords
            self.nestedBlockComments = nestedBlockComments
            self.balanceBrackets = balanceBrackets
            self.lineCommentSpliceAware = lineCommentSpliceAware
            self.numberUnderscore = numberUnderscore
            self.cDigitSeparators = cDigitSeparators
            self.directives = directives
            self.directiveMatcher = directiveMatcher
            self.preLiteralMatchers = preLiteralMatchers
            self.stringQuote = stringQuote
            self.stringScanner = stringScanner
            self.charScanner = charScanner
            self.charDiagMessage = charDiagMessage
            self.identPrefixMatcher = identPrefixMatcher
            self.lifetimeMatcher = lifetimeMatcher
            self.clearLineStartBeforeComments = clearLineStartBeforeComments
            self.directiveSetsLineStartFalseAfterComments = directiveSetsLineStartFalseAfterComments
        }
    }

    // MARK: driver

    /// The shared scan loop. Branch order matches every original backend exactly:
    /// 1 whitespace · 2 `#` directive (atLineStart) · 3 `//` line comment · 4 `/*` block comment ·
    /// 5 (C clears atLineStart here) · 6 lifetime / pre-literal matchers · 7 `"` string · 8 `'` char ·
    /// 9 number · 10 identifier (+prefix) → classifyWord · 11 brackets · trailing unclosed-delimiters.
    public static func run(_ source: String, profile: LanguageProfile, diagCap: Int = 50) -> HighlightResult {
        let s = Array(source.utf16)
        let n = s.count
        var tokens: [TokenSpan] = []
        var diags: [Diagnostic] = []
        var brackets: [(open: UInt16, pos: Int)] = []
        let sink = LexSink(
            add: { a, b, k in TokenSink.add(&tokens, a, b, k) },
            diag: { p, m in TokenSink.diag(&diags, at: p, m, in: s, cap: diagCap) })

        var i = 0
        var prevDot = false
        var atLineStart = true
        var inDirective = false

        while i < n {
            let c = s[i]
            // 1 — whitespace
            if c == 10 {
                atLineStart = true
                if profile.directives { inDirective = false }
                i += 1; continue
            }
            if c == 32 || c == 9 || c == 13 { i += 1; continue }

            // 2 — `#` preprocessor directive at line start
            if profile.directives, atLineStart, let dm = profile.directiveMatcher,
               let r = dm(s, n, i, sink) {
                i = r.newIndex
                inDirective = r.entersDirective
                atLineStart = false
                prevDot = false
                continue
            }
            // C# clears atLineStart here, BEFORE the comment branches.
            if profile.clearLineStartBeforeComments { atLineStart = false }

            // 3 — `//` line comment
            if c == 47, i + 1 < n, s[i + 1] == 47 {
                let end = profile.lineCommentSpliceAware ? endOfLogicalLine(s, n, i) : scanToNewline(s, n, i)
                sink.add(i, end, .comment)
                i = end; prevDot = false; continue
            }
            // 4 — `/*` block comment (nested for Kotlin/Rust, flat for C/C#)
            if c == 47, i + 1 < n, s[i + 1] == 42 {
                let (end, ok) = profile.nestedBlockComments ? scanNestedBlock(s, n, i) : scanBlock(s, n, i)
                sink.add(i, end, .comment)
                if !ok && !(profile.directives && inDirective) { sink.diag(i, "unterminated block comment") }
                i = end; prevDot = false; continue
            }
            // 5 — C clears atLineStart only after the comment branches (a leading `/*…*/` stays
            //     "line start" for directives).
            if profile.directiveSetsLineStartFalseAfterComments { atLineStart = false }

            // 6 — lifetime (Rust), then ordered pre-literal matchers (C# string/@; Kotlin @/backtick)
            if let lm = profile.lifetimeMatcher, c == 39, let ni = lm(s, n, i, sink) {
                i = ni; prevDot = false; continue
            }
            var claimed = false
            for m in profile.preLiteralMatchers {
                if let ni = m(s, n, i, sink) { i = ni; prevDot = false; claimed = true; break }
            }
            if claimed { continue }

            // 7 — generic `"` string
            if let q = profile.stringQuote, c == q, let scan = profile.stringScanner {
                let (end, ok) = scan(s, n, i)
                sink.add(i, end, .string)
                if !ok && !(profile.directives && inDirective) { sink.diag(i, "unterminated string literal") }
                i = end; prevDot = false; continue
            }
            // 8 — generic `'` char
            if c == 39, let cs = profile.charScanner {
                let (end, emit, wantDiag) = cs(s, n, i)
                if emit {
                    sink.add(i, end, .string)
                    if wantDiag { sink.diag(i, profile.charDiagMessage) }
                    i = end
                } else {
                    i += 1
                }
                prevDot = false; continue
            }
            // 9 — number
            if c >= 48 && c <= 57 {
                let j = profile.cDigitSeparators ? scanCNumber(s, n, i)
                                                 : scanNumber(s, n, i, underscore: profile.numberUnderscore)
                sink.add(i, j, .number)
                i = j; prevDot = false; continue
            }
            // 10 — identifier (+ optional prefix matcher) → classifyWord
            if LexChars.isIdentStart(c) {
                // Try the raw-string prefix matcher FIRST (C++/Rust): when it matches it scans the
                // whole literal itself, so scanning the identifier here first would double-scan +
                // double-allocate the word. When it declines (nil) we do the normal scan below.
                if let ip = profile.identPrefixMatcher, let ni = ip(s, n, i, sink) {
                    i = ni; prevDot = false; continue
                }
                var j = i
                while j < n && LexChars.isIdentCont(s[j]) { j += 1 }
                let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i)
                sink.add(i, j, LexChars.classifyWord(word, prevDot: prevDot, keywords: profile.keywords))
                i = j; prevDot = false; continue
            }
            // 11 — brackets (Kotlin/Rust only)
            if profile.balanceBrackets {
                if c == 40 || c == 91 || c == 123 {
                    brackets.append((c, i))
                } else if c == 41 || c == 93 || c == 125 {
                    let open: UInt16 = c == 41 ? 40 : (c == 93 ? 91 : 123)
                    if brackets.last?.open == open { brackets.removeLast() }
                    else { sink.diag(i, "unbalanced delimiter") }
                }
            }
            prevDot = (c == 46)
            i += 1
        }
        if profile.balanceBrackets { for b in brackets { sink.diag(b.pos, "unclosed delimiter") } }
        return HighlightResult(tokens: tokens, diagnostics: diags)
    }

    // MARK: generic scanners (lifted verbatim from the per-language backends)

    /// `//` to the next `\n` (the newline is NOT consumed). Used by every non-splice line comment.
    public static func scanToNewline(_ s: [UInt16], _ n: Int, _ start: Int) -> Int {
        var j = start
        while j < n && s[j] != 10 { j += 1 }
        return j
    }

    /// End of a logical line: a newline NOT preceded by a `\` continuation (C `//` and `#error`).
    public static func endOfLogicalLine(_ s: [UInt16], _ n: Int, _ from: Int) -> Int {
        var j = from
        while j < n {
            let c = s[j]
            if c == 10 { return j }
            if c == 92 && j + 1 < n && s[j + 1] == 10 { j += 2; continue }                      // \<NL>
            if c == 92 && j + 2 < n && s[j + 1] == 13 && s[j + 2] == 10 { j += 3; continue }    // \<CRLF>
            j += 1
        }
        return n
    }

    /// `/*…*/`, NOT nested (C/C#). Returns the index past `*/` and whether it closed.
    public static func scanBlock(_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, terminated: Bool) {
        var i = start + 2
        while i < n {
            if i + 1 < n && s[i] == 42 && s[i + 1] == 47 { return (i + 2, true) }
            i += 1
        }
        return (n, false)
    }

    /// `/*…*/`, NESTED (Kotlin/Rust). Returns the index past the outermost `*/` and whether it closed.
    public static func scanNestedBlock(_ s: [UInt16], _ n: Int, _ start: Int) -> (end: Int, terminated: Bool) {
        var i = start + 2
        var depth = 1
        while i < n {
            if i + 1 < n && s[i] == 47 && s[i + 1] == 42 { depth += 1; i += 2; continue }     // /*
            if i + 1 < n && s[i] == 42 && s[i + 1] == 47 { depth -= 1; i += 2; if depth == 0 { return (i, true) }; continue }   // */
            i += 1
        }
        return (n, false)
    }

    /// A numeric literal the caller has already opened: consume `LexChars.isNumberChar` (digits, `.`,
    /// letters; `_` separators when `underscore`). C#/Kotlin/Rust use `underscore:true`.
    public static func scanNumber(_ s: [UInt16], _ n: Int, _ start: Int, underscore: Bool) -> Int {
        var j = start
        while j < n && LexChars.isNumberChar(s[j], underscore: underscore) { j += 1 }
        return j
    }

    /// C's numeric scan: the base `isNumberChar(underscore:false)` set plus C23 digit separators
    /// (`'` between two hex digits) and an exponent sign (`+`/`-` after `e`/`E`/`p`/`P`).
    public static func scanCNumber(_ s: [UInt16], _ n: Int, _ start: Int) -> Int {
        var j = start
        while j < n {
            let ch = s[j]
            if LexChars.isNumberChar(ch, underscore: false) { j += 1 }
            else if ch == 39 && j > start && j + 1 < n && isHexDigit(s[j - 1]) && isHexDigit(s[j + 1]) { j += 1 }
            else if (ch == 43 || ch == 45) && j > start && isExponent(s[j - 1]) { j += 1 }
            else { break }
        }
        return j
    }

    // Helpers for scanCNumber (C-specific; kept beside it).
    private static func isHexDigit(_ c: UInt16) -> Bool {
        (c >= 48 && c <= 57) || (c >= 97 && c <= 102) || (c >= 65 && c <= 70)
    }
    private static func isExponent(_ c: UInt16) -> Bool { c == 101 || c == 69 || c == 112 || c == 80 }  // e E p P
}
