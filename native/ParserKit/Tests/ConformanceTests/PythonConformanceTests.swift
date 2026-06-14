import XCTest
import ParserKit
import Oracle

/// Differential conformance for the pure-Swift Python checker. Unlike JSON (a full parser, a strict
/// SUPERSET of tree-sitter), the Python checker reports a deliberately CONSERVATIVE subset of errors
/// — unbalanced delimiters and compound statements missing their `:`. So the validated relationship
/// is SOUNDNESS (the subset direction): everything we flag is a real error tree-sitter agrees with,
/// and we never flag valid Python. Proven on tricky valid code (PEP-701 nested f-strings,
/// async-as-identifier, decorators, triple-quotes) and on the two error classes we target.
final class PythonConformanceTests: XCTestCase {

    /// Mainstream valid Python, including constructs that defeat a naive scanner. Neither we nor
    /// tree-sitter (0.25, Python-3.13 grammar) should report an error.
    private let valid = [
        "x = 1\n",
        "def f(a, b):\n    return a + b\n",
        "class C(Base):\n    pass\n",
        "if x:\n    pass\nelif y:\n    pass\nelse:\n    pass\n",
        "for i in range(10):\n    print(i)\n",
        "with open('f') as fh:\n    data = fh.read()\n",
        "try:\n    go()\nexcept ValueError:\n    pass\nfinally:\n    done()\n",
        "async def g():\n    await h()\n",
        "@decorator\ndef d():\n    pass\n",
        "@mod.deco(arg)\nclass K:\n    pass\n",
        "s = f\"{a}\" + f'{b}'\n",
        "s = f\"{f\"{x}\"}\"\n",                                  // PEP 701 same-quote nesting
        "s = f\"\"\"multi {line}\nstuff\"\"\"\n",
        "r = r\"\\d+\\s\"\n",
        "b = b'\\x00bytes'\n",
        "d = {'a': 1, 'b': [2, 3], 'c': (4,)}\n",
        "x = a if cond else b\n",                               // 'else' inside an expression
        "f = lambda x: x + 1\n",
        "async = 1\nawait_thing = async + 2\n",                 // async/await as identifiers (legacy)
        "result = (\n    a +\n    b\n)\n",                      // implicit line continuation
        "total = x + \\\n    y\n",                             // explicit line continuation
        "nums = [\n  1,\n  2,\n]\n",
        "match command:\n    case 'go':\n        run()\n",      // match/case (soft keywords)
        "matched = re.match(p, s)\n",                          // 'match'-like name as an identifier
        "def h() -> Dict[str, int]:\n    return {}\n",
        "print('text with : colon and ( paren')\n",            // delimiters/colon inside a string
        "# comment with ( unbalanced\nok = 1\n",
        "data = {\n    'key': func(a, [1, 2], {3: 4}),\n}\n",
    ]

    /// Bleeding-edge valid syntax the resolved grammar may not model yet (PEP 750 t-strings, 3.14).
    /// We only assert WE don't flag it — tree-sitter is not a reliable oracle here.
    private let validUsOnly = [
        "t = t\"template {value}\"\n",
        "t = t\"{f\"{nested}\"}\"\n",
    ]

    /// Compound statements missing `:` — we must catch these, and tree-sitter must agree.
    private let missingColon = [
        "def f()\n    pass\n",
        "class C\n    pass\n",
        "if x\n    pass\n",
        "for i in range(3)\n    pass\n",
        "while True\n    pass\n",
        "with open('f') as fh\n    pass\n",
        "async def g()\n    pass\n",
    ]

    /// Unbalanced delimiters — we must catch these, and tree-sitter must agree.
    private let unbalanced = [
        "x = (1 + 2\n",
        "y = [1, 2, 3\n",
        "d = {'a': 1\n",
        "z = foo(bar(1)\n",
        "w = a)\n",
        "v = ]\n",
    ]

    /// Unterminated string literals — we must catch these, and tree-sitter must agree.
    private let unterminated = [
        "s = \"abc\n",
        "s = 'abc\n",
        "s = f\"abc {x}\n",
        "s = \"\"\"abc\n",          // triple, EOF
        "s = f'''abc {x}\n",       // triple f-string, EOF
    ]

    private func ourDiags(_ src: String) -> [Diagnostic] {
        ParserKit.highlight(text: src, language: .python).diagnostics
    }

    func testValidPythonHasNoErrorEitherWay() {
        for src in valid {
            XCTAssertTrue(ourDiags(src).isEmpty,
                          "we flagged valid Python \(src.debugDescription) -> \(ourDiags(src).map(\.message))")
            XCTAssertFalse(PythonOracle.hasError(src), "tree-sitter flagged valid Python \(src.debugDescription)")
        }
    }

    func testBleedingEdgeValidNotFlaggedByUs() {
        for src in validUsOnly {
            XCTAssertTrue(ourDiags(src).isEmpty,
                          "we flagged valid Python \(src.debugDescription) -> \(ourDiags(src).map(\.message))")
        }
    }

    func testMissingColonIsCaught() {
        for src in missingColon {
            XCTAssertTrue(ourDiags(src).contains { $0.message.contains(":") },
                          "we missed a missing colon in \(src.debugDescription)")
            XCTAssertTrue(PythonOracle.hasError(src), "tree-sitter unexpectedly accepted \(src.debugDescription)")
        }
    }

    func testUnbalancedDelimitersAreCaught() {
        for src in unbalanced {
            XCTAssertFalse(ourDiags(src).isEmpty, "we missed unbalanced delimiters in \(src.debugDescription)")
            XCTAssertTrue(PythonOracle.hasError(src), "tree-sitter unexpectedly accepted \(src.debugDescription)")
        }
    }

    func testUnterminatedStringsAreCaught() {
        for src in unterminated {
            XCTAssertTrue(ourDiags(src).contains { $0.message.contains("unterminated") },
                          "we missed an unterminated string in \(src.debugDescription)")
            XCTAssertTrue(PythonOracle.hasError(src), "tree-sitter unexpectedly accepted \(src.debugDescription)")
        }
    }

    /// Soundness (the subset direction): everything we flag, tree-sitter agrees is an error. We never
    /// emit a diagnostic on code tree-sitter considers valid → no false positives, by construction.
    func testEveryDiagnosticIsARealError() {
        for src in valid + missingColon + unbalanced + unterminated where !ourDiags(src).isEmpty {
            XCTAssertTrue(PythonOracle.hasError(src), "we flagged code tree-sitter accepts: \(src.debugDescription)")
        }
    }
}
