import XCTest
@testable import VerbinalCode

/// The NodeID encode↔decode contract — the ONE place board-node ids are (de)serialized after the DRY
/// consolidation (40+ hand-rolled dropFirst/hasPrefix sites now route here). Pins the prefix lengths,
/// the guarded-vs-raw-passthrough distinction, and the function-id `#` rule so none can silently drift.
final class NodeIDCodecTests: XCTestCase {

    func testEncodeDecodeRoundTrips() {
        XCTAssertEqual(NodeID.file("src/a.ts"), "file:src/a.ts")
        XCTAssertEqual(NodeID.filePath(NodeID.file("src/a.ts")), "src/a.ts")
        XCTAssertEqual(NodeID.function("src/a.ts#run#12"), "fn:src/a.ts#run#12")
        XCTAssertEqual(NodeID.functionID(NodeID.function("src/a.ts#run#12")), "src/a.ts#run#12")
        XCTAssertEqual(NodeID.moduleName(NodeID.module("core")), "core")
        XCTAssertEqual(NodeID.dirPath(NodeID.dir("src/core")), "src/core")
    }

    func testGuardedDecodersReturnNilOnMismatch() {
        // A guarded decoder must NEVER pass a non-matching id through as raw — it returns nil.
        XCTAssertNil(NodeID.filePath("fn:src/a.ts#f#1"))
        XCTAssertNil(NodeID.filePath("pkg:core"))
        XCTAssertNil(NodeID.filePath("plain/path.ts"))
        XCTAssertNil(NodeID.functionID("file:src/a.ts"))
        XCTAssertNil(NodeID.moduleName("file:x"))
        XCTAssertNil(NodeID.dirPath("file:x"))
    }

    func testPlainPathIsRawPassthrough() {
        // The raw-passthrough decode: strip "file:" if present, ELSE return the id unchanged (slab/base
        // keys and plain paths must survive intact — this is what the old AppModel.plainPath guaranteed).
        XCTAssertEqual(NodeID.plainPath("file:src/a.ts"), "src/a.ts")
        XCTAssertEqual(NodeID.plainPath("src/a.ts"), "src/a.ts", "a plain path passes through")
        XCTAssertEqual(NodeID.plainPath("slab:1234"), "slab:1234", "an already-canonical key is untouched")
        XCTAssertEqual(NodeID.plainPath("base:public"), "base:public")
    }

    func testFileOfResolvesOwningFile() {
        XCTAssertEqual(NodeID.fileOf("file:src/a.ts"), "src/a.ts")
        XCTAssertEqual(NodeID.fileOf("fn:src/a.ts#run#12"), "src/a.ts", "a function id resolves to its file (path before the first #)")
        XCTAssertNil(NodeID.fileOf("fn:noHashSymbol"), "a fn: id WITHOUT a # yields nil — matches the original")
        XCTAssertNil(NodeID.fileOf("pkg:core"))
        XCTAssertNil(NodeID.fileOf("plain/path.ts"))
    }

    func testEnsureFileIsIdempotent() {
        XCTAssertEqual(NodeID.ensureFile("src/a.ts"), "file:src/a.ts", "a plain path gets the prefix")
        XCTAssertEqual(NodeID.ensureFile("file:src/a.ts"), "file:src/a.ts", "an already-file: id is unchanged (no double prefix)")
    }

    /// The decode API must match the pre-consolidation helpers byte-for-byte on representative ids —
    /// these are the exact behaviours callers across the app depend on.
    func testMatchesLegacyHelpers() {
        for id in ["file:a/b.ts", "fn:a/b.ts#f#3", "pkg:core", "ch:http", "plain", "slab:x", "base:y", "fn:noHash"] {
            XCTAssertEqual(BoardLayout.fileOfNode(id), NodeID.fileOf(id), "fileOfNode parity for \(id)")
            XCTAssertEqual(AppModel.plainPath(id), NodeID.plainPath(id), "plainPath parity for \(id)")
        }
    }
}
