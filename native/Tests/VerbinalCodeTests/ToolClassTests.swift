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

    func testWhatRemovesIsDestructiveAndReadsChangeNothing() {
        for tool in ["delete_note", "delete_group", "delete_slab", "clear_spray"] { XCTAssertEqual(ToolClass.of(tool), .change(.removeNotesMarks), tool) }
        for tool in ["reset_layout", "reset_plates", "reset_legend"] { XCTAssertEqual(ToolClass.of(tool), .change(.everythingAtOnce), tool) }
        for tool in ["delete_note", "reset_layout", "apply_edit", "close_repository"] { XCTAssertTrue(ToolClass.of(tool)!.kind!.isDestructive, tool) }
        for tool in ["add_note", "create_slab", "rename_symbol", "open_project"] { XCTAssertFalse(ToolClass.of(tool)!.kind!.isDestructive, tool) }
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
        XCTAssertTrue(p.allows(.newFiles), "what adds goes ahead — a new file, never over one")
        XCTAssertTrue(p.allows(.removeAssistantMade), "removing an assistant's own goes ahead; never yours")
        XCTAssertFalse(p.allows(.removeNotesMarks)); XCTAssertFalse(p.allows(.overwriteCode)); XCTAssertFalse(p.allows(.settings))
        p.set(.standingInstruction, allowed: true)
        XCTAssertFalse(p.allows(.standingInstruction), "what every assistant is told can never be allowed")
        p.set(.editCode, allowed: true)
        XCTAssertTrue(p.appliesAtOnce(.change(.editCode)))
        XCTAssertFalse(p.isDefault)
        p.restoreDefaults()
        XCTAssertFalse(p.allows(.editCode))
    }

    /// A call's kind can depend on what it touches — Verbinal's distinction between adding and replacing, and between an
    /// assistant's own work and the person's.
    func testResolveLooksAtWhatTheCallTouches() {
        let exists: (String) -> Bool = { $0 == "old.swift" }
        let mine: (String) -> Bool = { $0 == "group:g-assistant" || $0 == "note:n-assistant" }
        XCTAssertEqual(ToolClass.resolve("apply_edit", ["path": "new.swift"], fileExists: exists, madeByAssistant: mine), .change(.newFiles))
        XCTAssertEqual(ToolClass.resolve("apply_edit", ["path": "old.swift"], fileExists: exists, madeByAssistant: mine), .change(.overwriteCode))
        XCTAssertEqual(ToolClass.resolve("delete_group", ["id": "g-assistant"], fileExists: exists, madeByAssistant: mine), .change(.removeAssistantMade))
        XCTAssertEqual(ToolClass.resolve("delete_group", ["id": "g-person"], fileExists: exists, madeByAssistant: mine), .change(.removeNotesMarks))
        XCTAssertEqual(ToolClass.resolve("delete_note", ["id": "note:n-assistant"], fileExists: exists, madeByAssistant: mine), .change(.removeAssistantMade))
        XCTAssertEqual(ToolClass.resolve("read_file", ["path": "old.swift"], fileExists: exists, madeByAssistant: mine), .read)
        // A capture is a read — until it is saved into the repository: then it writes a file like any other.
        XCTAssertEqual(ToolClass.resolve("capture_scene", [:], fileExists: exists, madeByAssistant: mine), .read)
        XCTAssertEqual(ToolClass.resolve("capture_scene", ["path": "board.png"], fileExists: exists, madeByAssistant: mine), .change(.newFiles))
        XCTAssertEqual(ToolClass.resolve("capture_scene", ["path": "old.swift"], fileExists: exists, madeByAssistant: mine), .change(.overwriteCode))
    }
}
