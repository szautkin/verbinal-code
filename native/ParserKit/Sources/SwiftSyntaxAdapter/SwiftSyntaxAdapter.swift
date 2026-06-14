import Foundation
import SwiftSyntax
import SwiftParser
import SwiftDiagnostics
import SwiftParserDiagnostics
import SyntaxCore

// `TokenKind` and `Diagnostic` exist in both SyntaxCore and SwiftSyntax/SwiftDiagnostics, so the
// SyntaxCore ones are written fully-qualified below.

/// Swift highlighting + diagnostics, powered by SwiftSyntax (pure Swift, production-grade). Parses
/// the source once, classifies every token (and comments from trivia) into `TokenKind` spans, and
/// surfaces parse errors as `Diagnostic`s for the editor's squiggles.
public enum SwiftSyntaxAdapter {

    public static func highlight(_ source: String) -> HighlightResult {
        let tree = Parser.parse(source: source)
        let map = ByteUTF16Map(source)
        var tokens: [TokenSpan] = []
        tokens.reserveCapacity(source.count / 4)

        for token in tree.tokens(viewMode: .sourceAccurate) {
            // Comments live in trivia, not in the token itself.
            appendComments(token.leadingTrivia, startByte: token.position.utf8Offset, map: map, into: &tokens)
            let lo = token.positionAfterSkippingLeadingTrivia.utf8Offset
            let hi = token.endPositionBeforeTrailingTrivia.utf8Offset
            if hi > lo, let kind = classify(token), let r = map.nsRange(lo, hi) {
                tokens.append(TokenSpan(range: r, kind: kind))
            }
            appendComments(token.trailingTrivia,
                           startByte: token.endPositionBeforeTrailingTrivia.utf8Offset, map: map, into: &tokens)
        }

        let converter = SourceLocationConverter(fileName: "", tree: tree)
        var diagnostics: [SyntaxCore.Diagnostic] = []
        for d in ParseDiagnosticsGenerator.diagnostics(for: tree) where d.diagMessage.severity == .error {
            let node = d.node
            let lo = node.positionAfterSkippingLeadingTrivia.utf8Offset
            let hi = node.endPositionBeforeTrailingTrivia.utf8Offset
            // Empty/MISSING nodes report a zero-width span; nudge to 1 char so a squiggle is visible.
            let range = map.nsRange(lo, max(lo + 1, hi)) ?? NSRange(location: 0, length: 0)
            let line = converter.location(for: d.position).line
            diagnostics.append(SyntaxCore.Diagnostic(range: range, line: line, message: d.message, severity: .error))
        }

        return HighlightResult(tokens: tokens, diagnostics: diagnostics)
    }

    // MARK: classification

    private static func appendComments(_ trivia: Trivia, startByte: Int,
                                       map: ByteUTF16Map, into tokens: inout [TokenSpan]) {
        var byte = startByte
        for piece in trivia.pieces {
            let len = piece.sourceLength.utf8Length
            switch piece {
            case .lineComment, .blockComment, .docLineComment, .docBlockComment:
                if let r = map.nsRange(byte, byte + len) { tokens.append(TokenSpan(range: r, kind: .comment)) }
            default:
                break
            }
            byte += len
        }
    }

    private static func classify(_ token: TokenSyntax) -> SyntaxCore.TokenKind? {
        switch token.tokenKind {
        case .keyword:
            return .keyword
        case .integerLiteral, .floatLiteral:
            return .number
        case .stringSegment, .stringQuote, .multilineStringQuote, .singleQuote,
             .rawStringPoundDelimiter, .regexLiteralPattern, .regexPoundDelimiter:
            return .string
        case .binaryOperator, .prefixOperator, .postfixOperator:
            return .operator
        case .atSign:
            return .attribute
        case .dollarIdentifier:
            return .property
        case .identifier:
            return classifyIdentifier(token)
        default:
            return nil   // whitespace / punctuation / unknown → default color
        }
    }

    /// Cheap identifier classification: a type if it sits in a type position or is UpperCamelCase
    /// (Swift convention); otherwise a plain identifier. (Precise function/property roles come with
    /// the full CST.)
    private static func classifyIdentifier(_ token: TokenSyntax) -> SyntaxCore.TokenKind {
        if let parent = token.parent, parent.kind == .identifierType { return .type }
        if let first = token.text.first, first.isUppercase { return .type }
        return .identifier
    }
}
