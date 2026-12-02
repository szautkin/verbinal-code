import XCTest
import AppKit
@testable import VerbinalCode

/// C: an assistant finds its way (list_apps, describe_app `app`, search_tools, man, capture_view), and any client is
/// easy to connect (recipes, diagnostics).
@MainActor
final class ToolMapTests: XCTestCase {
    private lazy var server = MCPServer(tools: VerbinalTools.all(model: .shared), agents: AgentConnections())

    private func call(_ tool: String, _ args: [String: Any] = [:]) throws -> (text: String, isError: Bool) {
        let frame = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": args]])
        let reply = try XCTUnwrap(server.handle(frame))
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        let result = try XCTUnwrap(obj["result"] as? [String: Any], "\(obj)")
        let content = result["content"] as? [[String: Any]] ?? []
        return (content.compactMap { $0["text"] as? String }.joined(separator: "\n"), result["isError"] as? Bool ?? false)
    }
    private func json(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    func testEveryToolIsInAKnownAreaAndListAppsCountsThemAll() throws {
        let tools = VerbinalTools.all(model: .shared)
        let keys = Set(VerbinalTools.areas.map(\.key))
        for t in tools { XCTAssertTrue(keys.contains(t.area), "\(t.name) is in no known area (“\(t.area)”)") }
        let areas = try XCTUnwrap(try json(try call("list_apps").text)["areas"] as? [[String: Any]])
        XCTAssertEqual(areas.count, VerbinalTools.areas.count)
        XCTAssertEqual(areas.compactMap { $0["tools"] as? Int }.reduce(0, +), tools.count)
        XCTAssertTrue(areas.allSatisfy { ($0["tools"] as? Int ?? 0) > 0 }, "no empty area")
    }

    func testDescribeAppOpensOneArea() throws {
        let camera = try json(try call("describe_app", ["app": "camera"]).text)
        let names = (camera["tools"] as? [[String: Any]] ?? []).compactMap { $0["tool"] as? String }
        XCTAssertTrue(names.contains("camera_orbit") && names.contains("frame_selection"), "\(names)")
        let wrong = try call("describe_app", ["app": "nope"])
        XCTAssertTrue(wrong.isError && wrong.text.hasPrefix("unknownApp"), wrong.text)
    }

    func testSearchToolsFindsByWhatItDoes() throws {
        let hits = try json(try call("search_tools", ["query": "move files island"]).text)["matches"] as? [[String: Any]] ?? []
        XCTAssertTrue(hits.prefix(3).contains { $0["tool"] as? String == "move_to_island" }, "\(hits)")
        let fly = try json(try call("search_tools", ["query": "fly camera node"]).text)["matches"] as? [[String: Any]] ?? []
        XCTAssertTrue(fly.prefix(5).contains { $0["tool"] as? String == "reveal_node" }, "ranked, not all-or-nothing: \(fly.prefix(5))")
    }

    func testManSaysTheClassAndWhatACallWouldDoNow() throws {
        let edit = try json(try call("man", ["tool": "apply_edit"]).text)
        XCTAssertEqual(edit["class"] as? String, "Overwrite or delete code", "apply_edit's listed kind; a new path resolves to New files")
        if !ChangePermissions.shared.allows(.overwriteCode) {
            XCTAssertTrue((edit["now"] as? String ?? "").contains("waits for the person"), "\(edit["now"] ?? "")")
        }
        let required = ((edit["inputSchema"] as? [String: Any])?["required"] as? [String]) ?? []
        XCTAssertTrue(required.contains("why"))
        let read = try json(try call("man", ["tool": "read_file"]).text)
        XCTAssertEqual(read["now"] as? String, "applies at once")
        XCTAssertTrue(try call("man", ["tool": "no_such"]).isError)
    }

    func testCaptureViewDrawsAWindowItIsAskedFor() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Capture Probe"
        window.contentView = NSView()
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let found = try XCTUnwrap(WindowCapture.window(named: "Capture Probe"))
        let shot = try XCTUnwrap(WindowCapture.png(of: found, maxWidth: 300))
        XCTAssertLessThanOrEqual(shot.width, 300, "scaled to maxWidth")
        XCTAssertGreaterThan(shot.data.count, 100)
        XCTAssertNil(WindowCapture.window(named: "No Such Window"))
    }

    func testRecipesAreWellFormedForEveryClient() {
        let exe = "/Applications/Verbinal Code.app/Contents/MacOS/Verbinal Code"
        let codex = AssistantRecipes.recipe(for: .codex, executable: exe)
        XCTAssertEqual(codex.file, "~/.codex/config.toml")
        XCTAssertTrue(codex.text.hasPrefix("[mcp_servers.verbinal-code]\ncommand = \"\(exe)\"\nargs = [\"mcp\"]"), codex.text)
        for client in AssistantRecipes.Client.allCases where client != .claudeCode && client != .codex {
            let text = AssistantRecipes.recipe(for: client, executable: exe).text
            XCTAssertNotNil(try? JSONSerialization.jsonObject(with: Data(text.utf8)), "\(client.name): valid JSON")
        }
        XCTAssertEqual(AssistantRecipes.claudeCodeCommand(exe),
                       "claude mcp add --transport stdio --scope user verbinal-code -- '\(exe)' 'mcp'")
        XCTAssertEqual(AssistantRecipes.shellSingleQuoted("it's"), "'it'\\''s'")
        XCTAssertTrue(AssistantRecipes.prompt(executable: exe).contains("start_session"))
    }

    func testLeftoverSocketsAreOnlyDeadOnes() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory() + "verbinal-sockets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let live = dir.appendingPathComponent("mcp-\(getpid()).sock").path
        let current = dir.appendingPathComponent("mcp-1.sock").path          // launchd's pid: alive, and named current
        let dead = dir.appendingPathComponent("mcp-999999.sock").path
        for p in [live, current, dead] { FileManager.default.createFile(atPath: p, contents: Data()) }
        XCTAssertEqual(MCPDiagnostics.leftoverSockets(current: current, in: [dir]), [dead])
    }
}
