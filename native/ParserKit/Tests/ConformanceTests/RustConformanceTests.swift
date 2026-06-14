import XCTest
import ParserKit
import Oracle

/// Differential conformance for the pure-Swift RustHighlighter, against tree-sitter-rust (vendored;
/// its scanner works correctly here — verified on lifetimes/raw-strings/generics/impls). The valid
/// corpus is the adversarial review's set: lifetimes/labels next to char literals and brackets, raw
/// strings holding unbalanced delimiters and quotes (with `#` counts), byte/C strings and chars,
/// nested comments. Rust has no preprocessor, so it gets FULL delimiter-balance diagnostics —
/// SOUNDNESS: everything we flag, tree-sitter agrees is an error; we never flag valid Rust.
final class RustConformanceTests: XCTestCase {

    private let valid = [
        "fn main() { let x = 5; println!(\"{}\", x); }\n",
        "let s: &'static str = \"hi\";\n",
        "struct Ref<'a, 'b> { x: &'a i32, y: &'b mut u32 }\n",
        "'outer: for i in 0..10 { for j in 0..10 { if i + j > 5 { break 'outer; } } }\n",
        "let raw = r#\"he said \"hello\" and used { [ ( unbalanced\"#;\n",
        "let nested = r##\"contains \"# inside\"##;\n",
        "let bytes = br\"C:\\path\\no\\escapes\";\n",
        "let c = c\"a c string\";\n",
        "let ch = '}'; let op = '{'; let p = ')'; let br = ']';\n",
        "let q = '\\''; let bs = '\\\\'; let nl = '\\n'; let u = '\\u{1F600}';\n",
        "let b = b'x'; let bn = b'\\n';\n",
        "/* outer /* nested */ still in comment { [ ( */ let ok = 1;\n",
        "let v: Vec<HashMap<String, Vec<i32>>> = Vec::new();\n",
        "let t = foo::<u32>(); let m = Map::<K, V>::new();\n",
        "macro_rules! m { ($x:expr) => { $x + 1 }; }\n",
        "let s = \"a string with a ' apostrophe and } brace\";\n",
        "#[derive(Debug, Clone)] pub struct Point { x: f64, y: f64 }\n",
        "impl<'a> Trait for Type<'a> where 'a: 'static { fn f(&'a self) {} }\n",
        "fn f<'a>() { let c = '}'; let r: &'a u8 = &0; }\n",
        "let s = r#\"unbalanced { [ ( and a \" quote\"#;\n",
        "let b = br#\"raw \"bytes\" path C:\\no\\escapes\"#;\n",
        "fn id<'a>(x: &'a i32) -> &'a i32 { x }\n",
        "'a: loop { 'b: loop { break 'a; } }\n",
    ]

    // Note: a malformed char like `let c = 'a;` is NOT in this list — `'a` is indistinguishable
    // from a lifetime to a lexer, so we treat it as a lifetime (lifetimes are pervasive; avoiding a
    // false positive on them matters more than catching this rare malformed char).
    private let errors = [
        "let s = \"unterminated string at eof",
        "let r = r#\"unterminated raw at eof",
        "fn f() { let x = (1 + 2;\n}\n",                                   // unbalanced paren
        "let arr = [1, 2, 3;\n",                                          // unclosed bracket
        "fn main() {\n",                                                   // unclosed brace
        "/* unterminated /* nested block comment\nlet x = 1;\n",
    ]

    private func ourDiags(_ src: String) -> [Diagnostic] {
        ParserKit.highlight(text: src, language: .rust).diagnostics
    }

    func testValidRustHasNoErrorEitherWay() {
        for src in valid {
            XCTAssertTrue(ourDiags(src).isEmpty,
                          "we flagged valid Rust \(src.debugDescription) -> \(ourDiags(src).map(\.message))")
            XCTAssertFalse(RustOracle.hasError(src), "tree-sitter flagged valid Rust \(src.debugDescription)")
        }
    }

    func testErrorsAreCaught() {
        for src in errors {
            XCTAssertFalse(ourDiags(src).isEmpty, "we missed a syntax error in \(src.debugDescription)")
            XCTAssertTrue(RustOracle.hasError(src), "tree-sitter unexpectedly accepted \(src.debugDescription)")
        }
    }

    /// Soundness: everything we flag, tree-sitter agrees is an error.
    func testEveryDiagnosticIsARealError() {
        for src in valid + errors where !ourDiags(src).isEmpty {
            XCTAssertTrue(RustOracle.hasError(src), "we flagged Rust tree-sitter accepts: \(src.debugDescription)")
        }
    }
}
