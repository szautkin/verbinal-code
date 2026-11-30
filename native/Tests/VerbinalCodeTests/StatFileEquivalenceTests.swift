import XCTest
import Darwin
@testable import VerbinalCode

/// `statFile` swapped `FileManager.attributesOfItem` + a `.ubiquitousItemDownloadingStatusKey` query for one
/// `lstat` (2.85x faster over 20k real files). The point of these is that it is a FAITHFUL swap: same size,
/// same LOC, same nil-on-missing, same lstat-not-stat treatment of a symlink — the speed is only worth having
/// if the numbers are unchanged, because they drive every box height and the whole treemap.
final class StatFileEquivalenceTests: XCTestCase {

    private func makeDir() throws -> String {
        let root = NSTemporaryDirectory() + "verbinal-stat-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: root) }
        return root
    }

    /// The reference implementation this replaced, kept here so the equivalence is checked rather than asserted.
    private func legacyStat(root: String, path: String) -> (loc: Int, bytes: Int)? {
        let full = root + "/" + path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: full),
              let size = (attrs[.size] as? NSNumber)?.intValue else { return nil }
        var loc = 0
        let url = URL(fileURLWithPath: full)
        let isDataless = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))
            .flatMap(\.ubiquitousItemDownloadingStatus).map { $0 != .current } ?? false
        if size < 2_000_000, !isDataless, let content = try? String(contentsOfFile: full, encoding: .utf8) {
            loc = content.utf8.lazy.filter { $0 == 0x0A }.count
        }
        return (loc, size)
    }

    func testMatchesLegacyAcrossFileShapes() throws {
        let root = try makeDir()
        let cases: [(String, Data)] = [
            ("empty.txt", Data()),
            ("no-trailing-newline.txt", Data("one\ntwo".utf8)),
            ("trailing-newline.txt", Data("one\ntwo\n".utf8)),
            ("crlf.txt", Data("one\r\ntwo\r\n".utf8)),
            ("blank-lines.txt", Data("\n\n\n".utf8)),
            ("unicode.txt", Data("héllo ☃\nwörld 🎉\n".utf8)),
            // Invalid UTF-8: must STILL score 0, the way the String-decode path does. This is exactly the
            // case a raw byte count would have changed.
            ("invalid-utf8.bin", Data([0xFF, 0xFE, 0x0A, 0x41, 0x0A, 0xC0, 0x80])),
            ("nul-bytes.bin", Data([0x00, 0x0A, 0x00, 0x0A])),
        ]
        for (name, bytes) in cases {
            try bytes.write(to: URL(fileURLWithPath: root + "/" + name))
        }
        for (name, _) in cases {
            let new = try XCTUnwrap(RepoLoader.statFile(root: root, path: name), name)
            let old = try XCTUnwrap(legacyStat(root: root, path: name), name)
            XCTAssertEqual(new.bytes, old.bytes, "\(name): size")
            XCTAssertEqual(new.loc, old.loc, "\(name): loc")
        }
        // Spot-check the absolute values too, so a change that breaks BOTH paths identically still fails.
        XCTAssertEqual(RepoLoader.statFile(root: root, path: "trailing-newline.txt")?.loc, 2)
        XCTAssertEqual(RepoLoader.statFile(root: root, path: "no-trailing-newline.txt")?.loc, 1)
        XCTAssertEqual(RepoLoader.statFile(root: root, path: "empty.txt")?.loc, 0)
        XCTAssertEqual(RepoLoader.statFile(root: root, path: "invalid-utf8.bin")?.loc, 0,
                       "invalid UTF-8 scores 0 — a raw byte count would have said 2")
    }

    func testMissingFileIsNil() throws {
        let root = try makeDir()
        XCTAssertNil(RepoLoader.statFile(root: root, path: "nope.txt"))
        XCTAssertNil(legacyStat(root: root, path: "nope.txt"), "both agree there is nothing there")
    }

    /// `attributesOfItem` reports the LINK, not its target; `lstat` must too, or a repo full of symlinks
    /// would silently change every box height.
    func testSymlinkReportsTheLinkNotTheTarget() throws {
        let root = try makeDir()
        try String(repeating: "line\n", count: 50).write(toFile: root + "/target.txt", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: root + "/link.txt", withDestinationPath: root + "/target.txt")

        let new = try XCTUnwrap(RepoLoader.statFile(root: root, path: "link.txt"))
        let old = try XCTUnwrap(legacyStat(root: root, path: "link.txt"))
        XCTAssertEqual(new.bytes, old.bytes, "symlink size matches the legacy path")
        XCTAssertEqual(new.loc, old.loc)
        let target = try XCTUnwrap(RepoLoader.statFile(root: root, path: "target.txt"))
        XCTAssertNotEqual(new.bytes, target.bytes, "the link's own size, not the target's 250 bytes")
        XCTAssertEqual(target.loc, 50)
    }

    /// The oversize gate is unchanged: past 2 MB a file keeps its size but is not line-counted.
    func testOversizeFileKeepsSizeButNotLOC() throws {
        let root = try makeDir()
        let big = String(repeating: "x\n", count: 1_100_000)   // > 2 MB
        try big.write(toFile: root + "/big.txt", atomically: true, encoding: .utf8)
        let new = try XCTUnwrap(RepoLoader.statFile(root: root, path: "big.txt"))
        let old = try XCTUnwrap(legacyStat(root: root, path: "big.txt"))
        XCTAssertGreaterThan(new.bytes, 2_000_000)
        XCTAssertEqual(new.loc, 0, "over the cap → not line-counted")
        XCTAssertEqual(new.loc, old.loc)
        XCTAssertEqual(new.bytes, old.bytes)
    }

    /// `SF_DATALESS` is what now stands in for the iCloud download-status query. Ordinary files must not
    /// carry it — if they did, every file would silently load with loc 0.
    func testOrdinaryFilesAreNotFlaggedDataless() throws {
        let root = try makeDir()
        try "a\nb\n".write(toFile: root + "/plain.txt", atomically: true, encoding: .utf8)
        var st = Darwin.stat()
        XCTAssertEqual(lstat(root + "/plain.txt", &st), 0)
        XCTAssertEqual(st.st_flags & UInt32(SF_DATALESS), 0, "a local file is never dataless")
        XCTAssertEqual(RepoLoader.statFile(root: root, path: "plain.txt")?.loc, 2, "…so it is line-counted")
    }
}
