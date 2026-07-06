import XCTest
import Foundation
@testable import VerbinalCode

/// The Claude-config auto-merge must register our entry without disturbing anything else.
final class MCPIntegrationTests: XCTestCase {

    func testMergeIntoEmptyConfig() {
        let root = MCPIntegrationService.mergedRoot(existing: nil, helperPath: "/bin/verbinal")
        let entry = (root["mcpServers"] as? [String: Any])?[MCPIntegrationService.serverKey] as? [String: Any]
        XCTAssertEqual(entry?["command"] as? String, "/bin/verbinal")
        XCTAssertEqual(entry?["args"] as? [String], ["mcp"])
    }

    func testMergePreservesOtherServersAndKeys() {
        let existing: [String: Any] = [
            "globalSetting": true,
            "mcpServers": [
                "some-other-server": ["command": "/usr/bin/other", "args": ["x"]],
                "verbinal-code": ["command": "/old/path", "args": ["mcp"], "env": ["A": "B"]]
            ]
        ]
        let root = MCPIntegrationService.mergedRoot(existing: existing, helperPath: "/new/verbinal")
        // Other top-level keys + other servers untouched.
        XCTAssertEqual(root["globalSetting"] as? Bool, true)
        let servers = root["mcpServers"] as? [String: Any]
        let other = servers?["some-other-server"] as? [String: Any]
        XCTAssertEqual(other?["command"] as? String, "/usr/bin/other", "an unrelated server's command survives the merge unchanged")
        XCTAssertEqual(other?["args"] as? [String], ["x"], "an unrelated server's args survive unchanged")
        // Our entry's command updated; pre-existing non-command field (env) preserved.
        let mine = servers?["verbinal-code"] as? [String: Any]
        XCTAssertEqual(mine?["command"] as? String, "/new/verbinal")
        XCTAssertEqual((mine?["env"] as? [String: String])?["A"], "B")
    }
}
