import XCTest
import AppKit
@testable import VerbinalCode

/// E: list_ui_targets(kind: "menu") — the menu bar as the person finds it: each item, its key, whether it is on now.
@MainActor
final class MenuTargetsTests: XCTestCase {
    func testTheMenuListsPass2sItemsWithTheirKeys() {
        let items = MenuTargets.list(AppDelegate().makeMainMenu())
        func key(_ id: String) -> String? { items.first { $0.id == id }?.key }
        XCTAssertEqual(key("menu.Edit.Undo"), "⌘Z")
        XCTAssertEqual(key("menu.Edit.Redo"), "⇧⌘Z")
        XCTAssertEqual(key("menu.Edit.Select All"), "⌘A")
        XCTAssertEqual(key("menu.Go.Zoom In"), "⌘+")
        XCTAssertEqual(key("menu.Go.Zoom Out"), "⌘-")
        XCTAssertTrue(items.contains { $0.id == "menu.Edit.Delete" && $0.key == nil }, "Delete: the ⌫ key, no menu equivalent")
        XCTAssertEqual(key("menu.Go.Back"), "⌃⌘←")
        XCTAssertEqual(MenuTargets.list(AppDelegate().makeMainMenu(), contains: "zoom").map(\.name), ["Zoom In", "Zoom Out", "Zoom"])
    }
}
