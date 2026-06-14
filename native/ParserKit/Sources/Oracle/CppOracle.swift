import Foundation
import SwiftTreeSitter
import TreeSitterCpp

/// tree-sitter C++ — the differential oracle for the C++ mode of CHighlighter. Its external scanner
/// works correctly under this runtime (verified on classes/namespaces/templates/raw strings), so it
/// is a reliable oracle. Used only by ConformanceTests; never linked into the app.
public enum CppOracle {
    private static func parse(_ source: String) -> MutableTree? {
        let parser = Parser()
        try? parser.setLanguage(Language(language: tree_sitter_cpp()))
        return parser.parse(source)
    }
    public static func hasError(_ source: String) -> Bool {
        parse(source)?.rootNode?.hasError ?? true
    }
    public static func sExpression(_ source: String) -> String? {
        parse(source)?.rootNode?.sExpressionString
    }
}
