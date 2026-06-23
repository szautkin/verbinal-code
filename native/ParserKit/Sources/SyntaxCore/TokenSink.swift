import Foundation

/// The token + diagnostic emit primitives shared by the hand-written highlighters (C, C#, Kotlin, Rust,
/// Python). Each previously defined a byte-identical nested `add` / `lineOf` / `diag` triplet inside its
/// `highlight()` — including the same `diags.count < 50` overflow cap and the same 1-char clamped squiggle
/// range — so a fix to any of them had to be made five times. This is the single source of truth; backends
/// keep their local `tokens` / `diags` arrays and forward to these (so call sites are unchanged).
public enum TokenSink {
    /// Append a `kind` span covering the half-open UTF-16 range [a, b), skipping empties.
    public static func add(_ tokens: inout [TokenSpan], _ a: Int, _ b: Int, _ kind: TokenKind) {
        if b > a { tokens.append(TokenSpan(range: NSRange(location: a, length: b - a), kind: kind)) }
    }

    /// 1-based line number of UTF-16 offset `off` in `s` (counts the `\n`s before it).
    public static func lineOf(_ off: Int, in s: [UInt16]) -> Int {
        var l = 1, k = 0
        let n = s.count
        while k < off && k < n { if s[k] == 10 { l += 1 }; k += 1 }
        return l
    }

    /// Append an error diagnostic at `pos`, capped at `cap` so a pathological file can't flood the gutter.
    /// The squiggle is a 1-char range clamped to the source; the gutter line is derived via `lineOf`.
    public static func diag(_ diags: inout [Diagnostic], at pos: Int, _ msg: String,
                            in s: [UInt16], cap: Int = 50) {
        guard diags.count < cap else { return }
        let n = s.count
        diags.append(Diagnostic(range: NSRange(location: min(pos, n), length: pos < n ? 1 : 0),
                                line: lineOf(pos, in: s), message: msg, severity: .error))
    }
}
