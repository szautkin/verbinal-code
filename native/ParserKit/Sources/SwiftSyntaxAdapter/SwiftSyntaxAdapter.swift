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
        let len = (source as NSString).length
        var diagnostics: [SyntaxCore.Diagnostic] = []
        for d in ParseDiagnosticsGenerator.diagnostics(for: tree) where d.diagMessage.severity == .error {
            let node = d.node
            let lo = node.positionAfterSkippingLeadingTrivia.utf8Offset
            let hi = node.endPositionBeforeTrailingTrivia.utf8Offset
            // Empty/MISSING nodes report a zero-width span; nudge to 1 char so a squiggle is visible,
            // then clamp into the source bounds (a diagnostic at EOF must not overrun the text end).
            // Widen in UTF-16 SPACE after converting lo — mapping (lo, lo+1) as BYTES lands off a
            // scalar boundary before a multibyte char, returned nil, and jumped the squiggle to file
            // start. Fall back to a zero-width at lo (clampedDiagnostic widens it), never to 0.
            let raw = map.nsRange(lo, hi) ?? map.utf16(lo).map { NSRange(location: $0, length: 0) } ?? NSRange(location: min(lo, max(0, len)), length: 0)
            let line = converter.location(for: d.position).line
            diagnostics.append(SyntaxCore.Diagnostic(range: clampedDiagnostic(raw, len: len),
                                                     line: line, message: d.message, severity: .error))
        }

        return HighlightResult(tokens: tokens, diagnostics: diagnostics)
    }

    /// Clamp a diagnostic range into `[0, len]`, keeping it one char wide where possible so the
    /// editor still draws a squiggle (a zero-width range renders nothing).
    private static func clampedDiagnostic(_ r: NSRange, len: Int) -> NSRange {
        guard len > 0 else { return NSRange(location: 0, length: 0) }
        var loc = max(0, min(r.location, len))
        var end = max(loc, min(NSMaxRange(r), len))
        if end == loc { loc = max(0, min(loc, len - 1)); end = min(loc + 1, len) }
        return NSRange(location: loc, length: end - loc)
    }

    // MARK: declarations (for the board's accurate function spans — fixes the brace-heuristic bug)

    /// Function-like Swift declarations (funcs, initializers, computed properties) with accurate
    /// 1-based line spans and a reconstructed `header` signature for the caller's kind heuristics.
    public static func swiftDecls(_ source: String) -> [SwiftDecl] {
        let tree = Parser.parse(source: source)
        let collector = DeclCollector(converter: SourceLocationConverter(fileName: "", tree: tree))
        collector.walk(tree)
        return collector.decls
    }

    private final class DeclCollector: SyntaxVisitor {
        let converter: SourceLocationConverter
        var decls: [SwiftDecl] = []

        init(converter: SourceLocationConverter) {
            self.converter = converter
            super.init(viewMode: .sourceAccurate)
        }

        private func span(_ node: some SyntaxProtocol) -> (Int, Int) {
            (converter.location(for: node.positionAfterSkippingLeadingTrivia).line,
             converter.location(for: node.endPositionBeforeTrailingTrivia).line)
        }

        override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
            let (s, e) = span(node)
            let header = "\(node.attributes.trimmedDescription) \(node.modifiers.trimmedDescription) func \(node.name.text)\(node.signature.trimmedDescription)"
            decls.append(SwiftDecl(name: node.name.text, startLine: s, endLine: e, header: header, role: .function))
            return .visitChildren
        }

        override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
            let (s, e) = span(node)
            let header = "\(node.attributes.trimmedDescription) \(node.modifiers.trimmedDescription) init\(node.signature.trimmedDescription)"
            decls.append(SwiftDecl(name: "init", startLine: s, endLine: e, header: header, role: .initializer))
            return .visitChildren
        }

        override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
            guard node.bindingSpecifier.text == "var",
                  let binding = node.bindings.first, binding.accessorBlock != nil,
                  let id = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text else {
                return .visitChildren
            }
            let (s, e) = span(node)
            let header = "\(node.attributes.trimmedDescription) \(node.modifiers.trimmedDescription) var \(id)"
            decls.append(SwiftDecl(name: id, startLine: s, endLine: e, header: header, role: .computedProperty))
            return .visitChildren
        }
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

    /// Identifier classification from the surrounding syntax: type positions → `.type`, function
    /// declaration names and call/method callees → `.function`, member accesses → `.property`,
    /// UpperCamelCase → `.type` (Swift convention), otherwise a plain identifier.
    /// True when `node` (an IdentifierType/MemberType) is the `attributeName` of an enclosing
    /// `@Attribute` — SwiftSyntax models attribute names as type nodes, which would otherwise color
    /// `@available`, `@objc`, `@ReducerBuilder` as types.
    private static func isAttributeName(_ node: Syntax) -> Bool {
        var cur = node
        while let p = cur.parent {
            if let attr = p.as(AttributeSyntax.self) { return attr.attributeName.id == cur.id }
            if p.kind == .memberType || p.kind == .identifierType { cur = p; continue }
            return false
        }
        return false
    }

    private static func classifyIdentifier(_ token: TokenSyntax) -> SyntaxCore.TokenKind {
        let parent = token.parent

        if let parent, parent.kind == .identifierType {                           // `: Foo`, `Foo<…>`, `@Foo`
            return isAttributeName(parent) ? .attribute : .type
        }
        if let fn = parent?.as(FunctionDeclSyntax.self), fn.name.id == token.id { return .function }

        if let ref = parent?.as(DeclReferenceExprSyntax.self) {
            let grand = ref.parent
            if let call = grand?.as(FunctionCallExprSyntax.self), call.calledExpression.id == ref.id {
                return .function                                                  // `foo(…)`
            }
            if let member = grand?.as(MemberAccessExprSyntax.self), member.declName.id == ref.id {
                return member.parent?.kind == .functionCallExpr ? .function : .property   // `x.method()` / `x.prop`
            }
        }

        if let first = token.text.first, first.isUppercase { return .type }
        return .identifier
    }
}
