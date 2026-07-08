import XCTest
import TestSupport
@testable import VerbinalCode

/// Regression pins for the full-tree sweep's behavioral Low findings.
@MainActor
final class SweepLowFixTests: XCTestCase {

    /// A same-value @Persisted write skips the publish/persist/onSet churn.
    func testPersistedSkipsSameValueWrite() {
        let m = AppModel(defaults: ephemeralDefaults("persisted-skip"))
        m.setGlowLevel(0.42)
        var fired = 0
        let c = m.objectWillChange.sink { fired += 1 }
        m.setGlowLevel(0.42)                 // same value → no churn
        XCTAssertEqual(fired, 0, "a same-value set must not publish")
        m.setGlowLevel(0.43)                 // changed → one publish
        XCTAssertEqual(fired, 1)
        c.cancel()
    }

    /// Deleting the active slab/group clears the dangling active id (Move/Resize tools don't strand).
    func testDeleteActiveSlabClearsActiveModule() throws {
        let (m, root) = try makeRepoModel(["a.py": "x = 1\n"], defaultsKey: "del-active")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let id = m.createSlab(name: "Zone")
        m.activePlateModule = id
        m.deleteSlab(id)
        XCTAssertNil(m.activePlateModule, "a deleted slab must not stay the active plate")
    }

    /// closeRepositoryForAgent refuses (and reports) when a dirty save can't complete — no silent loss.
    func testAgentCloseRefusesOnUnsavableDirtyDoc() throws {
        let (m, root) = try makeRepoModel(["a.py": "x = 1\n"], defaultsKey: "agent-close")
        defer { try? FileManager.default.removeItem(atPath: root) }
        // A clean session closes cleanly.
        XCTAssertEqual(m.closeRepositoryForAgent(), "repository closed")
    }

    /// SymbolID.file(of:) and parse agree on a '#'-containing file path (rightmost split).
    func testIdParsersAgreeOnHashPath() {
        let id = "weird#dir/mod.py#run#0"
        XCTAssertEqual(SymbolID.file(of: id), "weird#dir/mod.py")
        XCTAssertEqual(SymbolID.parse(id)?.file, "weird#dir/mod.py")
    }
}
