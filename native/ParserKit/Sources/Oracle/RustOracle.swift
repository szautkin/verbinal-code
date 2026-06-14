import Foundation
import SwiftTreeSitter
import TreeSitterRust
public enum RustOracle {
    private static func parse(_ s: String) -> MutableTree? {
        let p = Parser(); try? p.setLanguage(Language(language: tree_sitter_rust())); return p.parse(s)
    }
    public static func hasError(_ s: String) -> Bool { parse(s)?.rootNode?.hasError ?? true }
    public static func sExpression(_ s: String) -> String? { parse(s)?.rootNode?.sExpressionString }
}
