import XCTest
@testable import VerbinalCode

/// The derived snapshot: Codable round-trip, and the git-free `isValid` fingerprint that decides whether a
/// persisted analysis can paint the board instantly on reopen.
final class RepoSnapshotTests: XCTestCase {
    private func snapshot(files: [FileEntry]) -> RepoSnapshot {
        RepoSnapshot(files: files,
                     functionsByFile: ["a.swift": [FunctionSymbol(name: "f", filePath: "a.swift", startLine: 1,
                                                                  endLine: 9, kind: .pure, isAsync: false, isExported: false)]],
                     importsByFile: [:], callEdges: [], externalRefs: [])
    }

    func testCodableRoundTrip() throws {
        let snap = snapshot(files: [FileEntry(path: "a.swift", loc: 9, bytes: 80)])
        let data = try JSONEncoder().encode(snap)
        XCTAssertEqual(try JSONDecoder().decode(RepoSnapshot.self, from: data), snap)
    }

    func testValidWhenFingerprintMatches() {
        let files = [FileEntry(path: "a.swift", loc: 9, bytes: 80), FileEntry(path: "b.swift", loc: 4, bytes: 40)]
        XCTAssertTrue(snapshot(files: files).isValid(for: RepoModel(root: "/r", files: files)),
                      "byte-identical tree → warm-startable")
        // Order independence: the same set in a different order is still valid (fingerprint is a Set).
        XCTAssertTrue(snapshot(files: files).isValid(for: RepoModel(root: "/r", files: files.reversed())))
    }

    func testInvalidWhenAFileSizeChanges() {
        let snap = snapshot(files: [FileEntry(path: "a.swift", loc: 9, bytes: 80)])
        XCTAssertFalse(snap.isValid(for: RepoModel(root: "/r", files: [FileEntry(path: "a.swift", loc: 9, bytes: 81)])),
                       "a byte-count change invalidates the warm paint")
        XCTAssertFalse(snap.isValid(for: RepoModel(root: "/r", files: [FileEntry(path: "a.swift", loc: 10, bytes: 80)])),
                       "an LOC change invalidates the warm paint")
    }

    func testInvalidWhenFileSetChanges() {
        let snap = snapshot(files: [FileEntry(path: "a.swift", loc: 9, bytes: 80)])
        XCTAssertFalse(snap.isValid(for: RepoModel(root: "/r", files: [
            FileEntry(path: "a.swift", loc: 9, bytes: 80), FileEntry(path: "c.swift", loc: 1, bytes: 5)])),
            "an added file invalidates (count differs)")
        XCTAssertFalse(snap.isValid(for: RepoModel(root: "/r", files: [FileEntry(path: "renamed.swift", loc: 9, bytes: 80)])),
            "a rename invalidates (path differs)")
    }
}
