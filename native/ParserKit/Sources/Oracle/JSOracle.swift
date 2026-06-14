import Foundation
import SwiftTreeSitter
import TreeSitterJavaScript

/// tree-sitter JavaScript — the differential oracle for the pure-Swift JS/TS lexer's diagnostics.
/// Used only by ConformanceTests; never linked into the app. (JS grammar; valid TS-specific syntax
/// can read as an error here, so use it only on `.js`/`.jsx`.)
public enum JSOracle {
    private static func parse(_ source: String) -> MutableTree? {
        let parser = Parser()
        try? parser.setLanguage(Language(language: tree_sitter_javascript()))
        return parser.parse(source)
    }
    public static func hasError(_ source: String) -> Bool {
        parse(source)?.rootNode?.hasError ?? true
    }
    public static func sExpression(_ source: String) -> String? {
        parse(source)?.rootNode?.sExpressionString
    }
}
