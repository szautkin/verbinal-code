import XCTest
@testable import VerbinalCode

/// J1 of dev_info/verbinal-tools-parity-plan.md: a tool that could not do what was asked answers isError — the
/// assistant and the session log see a failure, not text that reads like success.
@MainActor
final class ToolOutcomeTests: XCTestCase {

    func testTheMarkIsReadOnceAndNeverShown() {
        let failed = ToolOutcome.fail("no such note: n1")
        XCTAssertTrue(ToolOutcome.isFailure(failed))
        XCTAssertEqual(ToolOutcome.message(failed), "no such note: n1")
        XCTAssertFalse(ToolOutcome.isFailure("deleted n1"))
        XCTAssertEqual(ToolOutcome.message("deleted n1"), "deleted n1")
        XCTAssertTrue(ToolOutcome.isFailure(ToolOutcome.classify("move failed: no such function")), "the model's own refactor failures")
        XCTAssertFalse(ToolOutcome.isFailure(ToolOutcome.classify("moved parse() to b.swift")))
    }

    private func call(_ server: MCPServer, _ tool: String, _ args: [String: Any]) throws -> (text: String, isError: Bool) {
        let frame = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": args]])
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(server.handle(frame))) as? [String: Any])
        let result = try XCTUnwrap(obj["result"] as? [String: Any], "\(obj)")
        return ((result["content"] as? [[String: Any]])?.first?["text"] as? String ?? "", result["isError"] as? Bool ?? false)
    }

    func testRealToolsFailAsErrorsAndSucceedAsAnswers() throws {
        let server = MCPServer(tools: VerbinalTools.all(model: .shared), agents: AgentConnections())
        for (tool, args, words) in [
            ("set_panel_tab", ["tab": "nowhere"], "unknown tab nowhere"),
            ("set_background", ["style": "plaid"], "unknown background: plaid"),
            ("delete_note", ["id": "no-such-note"], "no such note: no-such-note"),
            ("get_commit", ["sha": "0000000"], ""),
        ] as [(String, [String: Any], String)] {
            let r = try call(server, tool, args)
            XCTAssertTrue(r.isError, "\(tool) \(args) should fail: \(r.text)")
            XCTAssertFalse(r.text.contains(ToolOutcome.failureMark), "the mark never reaches the assistant")
            if !words.isEmpty { XCTAssertTrue(r.text.hasPrefix(words), r.text) }
        }
        let ok = try call(server, "set_panel_tab", ["tab": "files"])
        XCTAssertFalse(ok.isError, ok.text)
    }

    /// No broken windows: failure wording in AppActions always goes through `fail(_:)`.
    func testNoFailureWordingEscapesUnmarked() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/VerbinalCode/MCP/AppActions.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let unmarked = try NSRegularExpression(pattern: #"return "(unknown|no such|missing|could not|cannot read|write failed|save failed|no repo|path escapes|move would fail|extract would fail)"#)
        let hits = unmarked.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m -> String? in
            Range(m.range, in: text).map { String(text[$0]) }
        }
        XCTAssertTrue(hits.isEmpty, "wrap these in fail(…): \(hits)")
    }
}
