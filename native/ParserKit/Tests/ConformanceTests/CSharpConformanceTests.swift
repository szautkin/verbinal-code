import XCTest
import ParserKit
import Oracle

/// Differential conformance for the pure-Swift CSharpHighlighter, against tree-sitter-c-sharp
/// (vendored; its scanner works here — verified on classes/properties/verbatim/interpolated/raw
/// strings). The valid corpus is the adversarial review's set centered on the four string forms:
/// verbatim `@"…"` (literal `\`, `""` escape), interpolated `$"…{expr}…"` with nested strings, raw
/// `"""…"""` with lone quotes/braces inside, and `$$"""…"""`. Diagnostics are unterminated-only
/// (preprocessor → no delimiter-balance). SOUNDNESS: everything we flag, tree-sitter agrees.
final class CSharpConformanceTests: XCTestCase {

    private let valid = [
        "class C { void M() { int x = 1; } }\n",
        "var path = @\"C:\\Users\\name\\file.txt\";\n",
        "string s = @\"he said \"\"hello\"\" to me\";\n",
        "string raw = \"\"\"\nThis has \" and { and ( unbalanced ] inside\n\"\"\";\n",
        "string longraw = \"\"\"\"contains \"\"\" three quotes\"\"\"\";\n",
        "var msg = $\"Result is {value} and {obj.Prop}\";\n",
        "var x = $\"{ new[] { 1, 2, 3 }.Length }\";\n",
        "var v = $@\"path {dir}\\sub\\{name}\";\n",
        "var dd = $$\"\"\"literal {{brace}} and hole {value}\"\"\";\n",
        "char a = '}'; char b = '{'; char c = '('; char d = '\"';\n",
        "char q = '\\''; char nl = '\\n'; char u = 'A';\n",
        "string url = \"see http://x/* not a comment */end\";\n",
        "Func<int, int> f = x => x * 2;\n",
        "var list = new List<Dictionary<string, int>>();\n",
        "[Obsolete(\"use { } instead\")] public void Old() { }\n",
        "#region Helpers\nint helper() => 42;\n#endregion\n",
        "var interp = $\"nested {$\"inner {y}\"} done\";\n",
        "string multi = @\"first\nsecond \"\"quoted\"\" line\";\n",
        "var s2 = $\"value {dict[\"key\"]} and {arr[0]}\";\n",
        "var nested = $\"outer {dict[\"k\"]} {$\"inner {y}\"} done\";\n",
        "var single = \"\"\"one-line raw with \" and { } ( ] inside\"\"\";\n",
        "namespace N { public class C { public int P { get; set; } } }\n",
    ]

    private let errors = [
        "var s = \"unterminated string with ( paren\n",
        "var v = @\"unterminated verbatim string at eof",
        "var r = \"\"\"unterminated raw string at eof",
        "var i = $\"unterminated interpolated {expr}\n",
        "int x = 0; /* unterminated block comment\n",
    ]

    private func ourDiags(_ src: String) -> [Diagnostic] {
        ParserKit.highlight(text: src, language: .csharp).diagnostics
    }

    func testValidCSharpHasNoErrorEitherWay() {
        for src in valid {
            XCTAssertTrue(ourDiags(src).isEmpty,
                          "we flagged valid C# \(src.debugDescription) -> \(ourDiags(src).map(\.message))")
            XCTAssertFalse(CSharpOracle.hasError(src), "tree-sitter flagged valid C# \(src.debugDescription)")
        }
    }

    func testErrorsAreCaught() {
        for src in errors {
            XCTAssertFalse(ourDiags(src).isEmpty, "we missed a syntax error in \(src.debugDescription)")
            XCTAssertTrue(CSharpOracle.hasError(src), "tree-sitter unexpectedly accepted \(src.debugDescription)")
        }
    }

    /// Soundness: everything we flag, tree-sitter agrees is an error.
    func testEveryDiagnosticIsARealError() {
        for src in valid + errors where !ourDiags(src).isEmpty {
            XCTAssertTrue(CSharpOracle.hasError(src), "we flagged C# tree-sitter accepts: \(src.debugDescription)")
        }
    }
}
