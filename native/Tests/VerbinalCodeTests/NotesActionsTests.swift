import XCTest
@testable import VerbinalCode

/// The notes surface on AppModel + the MCP AppActions handlers: in-memory CRUD, the canonical-focus bridge
/// the Selection panel keys on, and the JSON the agent gets back. Runs against the shared AppModel, saving
/// and restoring the touched state.
@MainActor
final class NotesActionsTests: XCTestCase {
    private let m = AppModel.shared
    private var saved: (notes: NoteBook, fn: FunctionSymbol?, path: String?, focus: String?)!

    override func setUp() {
        super.setUp()
        saved = (m.notes, m.selectedFunction, m.selectedPath, m.selectedFocusID)
        m.notes = .default
    }
    override func tearDown() {
        m.notes = saved.notes; m.selectedFunction = saved.fn; m.selectedPath = saved.path; m.selectedFocusID = saved.focus
        super.tearDown()
    }

    func testAddUpdateDeleteCycle() {
        let n = m.addNote(target: "file:a.swift", body: "hello")
        XCTAssertEqual(m.notes(for: "file:a.swift").map(\.body), ["hello"])
        XCTAssertTrue(m.updateNote(n.id, body: "edited"))
        XCTAssertEqual(m.notes(for: "file:a.swift").first?.body, "edited")
        XCTAssertTrue(m.deleteNote(n.id))
        XCTAssertTrue(m.notes(for: "file:a.swift").isEmpty)
        XCTAssertFalse(m.updateNote("note:missing", body: "x"))
        XCTAssertFalse(m.deleteNote("note:missing"))
    }

    func testFocusedNodeIDBridgesRawFocusToCanonical() {
        m.selectedFunction = nil; m.selectedPath = "src/a.swift"; m.selectedFocusID = "src/a.swift"
        XCTAssertEqual(m.focusedNodeID, "file:src/a.swift")
        m.selectedFunction = FunctionSymbol(name: "f", filePath: "src/a.swift", startLine: 1, endLine: 3,
                                            kind: .pure, isAsync: false, isExported: false)
        XCTAssertEqual(m.focusedNodeID, "fn:src/a.swift#f#0", "a focused function → its canonical fn: id")
        m.selectedFunction = nil; m.selectedPath = nil; m.selectedFocusID = "pkg:Foundation"
        XCTAssertEqual(m.focusedNodeID, "pkg:Foundation")
        m.selectedFocusID = nil
        XCTAssertNil(m.focusedNodeID)
    }

    func testMCPActionsAddListDelete() throws {
        let actions = AppActions(model: m)
        XCTAssertTrue(actions.addNote("file:a.swift", "from agent", nil).hasPrefix("added note:"))
        let arr = try JSONSerialization.jsonObject(with: Data(actions.listNotes("file:a.swift").utf8)) as? [[String: Any]]
        XCTAssertEqual(arr?.count, 1)
        XCTAssertEqual(arr?.first?["author"] as? String, "agent", "agent-added notes default to author 'agent'")
        XCTAssertEqual(arr?.first?["body"] as? String, "from agent")
        let id = try XCTUnwrap(arr?.first?["id"] as? String)
        XCTAssertEqual(actions.deleteNote(id), "deleted \(id)")
        XCTAssertEqual(actions.listNotes("file:a.swift"), "[]", "deleted → none left")
    }

    func testMCPAddRejectsEmptyTargetOrBody() {
        let actions = AppActions(model: m)
        let msg = ToolOutcome.fail("target (canonical NodeID) and body are required")
        XCTAssertEqual(actions.addNote("", "body", nil), msg)
        XCTAssertEqual(actions.addNote("file:a.swift", "   ", nil), msg)
        XCTAssertEqual(actions.updateNote("note:x", "  "), ToolOutcome.fail("body is required"))
    }
}
