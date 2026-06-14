import Foundation
import SwiftTreeSitter
import TreeSitterJSON

/// tree-sitter JSON, used ONLY by ConformanceTests as a differential oracle for the pure-Swift
/// `JSONParser`. This target is reachable only from the test bundle — it is never linked into the
/// shipped app (enforced by the pre-push nm scan).
public enum JSONOracle {
    private static func parse(_ source: String) -> MutableTree? {
        let parser = Parser()
        try? parser.setLanguage(Language(language: tree_sitter_json()))
        return parser.parse(source)
    }

    /// Whether tree-sitter found any ERROR or MISSING node (i.e. the input is not valid JSON).
    public static func hasError(_ source: String) -> Bool {
        parse(source)?.rootNode?.hasError ?? true
    }

    public static func sExpression(_ source: String) -> String? {
        parse(source)?.rootNode?.sExpressionString
    }
}
