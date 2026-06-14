import Foundation

/// Semantic token classes a syntax theme colors. Backends classify source into these; the editor
/// maps each to an NSColor.
public enum TokenKind: Sendable, Hashable {
    case keyword
    case identifier
    case type
    case function
    case number
    case string
    case comment
    case attribute      // Swift @attributes, decorators, annotations
    case `operator`
    case punctuation
    case constant       // true/false/nil/literals-as-keywords
    case property
    case plain
}

/// A highlighted span. `range` is a UTF-16 `NSRange` into the source — the native indexing of
/// `NSTextStorage`, so the editor can apply it without re-deriving offsets.
public struct TokenSpan: Sendable, Hashable {
    public let range: NSRange
    public let kind: TokenKind
    public init(range: NSRange, kind: TokenKind) {
        self.range = range
        self.kind = kind
    }
}

/// A syntax diagnostic — drives the red squiggle, the gutter marker, and the hover tooltip.
public struct Diagnostic: Sendable, Hashable {
    public enum Severity: Sendable, Hashable { case error, warning }
    public let range: NSRange      // squiggle range (UTF-16)
    public let line: Int           // 1-based line for the gutter marker
    public let message: String
    public let severity: Severity
    public init(range: NSRange, line: Int, message: String, severity: Severity) {
        self.range = range
        self.line = line
        self.message = message
        self.severity = severity
    }
}

/// The result of a highlight pass: token colors + diagnostics. Value type so it crosses the
/// off-main parse boundary cleanly.
public struct HighlightResult: Sendable {
    public let tokens: [TokenSpan]
    public let diagnostics: [Diagnostic]
    public init(tokens: [TokenSpan] = [], diagnostics: [Diagnostic] = []) {
        self.tokens = tokens
        self.diagnostics = diagnostics
    }
    public static let empty = HighlightResult()
}
