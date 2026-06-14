import AppKit
import ParserKit

/// Maps semantic token kinds to editor colors. Uses dynamic system colors so the palette adapts to
/// light/dark automatically (matching the app's reliance on system colors elsewhere).
enum SyntaxTheme {
    static let plain = NSColor.textColor
    static let dimmedPlain = NSColor.tertiaryLabelColor             // out-of-spotlight default text
    static let spotlightScrim = NSColor.controlAccentColor.withAlphaComponent(0.18)
    static let errorSquiggle = NSColor.systemRed
    static let warningSquiggle = NSColor.systemOrange

    static func color(_ kind: TokenKind) -> NSColor {
        switch kind {
        case .keyword:     return .systemPink
        case .type:        return .systemTeal
        case .function:    return .systemBlue
        case .number:      return .systemOrange
        case .string:      return .systemGreen
        case .comment:     return .secondaryLabelColor
        case .attribute:   return .systemPurple
        case .constant:    return .systemOrange
        case .property:    return .systemIndigo    // member access — distinct from .function blue
        case .operator:    return .labelColor
        case .punctuation: return .labelColor       // structural — distinct from the muted .comment gray
        case .identifier:  return .textColor
        case .plain:       return .textColor
        }
    }

    /// Squiggle + gutter color for a diagnostic's severity (errors red, warnings amber).
    static func diagnosticColor(_ severity: Diagnostic.Severity) -> NSColor {
        severity == .warning ? warningSquiggle : errorSquiggle
    }

    /// Fade a token color for text outside the function spotlight.
    static func dimmed(_ c: NSColor) -> NSColor { c.withAlphaComponent(0.42) }
}
