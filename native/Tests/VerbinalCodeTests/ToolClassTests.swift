import XCTest
@testable import VerbinalCode

/// B: every tool says what it does — and the server lists each change with the `why` it needs.
@MainActor
final class ToolClassTests: XCTestCase {

    /// Like Verbinal's AgentToolCatalogParityTests: a tool without a class fails here, both ways.
    func testEveryToolHasAClassAndEveryClassNamesATool() {
        let names = Set(VerbinalTools.all(model: .shared).map(\.name))
        let unclassified = names.filter { ToolClass.of($0) == nil }.sorted()
        XCTAssertTrue(unclassified.isEmpty, "give these a ToolClass: \(unclassified)")
        let stale = Set(ToolClass.table.keys).subtracting(names).sorted()
        XCTAssertTrue(stale.isEmpty, "ToolClass names tools that do not exist: \(stale)")
    }

    func testWhatRemovesOrResetsIsDestructiveAndReadsChangeNothing() {
        for tool in ["delete_note", "delete_group", "delete_slab", "reset_layout", "reset_plates", "reset_legend"] {
            XCTAssertEqual(ToolClass.of(tool), .destructive, tool)
        }
        for tool in ["read_file", "get_current_view", "list_files", "capture_scene", "get_session_log"] {
            XCTAssertEqual(ToolClass.of(tool), .read, tool)
            XCTAssertFalse(ToolClass.of(tool)!.proposesChange)
        }
    }

    func testTheListingAsksEveryChangeForAWhy() {
        let tools = VerbinalTools.all(model: .shared)
        for tool in tools {
            let listed = MCPServer.listing(tool)
            let schema = listed["inputSchema"] as? [String: Any] ?? [:]
            let required = schema["required"] as? [String] ?? []
            let hasWhy = (schema["properties"] as? [String: Any])?["why"] != nil
            if ToolClass.of(tool.name)?.proposesChange == true {
                XCTAssertTrue(hasWhy && required.contains("why"), "\(tool.name) lists a required `why`")
                XCTAssertTrue((listed["description"] as? String ?? "").contains("Needs `why`"), tool.name)
            } else {
                XCTAssertFalse(hasWhy, "\(tool.name) is not a change: no `why`")
            }
        }
    }

    func testPermissionsDefaultAndRestore() {
        let p = ChangePermissions(defaults: UserDefaults(suiteName: "perm-\(UUID().uuidString)")!)
        XCTAssertTrue(p.allows(.layout)); XCTAssertTrue(p.allows(.notesMarks))
        XCTAssertFalse(p.allows(.editCode)); XCTAssertFalse(p.allows(.projects))
        XCTAssertTrue(p.isDefault)
        p.set(.editCode, allowed: true)
        XCTAssertTrue(p.appliesAtOnce(.change(.editCode)))
        XCTAssertFalse(p.appliesAtOnce(.destructive), "never settable")
        XCTAssertFalse(p.isDefault)
        p.restoreDefaults()
        XCTAssertFalse(p.allows(.editCode))
    }
}
