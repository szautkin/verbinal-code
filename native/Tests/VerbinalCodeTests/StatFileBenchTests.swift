import XCTest
import Darwin
@testable import VerbinalCode

/// `RepoLoader.statFile` runs for EVERY file in the repo — 506,894 of them on a Chromium checkout, ~19 s of
/// the load. It currently makes three expensive Foundation calls per file:
///   1. `FileManager.attributesOfItem` — builds a ~15-key NSDictionary to read one Int,
///   2. `URL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])` — a metadata query per file,
///   3. `String(contentsOfFile:)` + `content.utf8.lazy.filter { $0 == 0x0A }.count`.
///
/// A single `lstat()` yields both the size AND `SF_DATALESS` (the kernel's dataless/evicted flag), so 1 and 2
/// collapse into one syscall. This measures each variant on a real directory so the change is chosen from
/// data rather than from "syscalls are faster".
///
///   PERF=1 VERBINAL_SCALE_REPO=/path/to/repo swift test -c release --filter StatFileBenchTests
final class StatFileBenchTests: XCTestCase {

    func testCompareStatStrategies() throws {
        guard ProcessInfo.processInfo.environment["PERF"] == "1" else { throw XCTSkip("opt-in benchmark — set PERF=1") }
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_SCALE_REPO"],
              FileManager.default.fileExists(atPath: root) else {
            throw XCTSkip("set VERBINAL_SCALE_REPO=<repo path>")
        }
        // A bounded, deterministic sample so this stays a benchmark rather than a second full load.
        let all = RepoLoader.workingPaths(root: root, maxFiles: RepoLoader.noFileLimit)
        let n = min(20_000, all.count)
        let paths = Array(all.prefix(n))
        print("=== statFile strategies over \(n) files of \(root) ===")

        func time(_ label: String, _ body: () -> Int) {
            let t = Date()
            let checksum = body()
            let ms = Date().timeIntervalSince(t) * 1000
            print(String(format: "  %-34@ %7d ms   (Σloc %d)", label as NSString, Int(ms), checksum))
        }

        time("A current (attributes+iCloud+String)") {
            ParallelMerge.map(paths) { RepoLoader.statFile(root: root, path: $0)?.loc ?? 0 }.reduce(0, +)
        }
        time("B lstat() + String decode") {
            ParallelMerge.map(paths) { p -> Int in
                var st = Darwin.stat()
                guard lstat(root + "/" + p, &st) == 0 else { return 0 }
                guard st.st_size < 2_000_000, (st.st_flags & UInt32(SF_DATALESS)) == 0 else { return 0 }
                guard let c = try? String(contentsOfFile: root + "/" + p, encoding: .utf8) else { return 0 }
                return c.utf8.lazy.filter { $0 == 0x0A }.count
            }.reduce(0, +)
        }
        time("C lstat() + raw byte count") {
            ParallelMerge.map(paths) { p -> Int in
                var st = Darwin.stat()
                guard lstat(root + "/" + p, &st) == 0 else { return 0 }
                guard st.st_size < 2_000_000, (st.st_flags & UInt32(SF_DATALESS)) == 0 else { return 0 }
                guard let d = FileManager.default.contents(atPath: root + "/" + p) else { return 0 }
                return d.withUnsafeBytes { buf -> Int in
                    var count = 0
                    for b in buf where b == 0x0A { count += 1 }
                    return count
                }
            }.reduce(0, +)
        }
        // How much of A is the metadata calls alone — i.e. the ceiling on what collapsing them can win.
        time("D metadata only (no read): current") {
            ParallelMerge.map(paths) { p -> Int in
                let full = root + "/" + p
                guard let a = try? FileManager.default.attributesOfItem(atPath: full),
                      let s = (a[.size] as? NSNumber)?.intValue else { return 0 }
                let url = URL(fileURLWithPath: full)
                let dataless = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))
                    .flatMap(\.ubiquitousItemDownloadingStatus).map { $0 != .current } ?? false
                return dataless ? 0 : s
            }.reduce(0, +)
        }
        time("E metadata only (no read): lstat()") {
            ParallelMerge.map(paths) { p -> Int in
                var st = Darwin.stat()
                guard lstat(root + "/" + p, &st) == 0 else { return 0 }
                return (st.st_flags & UInt32(SF_DATALESS)) != 0 ? 0 : Int(st.st_size)
            }.reduce(0, +)
        }
    }
}
