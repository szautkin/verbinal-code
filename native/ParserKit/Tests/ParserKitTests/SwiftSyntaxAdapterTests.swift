import XCTest
@testable import ParserKit

final class SwiftSyntaxAdapterTests: XCTestCase {

    /// The kind of the token covering `substring`'s first occurrence (nil if none).
    private func kind(of substring: String, in source: String) -> TokenKind? {
        let r = (source as NSString).range(of: substring)
        guard r.location != NSNotFound else { return nil }
        let tokens = ParserKit.highlight(text: source, language: .swift).tokens
        return tokens.first { NSLocationInRange(r.location, $0.range) }?.kind
    }

    func testSwiftTokenKinds() {
        let src = """
        // a comment
        func greet(name: String) -> Int {
            let n = 42
            return n
        }
        """
        XCTAssertEqual(kind(of: "func", in: src), .keyword)
        XCTAssertEqual(kind(of: "String", in: src), .type)
        XCTAssertEqual(kind(of: "Int", in: src), .type)
        XCTAssertEqual(kind(of: "42", in: src), .number)
        XCTAssertEqual(kind(of: "// a comment", in: src), .comment)
        XCTAssertEqual(kind(of: "return", in: src), .keyword)
    }

    func testStringTokenIsString() {
        XCTAssertEqual(kind(of: "hi", in: #"let s = "hi""#), .string)
    }

    func testAttributeNamesAreAttributes() {
        // SwiftSyntax models attribute names as type nodes; they must color as attributes, not types.
        XCTAssertEqual(kind(of: "available", in: "@available(*, deprecated)\nfunc f() {}"), .attribute)
        XCTAssertEqual(kind(of: "objc", in: "@objc func f() {}"), .attribute)
        XCTAssertEqual(kind(of: "MainActor", in: "@MainActor\nclass C {}"), .attribute)
        XCTAssertEqual(kind(of: "Foo", in: "let x: Foo = y"), .type)   // a real type position stays .type
    }

    func testFunctionAndMemberClassification() {
        let src = """
        func declName() {}
        called()
        obj.propName
        obj.methodName()
        """
        XCTAssertEqual(kind(of: "declName", in: src), .function)     // declaration name
        XCTAssertEqual(kind(of: "called", in: src), .function)       // call callee
        XCTAssertEqual(kind(of: "methodName", in: src), .function)   // method call
        XCTAssertEqual(kind(of: "propName", in: src), .property)     // member property
        XCTAssertEqual(kind(of: "obj", in: src), .identifier)        // base stays a plain identifier
    }

    func testTokensSortedNonOverlappingInBounds() {
        let src = "let x = \"hi\" // tail\nfunc f() {}\n"
        let tokens = ParserKit.highlight(text: src, language: .swift).tokens
            .sorted { $0.range.location < $1.range.location }
        let len = (src as NSString).length
        for t in tokens {
            XCTAssertGreaterThanOrEqual(t.range.location, 0)
            XCTAssertLessThanOrEqual(NSMaxRange(t.range), len)
        }
        for i in 1..<max(1, tokens.count) {
            XCTAssertGreaterThanOrEqual(tokens[i].range.location, NSMaxRange(tokens[i - 1].range),
                                        "token spans must not overlap")
        }
    }

    func testDiagnosticsForSyntaxError() {
        let bad = "func f( {\n  return\n}\n"          // malformed parameter list
        let diags = ParserKit.highlight(text: bad, language: .swift).diagnostics
        XCTAssertFalse(diags.isEmpty, "a syntax error must produce a diagnostic")
        XCTAssertTrue(diags.allSatisfy { $0.severity == .error })
        XCTAssertTrue(diags.allSatisfy { !$0.message.isEmpty })
        XCTAssertTrue(diags.allSatisfy { $0.line >= 1 })
    }

    func testNoDiagnosticsForValidSwift() {
        let good = "func f() -> Int { return 1 }\n"
        XCTAssertTrue(ParserKit.highlight(text: good, language: .swift).diagnostics.isEmpty)
    }

    // The multibyte guard: an emoji (4 UTF-8 bytes, 2 UTF-16 units) before later tokens must not
    // shift their ranges — proves the byte→UTF-16 conversion (ByteUTF16Map).
    func testMultibyteOffsetsStayAligned() {
        let src = "let a = 1 // 🎈 balloon\nlet n = 7\n"
        XCTAssertEqual(kind(of: "7", in: src), .number)
        let len = (src as NSString).length
        for t in ParserKit.highlight(text: src, language: .swift).tokens {
            XCTAssertLessThanOrEqual(NSMaxRange(t.range), len, "a span ran past the UTF-16 length")
        }
    }
}
