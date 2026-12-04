import XCTest
import AppKit
import Metal
import TestSupport
@testable import VerbinalCode

/// C1: one history of the board — the person's changes and the assistants', ⌘Z / ⇧⌘Z, the standard edit keys.
@MainActor
final class BoardHistoryTests: XCTestCase {
    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("history"), autoLoadOnInit: false, liveWatcher: false)
        m.repo = RepoModel(root: "/r", files: ["core/A.swift", "core/B.swift", "ui/V.swift"].map { FileEntry(path: $0, loc: 20, bytes: 200) })
        m.workDidChangeByApp()   // as after a load: a clean history from here
        return m
    }

    func testAMoveIsOneStepUndoRestoresExactlyAndRedoPutsItBack() {
        let m = model()
        let id = m.createSlab(name: "Core", rule: GroupRule(under: "core"))
        m.flushHistory()
        let placed = m.overlay
        m.movePlate(id, dx: 8, dy: 0, dz: -3)
        m.flushHistory()
        XCTAssertEqual(m.boardHistory.undoSteps.map(\.name), ["Add Slab “Core”", "Move “Core”"])
        XCTAssertEqual(m.undoMenuTitle, "Undo Move “Core”")
        let moved = m.overlay
        XCTAssertTrue(m.undoBoard())
        XCTAssertEqual(m.overlay, placed, "byte-identical to before the move")
        XCTAssertEqual(m.redoMenuTitle, "Redo Move “Core”")
        XCTAssertTrue(m.redoBoard())
        XCTAssertEqual(m.overlay, moved)
        XCTAssertTrue(m.undoBoard()); XCTAssertTrue(m.undoBoard())
        XCTAssertTrue(m.overlay.slabs.isEmpty, "back past the slab's creation")
        XCTAssertFalse(m.undoBoard(), "nothing more")
    }

    func testChangesInOneTurnAreOneStepAndANewChangeClearsRedo() {
        let m = model()
        _ = m.createSlab(name: "A"); _ = m.createSlab(name: "B")   // one turn of the run loop
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(m.boardHistory.undoSteps.map(\.name), ["Add 2 Slabs"])
        m.undoBoard()
        XCTAssertTrue(m.boardHistory.canRedo)
        _ = m.createSlab(name: "C"); m.flushHistory()
        XCTAssertFalse(m.boardHistory.canRedo, "a new change: what was undone is no longer ahead")
    }

    func testALoadIsNotAStepAndClearsTheHistory() {
        let m = model()
        _ = m.createSlab(name: "A"); m.flushHistory()
        AppEvents.shared.appChanges { m.overlay = SceneOverlay() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(m.boardHistory.canUndo, "the app's change is not the person's; old snapshots no longer apply")
    }

    func testAnAssistantsStepCarriesItsNameAndItsOwnUndoRemovesIt() {
        let m = model()
        AppEvents.shared.duringAssistantCall(agent: "Claude") {
            _ = m.createSlab(name: "Domain")
            m.recordHistoryStep(author: "Claude")
        }
        XCTAssertEqual(m.undoMenuTitle, "Undo Add Slab “Domain” (Claude)")
        let after = m.authoredState
        m.restoreAuthored(m.boardHistory.undoSteps.last!.before)   // what the server's undo_last_change does
        m.forgetHistoryStep(after: after)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(m.boardHistory.canUndo, "an assistant's own undo leaves no step to offer")
    }

    func testATemporaryViewExitsWithoutAStepAndKeepIsOne() {
        for keep in [false, true] {
            let m = model()
            _ = m.createSlab(name: "Mine"); m.flushHistory()
            m.beginLens(title: "Tour")
            _ = m.createSlab(name: "Theirs"); m.flushHistory()
            m.movePlate(m.overlay.slabs.last!.id, dx: 4, dy: 0, dz: 0); m.flushHistory()
            m.endLens(keep: keep)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(m.boardHistory.undoSteps.map(\.name), keep ? ["Add Slab “Mine”", "Keep “Tour”"] : ["Add Slab “Mine”"])
            if keep { m.undoBoard(); XCTAssertEqual(m.overlay.slabs.map(\.name), ["Mine"], "one ⌘Z takes the whole view back") }
        }
    }

    func testDeleteRemovesOnlyASlabAndUndoBringsItBackWithItsMembers() {
        let m = model()
        XCTAssertFalse(m.canDeleteOnBoard, "nothing in focus: Delete is off")
        m.selection = [NodeID.file("core/A.swift")]
        XCTAssertFalse(m.canDeleteOnBoard, "a file glyph is never deleted from the board")
        let id = m.createSlab(name: "Hand", members: [NodeID.file("ui/V.swift")])
        m.flushHistory()
        let before = m.overlay
        m.activePlateModule = id
        XCTAssertTrue(m.canDeleteOnBoard)
        m.deleteOnBoard(); m.flushHistory()
        XCTAssertFalse(m.overlay.slabs.contains { $0.id == id })
        XCTAssertEqual(m.undoMenuTitle, "Undo Delete Slab “Hand”")
        m.undoBoard()
        XCTAssertEqual(m.overlay.slabs, before.slabs, "back with its members")
    }

    func testSelectAllAndCopy() {
        let m = model()
        if m.viewMode != .file { m.toggleViewMode() }
        m.selectAllOnBoard()
        XCTAssertEqual(m.selection.count, 3)
        m.selection = [NodeID.file("core/B.swift"), NodeID.file("core/A.swift")]
        XCTAssertEqual(m.boardSelectionText(), "core/A.swift\ncore/B.swift")
    }

    /// The board answers the Edit menu with named steps; Cut/Paste/Duplicate stay off (no false signifiers).
    func testTheBoardValidatesTheEditMenu() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let m = model()
        let v = BoardMTKView(frame: .zero, device: device, camera: Camera())
        v.editing = m
        let undo = NSMenuItem(title: "Undo", action: #selector(BoardMTKView.undo(_:)), keyEquivalent: "z")
        XCTAssertFalse(v.validateMenuItem(undo))
        _ = m.createSlab(name: "S"); m.flushHistory()
        XCTAssertTrue(v.validateMenuItem(undo))
        XCTAssertEqual(undo.title, "Undo Add Slab “S”")
        for sel in [#selector(NSText.paste(_:)), #selector(NSText.cut(_:))] {
            XCTAssertFalse(v.responds(to: sel), "\(sel) is not offered on the board")
        }
    }

    /// No two menu items share a key: a key does one thing.
    func testNoTwoMenuItemsShareAKey() {
        let menu = AppDelegate().makeMainMenu()
        var seen: [String: String] = [:]
        func walk(_ m: NSMenu) {
            for item in m.items {
                if !item.keyEquivalent.isEmpty {
                    var mods = item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
                    var key = item.keyEquivalent
                    if key.lowercased() != key { mods.insert(.shift); key = key.lowercased() }   // "Z" is ⇧Z
                    let k = "\(mods.rawValue)-\(key)"
                    XCTAssertNil(seen[k], "“\(item.title)” and “\(seen[k] ?? "")” share a key")
                    seen[k] = item.title
                }
                if let sub = item.submenu { walk(sub) }
            }
        }
        walk(menu)
        let titles = Set(menu.items.compactMap(\.submenu).flatMap(\.items).map(\.title))
        XCTAssertTrue(titles.isSuperset(of: ["Delete", "Zoom In", "Zoom Out", "Undo", "Redo", "Select All"]))
    }
}
