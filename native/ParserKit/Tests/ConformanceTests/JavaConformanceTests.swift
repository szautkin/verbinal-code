import XCTest
import ParserKit
import Oracle

/// Differential conformance for the pure-Swift Java lexer's diagnostics, against tree-sitter-java
/// (vendored, test-only). SOUNDNESS relationship, same as JS/Python: the diagnostics we ship
/// (unbalanced delimiters, unterminated strings/chars/text-blocks/block-comments) are hard syntax
/// errors, and we never flag valid Java. The valid corpus includes the constructs that could trip a
/// flat scan — text blocks, char literals, generics, annotations, escapes.
final class JavaConformanceTests: XCTestCase {

    private let valid = [
        "class A {}\n",
        "public class Main {\n    public static void main(String[] args) {\n        System.out.println(\"hi\");\n    }\n}\n",
        "int[] xs = {1, 2, 3};\n",
        "var s = \"a string with ( and { and } inside\";\n",
        "char c = '}';\n",                                       // a brace inside a char literal
        "char q = '\\'';\n",                                     // escaped quote char literal
        "String esc = \"line with \\\" quote and \\\\ slash\";\n",
        "List<Map<String, Integer>> m = new ArrayList<>();\n",   // nested generics (angle brackets aren't delimiters)
        "@Override\npublic String toString() { return \"x\"; }\n",
        "String text = \"\"\"\n    a Java text block\n    with } and ( inside\n    \"\"\";\n",   // text block
        "String esc = \"\"\"\n    has \\\"\"\" an escaped triple quote inside\n    \"\"\";\n",      // \\\"\"\" must not close the block
        "// a // comment with ) unbalanced\nint x = 1;\n",
        "/* block } comment ( */\nint y = 2;\n",
        "boolean b = (1 < 2) && (3 > 2);\n",                     // relational ops, not brackets
    ]

    private let errors = [
        "class A {\n",                                           // unclosed brace
        "void f() { return (1 + 2; }\n",                         // unbalanced paren
        "int[] a = {1, 2, 3;\n",                                 // unclosed brace
        "String s = \"unterminated\n",                           // unterminated string (newline)
        "char c = 'x\n",                                         // unterminated char
        "int x = 1; /* unterminated block comment\n",            // unterminated comment (EOF)
        "String t = \"\"\"\nunterminated text block\n",          // unterminated text block (EOF)
    ]

    private func ourDiags(_ src: String) -> [Diagnostic] {
        ParserKit.highlight(text: src, language: .java).diagnostics
    }

    func testValidJavaHasNoErrorEitherWay() {
        for src in valid {
            XCTAssertTrue(ourDiags(src).isEmpty,
                          "we flagged valid Java \(src.debugDescription) -> \(ourDiags(src).map(\.message))")
            XCTAssertFalse(JavaOracle.hasError(src), "tree-sitter flagged valid Java \(src.debugDescription)")
        }
    }

    func testErrorsAreCaught() {
        for src in errors {
            XCTAssertFalse(ourDiags(src).isEmpty, "we missed a syntax error in \(src.debugDescription)")
            XCTAssertTrue(JavaOracle.hasError(src), "tree-sitter unexpectedly accepted \(src.debugDescription)")
        }
    }

    /// Soundness: everything we flag, tree-sitter agrees is an error.
    func testEveryDiagnosticIsARealError() {
        for src in valid + errors where !ourDiags(src).isEmpty {
            XCTAssertTrue(JavaOracle.hasError(src), "we flagged Java tree-sitter accepts: \(src.debugDescription)")
        }
    }
}
