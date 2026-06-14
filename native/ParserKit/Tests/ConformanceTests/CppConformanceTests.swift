import XCTest
import ParserKit
import Oracle

/// Differential conformance for the C++ mode of CHighlighter, against tree-sitter-cpp (vendored;
/// its external scanner works correctly here — verified on classes/namespaces/templates). The valid
/// corpus centers on **raw string literals** `R"delim(…)delim"` (the construct that defeats a flat
/// scanner — bodies hold unbalanced delimiters, lone quotes, `\`, `*/`, even nested-looking raw
/// strings) plus digit separators, char literals, templates, and lambdas. Diagnostics are
/// unterminated string/raw-string/comment only — like C, delimiter-balance is omitted (preprocessor).
final class CppConformanceTests: XCTestCase {

    private let valid = [
        "int main() { return 0; }\n",
        "auto r = R\"(unbalanced ( ( { [ braces and a lone \" quote)\";\n",
        "const char* p = R\"delim(contains )\" and a lone ) not the real end)delim\";\n",
        "std::string s = R\"(a path C:\\\\users\\\\x and a */ token inside)\";\n",
        "auto w = LR\"~(wide raw with )~ near end)~\";\n",
        "auto u = u8R\"(utf8 raw with { unmatched brace )\";\n",
        "int big = 1'000'000 + 0xDE'AD'BE'EF + 0b1010'0101;\n",
        "double d = 3.14'159'265e-10;\n",
        "char a = '('; char b = ')'; char c = '{'; char q = '\\\"';\n",
        "char nl = '\\n'; char z = '\\0'; char bs = '\\\\'; char hx = '\\x41';\n",
        "std::vector<std::pair<int, std::map<int,int>>> v;\n",
        "// line comment continues \\\n still comment\nint after = 0;\n",
        "template<typename T> T add(T a, T b) { return a + b; }\n",
        "void f() { auto g = [](int x){ return x*2; }; (void)g; }\n",
        "int x = (1 + 2) * (3 - foo[bar][baz]);\n",
        "struct S { int operator[](int i) { return i; } int operator()() { return 0; } };\n",
        "auto big2 = R\"cpp(int main(){ return R\"(nested-looking)\"; })cpp\";\n",
        "namespace n { class C { public: void m() {} }; }\n",
    ]

    private let errors = [
        "const char* s = \"unterminated string with ( paren\n",
        "auto r = R\"(never closed raw string at eof",
        "auto r2 = R\"x(closed with wrong delim)y\" at eof",
        "int x = 0; /* unterminated block comment\n",
    ]

    private func ourDiags(_ src: String) -> [Diagnostic] {
        ParserKit.highlight(text: src, language: .cpp).diagnostics
    }

    func testValidCppHasNoErrorEitherWay() {
        for src in valid {
            XCTAssertTrue(ourDiags(src).isEmpty,
                          "we flagged valid C++ \(src.debugDescription) -> \(ourDiags(src).map(\.message))")
            XCTAssertFalse(CppOracle.hasError(src), "tree-sitter flagged valid C++ \(src.debugDescription)")
        }
    }

    func testErrorsAreCaught() {
        for src in errors {
            XCTAssertFalse(ourDiags(src).isEmpty, "we missed a syntax error in \(src.debugDescription)")
            XCTAssertTrue(CppOracle.hasError(src), "tree-sitter unexpectedly accepted \(src.debugDescription)")
        }
    }

    /// Soundness: everything we flag, tree-sitter agrees is an error.
    func testEveryDiagnosticIsARealError() {
        for src in valid + errors where !ourDiags(src).isEmpty {
            XCTAssertTrue(CppOracle.hasError(src), "we flagged C++ tree-sitter accepts: \(src.debugDescription)")
        }
    }
}
