import Foundation
@_exported import SyntaxCore
import SwiftSyntaxAdapter

/// The public seam: produce highlight tokens + diagnostics for a source string. Dispatches by
/// language to the best available backend — Swift → SwiftSyntax (Phase 1); JS/TS/Python → a
/// pure-Swift lexer (Phase 2) then the table-driven engine (Phase 3). The editor depends only on
/// this entry point, so backends graduate per language without any caller change.
public enum ParserKit {

    /// Highlight `text` as `language`. `range` is an optional incremental hint a backend may widen
    /// or ignore. Returns `.empty` for languages without a backend yet (plain monospace).
    public static func highlight(text: String, language: Language, range: NSRange? = nil) -> HighlightResult {
        switch language {
        case .swift:
            return SwiftSyntaxAdapter.highlight(text)
        case .javascript, .typescript, .jsx, .tsx:
            return LexerHighlighter(grammar: .javascript).highlight(text)
        case .python:
            return PythonHighlighter.highlight(text)
        case .java:
            return LexerHighlighter(grammar: .java).highlight(text)
        case .go:
            return LexerHighlighter(grammar: .go).highlight(text)
        case .kotlin:
            return KotlinHighlighter.highlight(text)
        case .c:
            return CHighlighter.highlight(text)
        case .cpp:
            return CHighlighter.highlight(text, cpp: true)
        case .rust:
            return RustHighlighter.highlight(text)
        case .csharp:
            return CSharpHighlighter.highlight(text)
        case .json:
            return JSONParser.highlight(text)
        case .toml:
            return TomlHighlighter.highlight(text)
        case .ini:
            return IniHighlighter.highlight(text)
        case .dockerfile:
            return DockerfileHighlighter.highlight(text)
        case .yaml:
            return YamlHighlighter.highlight(text)
        case .shell:
            return ShellHighlighter.highlight(text)
        case .css:
            return CssHighlighter.highlight(text)
        case .html:
            return HtmlHighlighter.highlight(text)
        case .php:
            return PhpHighlighter.highlight(text)
        case .ruby:
            return RubyHighlighter.highlight(text)
        case .markdown:
            return MarkdownHighlighter.highlight(text)
        case .plain:
            return .empty
        }
    }

    /// Convenience: detect the language from a path, then highlight.
    public static func highlight(text: String, path: String, range: NSRange? = nil) -> HighlightResult {
        highlight(text: text, language: Language.detect(path: path), range: range)
    }

    /// Accurate Swift function-like declarations (for the 3D board's glyph spans), via SwiftSyntax.
    public static func swiftDecls(_ source: String) -> [SwiftDecl] {
        SwiftSyntaxAdapter.swiftDecls(source)
    }
}
