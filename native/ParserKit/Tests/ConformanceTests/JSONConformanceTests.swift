import XCTest
import ParserKit
import Oracle

/// Differential conformance: the pure-Swift `JSONParser`, validated against the tree-sitter oracle
/// (which lives only in this test bundle). The relationship is a strict SUPERSET — our parser
/// catches every error tree-sitter does, and is additionally stricter on a few RFC-8259 cases that
/// tree-sitter-json deliberately tolerates (leading zeros `01`, trailing dot `1.`), which is the
/// correct behavior for a JSON editor. This proves the Path-A architecture end-to-end on JSON.
final class JSONConformanceTests: XCTestCase {

    private let validRFC = [
        "{}", "[]", "{\"a\":1}", "[1,2,3]", "\"hi\"", "true", "false", "null", "0", "123", "-1.5e3",
        "1E10", "-0", "{\"a\":1,\"b\":[true,null,{}]}", "  {\n  \"x\": \"y\"\n}\n",
        "[{\"k\":[1,2,{\"n\":null}]}]", "\"a \\\" b\"", "1.25",
    ]
    private let invalid = [
        "{", "}", "[1,2", "{\"a\":}", "{\"a\" 1}", "[1,]", "{\"a\":1,}",
        "01", "1.", "1e", "1e+", "tru", "nul", "{\"a\":1 \"b\":2}", "[1 2]", "@", "{'a':1}",
    ]

    private func oursErrors(_ json: String) -> Bool {
        !ParserKit.highlight(text: json, language: .json).diagnostics.isEmpty
    }

    func testValidJSONHasNoErrorEitherWay() {
        for json in validRFC {
            XCTAssertFalse(oursErrors(json), "we flagged valid JSON \(json.debugDescription)")
            XCTAssertFalse(JSONOracle.hasError(json), "tree-sitter flagged valid JSON \(json.debugDescription)")
        }
    }

    func testInvalidJSONIsCaught() {
        for json in invalid {
            XCTAssertTrue(oursErrors(json), "we missed invalid JSON \(json.debugDescription)")
        }
    }

    /// Superset invariant: every error tree-sitter detects, we detect too (we never miss one).
    func testWeCatchEveryTreeSitterError() {
        for json in validRFC + invalid where JSONOracle.hasError(json) {
            XCTAssertTrue(oursErrors(json), "tree-sitter found an error we missed in \(json.debugDescription)")
        }
    }
}
