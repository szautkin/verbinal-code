import Foundation
import SwiftTreeSitter
import TreeSitterCSharp
public enum CSharpOracle {
    private static func parse(_ s: String) -> MutableTree? {
        let p = Parser(); try? p.setLanguage(Language(language: tree_sitter_c_sharp())); return p.parse(s)
    }
    public static func hasError(_ s: String) -> Bool { parse(s)?.rootNode?.hasError ?? true }
    public static func sExpression(_ s: String) -> String? { parse(s)?.rootNode?.sExpressionString }
}
