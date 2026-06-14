import XCTest
@testable import ParserKit

final class JSONParserTests: XCTestCase {

    private func kind(of substring: String, in source: String) -> TokenKind? {
        let r = (source as NSString).range(of: substring)
        guard r.location != NSNotFound else { return nil }
        return ParserKit.highlight(text: source, language: .json).tokens.first { NSLocationInRange(r.location, $0.range) }?.kind
    }

    func testHighlightKinds() {
        let src = "{\"name\": \"v\", \"n\": 42, \"ok\": true, \"x\": null}"
        XCTAssertEqual(kind(of: "\"name\"", in: src), .property)    // key
        XCTAssertEqual(kind(of: "\"v\"", in: src), .string)         // string value
        XCTAssertEqual(kind(of: "42", in: src), .number)
        XCTAssertEqual(kind(of: "true", in: src), .constant)
        XCTAssertEqual(kind(of: "null", in: src), .constant)
    }

    func testValidJSONHasNoDiagnostics() {
        for json in ["{}", "[]", "{\"a\":[1,2,{\"b\":null}]}", "-3.14e2", "\"hi\"", "true"] {
            XCTAssertTrue(ParserKit.highlight(text: json, language: .json).diagnostics.isEmpty, "\(json) should be valid")
        }
    }

    func testMalformedJSONHasDiagnostics() {
        for json in ["{", "[1,2", "{\"a\":}", "{\"a\" 1}", "01", "1.", "tru", "{\"a\":1,}"] {
            XCTAssertFalse(ParserKit.highlight(text: json, language: .json).diagnostics.isEmpty, "\(json) should error")
        }
    }

    func testNoOutOfBoundsOnTruncated() {
        for json in ["{\"a\":", "[", "\"unterminated", "{\"k\":\"v"] {
            let len = (json as NSString).length
            for t in ParserKit.highlight(text: json, language: .json).tokens {
                XCTAssertLessThanOrEqual(NSMaxRange(t.range), len)
            }
        }
    }
}
