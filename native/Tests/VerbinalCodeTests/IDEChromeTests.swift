import XCTest
import TestSupport
@testable import VerbinalCode

/// The IDE chrome's model logic: the fixed tool palette (BoardTool over the four exclusive mode
/// flags + per-state applicability), Close Repository, and the recent-projects source.
@MainActor
final class IDEChromeTests: XCTestCase {
    private func makeModel() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("chrome"))
        m.repo = RepoModel(root: "/r", files: [
            FileEntry(path: "src/a.ts", loc: 100, bytes: 1000),
            FileEntry(path: "lib/x.ts", loc: 80, bytes: 800),
        ])
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        return m
    }

    func testBoardToolMapsOntoTheExclusiveModeFlags() {
        let m = makeModel()
        XCTAssertEqual(m.boardTool, .select)
        m.boardTool = .moveFiles
        XCTAssertTrue(m.moveFilesMode); XCTAssertEqual(m.boardTool, .moveFiles)
        m.boardTool = .rotate
        XCTAssertTrue(m.rotateMode); XCTAssertFalse(m.moveFilesMode, "flags stay mutually exclusive")
        XCTAssertEqual(m.boardTool, .rotate)
        m.boardTool = .select
        XCTAssertFalse(m.rotateMode); XCTAssertFalse(m.moveMode); XCTAssertFalse(m.resizeMode)
        XCTAssertEqual(m.boardTool, .select)
    }

    func testToolApplicabilityDrivesTheFixedPalette() {
        let m = makeModel()
        XCTAssertTrue(m.canUse(.select), "select is always available")
        XCTAssertFalse(m.canUse(.moveFiles), "move-files needs a selection")
        XCTAssertFalse(m.canUse(.move)); XCTAssertFalse(m.canUse(.rotate)); XCTAssertFalse(m.canUse(.resize))

        m.selection = ["file:src/a.ts"]
        XCTAssertTrue(m.canUse(.moveFiles))

        m.setBasesMode(true)
        m.focusPlate(m.basePartition.bases[0].id)          // an auto-base plate is active
        XCTAssertTrue(m.canUse(.move)); XCTAssertTrue(m.canUse(.rotate))
        XCTAssertFalse(m.canUse(.resize), "resize is slab-only — a base plate can't be resized")

        let slab = m.createSlab(name: "Zone")
        m.focusPlate(slab)
        XCTAssertTrue(m.canUse(.resize), "…a user slab can")
    }

    func testCloseRepositoryClearsTheSessionButKeepsAuthoredState() {
        let m = makeModel()
        m.selection = ["file:src/a.ts"]
        _ = m.createSlab(name: "Keep me")
        m.closeRepository()
        XCTAssertNil(m.repo, "back to the empty state")
        XCTAssertTrue(m.selection.isEmpty)
        XCTAssertNil(m.activePlateModule)
        XCTAssertFalse(m.overlay.slabs.isEmpty, "authored state (the project) is NOT wiped by closing")
    }

    func testRecentProjectsNewestFirst() throws {
        let m = makeModel()
        let older = try TempDir.make("recent-older-"), newer = try TempDir.make("recent-newer-")   // real folders: the list offers only those that exist
        defer { try? FileManager.default.removeItem(atPath: older); try? FileManager.default.removeItem(atPath: newer) }
        m.projectStore.activate(repoRoot: older, name: "older")
        m.projectStore.activate(repoRoot: newer, name: "newer")
        let names = m.recentProjects.map(\.name)
        XCTAssertEqual(names.first, "newer", "the switcher lists newest first")
        // projectStore is the shared per-pid disk store (other test classes may seed it), so filter to
        // just this test's two projects and pin their exact order + multiplicity: this catches a flipped
        // sort comparator (would yield ["older","newer"]), a dedup regression (a dup "newer"/"older"), and
        // a dropped/phantom entry — a bare contains("older") passes through all three.
        let ours = names.filter { $0 == "newer" || $0 == "older" }
        XCTAssertEqual(ours, ["newer", "older"], "newest-opened first, then the older one — each exactly once")
    }
}
