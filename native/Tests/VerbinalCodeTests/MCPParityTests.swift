import XCTest
import TestSupport
@testable import VerbinalCode

/// The MCP tools added to reach full parity with GUI-only interactions: reset_lights, clear_category_style,
/// set_plate_shape(all:), and focus_base (the Bases-panel click). Each uses a fresh ephemeral model.
@MainActor
final class MCPParityTests: XCTestCase {
    private func freshModel() -> AppModel { AppModel(defaults: ephemeralDefaults("parity")) }

    func testSetPlateShapeAllClearsOverrides() {
        let m = freshModel(); let a = AppActions(model: m)
        m.setPlateShape(.circle, for: "alpha")                       // a per-plate override
        XCTAssertEqual(m.overlay.plateShapes["alpha"], .circle)
        XCTAssertTrue(a.setPlateShape("octagon", module: nil, all: true).contains("ALL plates"))
        XCTAssertEqual(m.plateShape, .octagon)
        XCTAssertTrue(m.overlay.plateShapes.isEmpty, "‘all plates → shape’ cleared the per-plate override")
    }

    func testResetLights() {
        let m = freshModel(); let a = AppActions(model: m)
        let dflt = m.glowLevel
        m.setGlowLevel(0.91)
        XCTAssertEqual(m.glowLevel, 0.91, accuracy: 1e-6)
        XCTAssertTrue(a.resetLights().contains("reset"))
        XCTAssertEqual(m.glowLevel, dflt, accuracy: 1e-6, "reset restored the default light values")
    }

    func testClearCategoryStyle() throws {
        let m = freshModel(); let a = AppActions(model: m)
        _ = a.setCategoryStyle("file", .init(shape: "sphere"))
        XCTAssertEqual(m.legend.categories[.file]?.shape, .sphere, "the shape field of the patch was applied")
        // The StylePatch's three material fields must land on the RIGHT attributes (distinct values so a
        // rough/metal/height swap — the reason the struct exists — would be caught).
        _ = a.setInstanceOverride("file:x.ts", .init(rough: 0.1, metal: 0.6, height: 1.9))
        let s = try XCTUnwrap(m.legend.instanceOverrides["file:x.ts"])
        XCTAssertEqual(try XCTUnwrap(s.roughness), Float(0.1), accuracy: 0.0001, "rough → roughness")
        XCTAssertEqual(try XCTUnwrap(s.metalness), Float(0.6), accuracy: 0.0001, "metal → metalness")
        XCTAssertEqual(try XCTUnwrap(s.heightScale), Float(1.9), accuracy: 0.0001, "height → heightScale")
        XCTAssertTrue(a.clearCategoryStyle("file").contains("cleared"))
        XCTAssertNil(m.legend.categories[.file], "the category override is removed → inherits the default")
        XCTAssertTrue(a.clearCategoryStyle("bogus").contains("unknown"))
    }

    func testFocusBase() {
        let m = freshModel(); let a = AppActions(model: m)
        let paths = ["src/alpha/a", "src/alpha/b", "src/beta/c"]
        m.repo = RepoModel(root: "/r", files: paths.map { FileEntry(path: $0 + ".ts", loc: 100, bytes: 1000) })
        m.functionsByFile = Dictionary(grouping: paths.map {
            FunctionSymbol(name: "fn", filePath: $0 + ".ts", startLine: 1, endLine: 10, kind: .impure, isAsync: false, isExported: true)
        }, by: { $0.filePath })
        m.callEdges = [CallEdge(fromID: "src/alpha/a.ts#fn#0", toID: "src/alpha/b.ts#fn#0")]
        m.setBasesMode(true)
        let base = try? XCTUnwrap(m.basePartition.bases.first { $0.rootPath == "src/alpha" })
        XCTAssertTrue(a.focusBase(base!.id).contains("focused"))
        XCTAssertEqual(m.activePlateModule, base!.id, "the island is focused (camera frames it)")
        XCTAssertEqual(m.selection, [base!.id], "focusing selects the island itself, not its files (D4)")
        XCTAssertTrue(a.focusBase(base!.id, selectFiles: true).contains("file(s) selected"))
        XCTAssertEqual(m.selection, ["file:src/alpha/a.ts", "file:src/alpha/b.ts"], "on request, exactly the base's two files — the beta base's file is NOT")
        XCTAssertTrue(a.focusBase("base:nope").contains("unknown"))
    }

    func testInputModesDeselectAndCategoryColor() {
        let m = freshModel(); let a = AppActions(model: m)
        XCTAssertTrue(a.setMoveMode(true).contains("move mode on")); XCTAssertTrue(m.moveMode)
        XCTAssertTrue(a.setRotateMode(true).contains("rotate mode on")); XCTAssertTrue(m.rotateMode)
        XCTAssertFalse(m.moveMode, "rotate mode is mutually exclusive with move mode")
        XCTAssertTrue(a.setEditMode(true).contains("on")); XCTAssertTrue(m.shapeEditMode)

        m.selection = ["file:a.ts", "file:b.ts"]
        XCTAssertTrue(a.deselectNode("file:a.ts").contains("deselected"))
        XCTAssertEqual(m.selection, ["file:b.ts"])

        XCTAssertTrue(a.setCategoryColor("file", false).contains("inherit"))
        XCTAssertTrue(a.setCategoryColor("bogus", true).contains("unknown"))
    }
}
