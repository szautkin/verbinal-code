import XCTest
@testable import VerbinalCode

/// Where does the extract stage's time actually go? It reads 186k files on a Chromium checkout and takes
/// ~23.7 s. Most of those files are C/C++, whose import path runs `components(separatedBy:)` → `codeMask`
/// (a `[[Character]]`, 16 bytes per grapheme) → `map { String($0) }` — three full representations of every
/// file, the middle one ~16x the text size, just to find lines beginning with `#include`.
///
/// This separates the raw read from each extractor so the next optimisation targets the measured hot path.
///
///   PERF=1 VERBINAL_SCALE_REPO=/path/to/repo swift test -c release --filter ExtractCostBenchTests
final class ExtractCostBenchTests: XCTestCase {

    func testExtractCostByLanguage() throws {
        guard ProcessInfo.processInfo.environment["PERF"] == "1" else { throw XCTSkip("opt-in benchmark — set PERF=1") }
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_SCALE_REPO"],
              FileManager.default.fileExists(atPath: root) else {
            throw XCTSkip("set VERBINAL_SCALE_REPO=<repo path>")
        }
        let all = RepoLoader.workingPaths(root: root, maxFiles: RepoLoader.noFileLimit)
        func sample(_ predicate: (String) -> Bool, _ n: Int) -> [String] {
            Array(all.lazy.filter(predicate).prefix(n))
        }
        let cPaths = sample({ ImportExtractor.isCLike(($0 as NSString).pathExtension.lowercased()) }, 8_000)
        let jsPaths = sample({ FunctionExtractor.handles(path: $0) }, 8_000)

        func bench(_ label: String, _ paths: [String], _ body: @escaping @Sendable (String, String) -> Int) {
            // Pre-read so the read cost is measured separately from the extractor cost.
            let contents: [(String, String)] = paths.compactMap { p in
                SourceRead.content(fullPath: root + "/" + p).map { (p, $0) }
            }
            let bytes = contents.reduce(0) { $0 + $1.1.utf8.count }
            let t = Date()
            let total = ParallelMerge.map(contents) { body($0.0, $0.1) }.reduce(0, +)
            let ms = Date().timeIntervalSince(t) * 1000
            print(String(format: "  %-40@ %6d files  %5.1f MB  %7d ms   (Σ %d)",
                         label as NSString, contents.count, Double(bytes) / 1_048_576, Int(ms), total))
        }

        print("=== extract cost, \(root) ===")
        bench("C: read only (baseline)", cPaths) { _, c in c.utf8.count }
        bench("C: ImportExtractor.extract", cPaths) { p, c in ImportExtractor.extract(path: p, content: c).count }
        bench("C: codeMask alone", cPaths) { _, c in
            FunctionExtractor.codeMask(c.components(separatedBy: .newlines), blankStrings: false,
                                       cppRawStrings: true).count
        }
        bench("JS/TS/PY/RS: read only (baseline)", jsPaths) { _, c in c.utf8.count }
        bench("JS/TS/PY/RS: ImportExtractor.extract", jsPaths) { p, c in ImportExtractor.extract(path: p, content: c).count }
        bench("JS/TS/PY/RS: FunctionExtractor.extract", jsPaths) { p, c in FunctionExtractor.extract(path: p, content: c).count }
    }
}
