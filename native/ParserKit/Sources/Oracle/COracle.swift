import Foundation
import SwiftTreeSitter
import TreeSitterC

/// tree-sitter C — the differential oracle for the pure-Swift CHighlighter's diagnostics.
/// Used only by ConformanceTests; never linked into the app.
public enum COracle {
    private static func parse(_ source: String) -> MutableTree? {
        let parser = Parser()
        try? parser.setLanguage(Language(language: tree_sitter_c()))
        return parser.parse(source)
    }
    public static func hasError(_ source: String) -> Bool {
        parse(source)?.rootNode?.hasError ?? true
    }
    public static func sExpression(_ source: String) -> String? {
        parse(source)?.rootNode?.sExpressionString
    }
}
