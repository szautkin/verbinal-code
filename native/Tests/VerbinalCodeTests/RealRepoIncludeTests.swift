import XCTest
@testable import VerbinalCode

/// Optional real-repo validation for C/C++/ObjC `#include` extraction + resolution. Point
/// `VERBINAL_REAL_REPO` at a checkout (Chromium, LLVM, redis, …) and this reports how many quoted includes
/// bind to a repo file, which ones don't, and which libraries the angle includes name — the same
/// "judge it on thousands of real files" bar the ParserKit soundness harness uses.
///
/// Set `VERBINAL_INCLUDE_LIST=1` to dump unresolved specs + named libraries for eyeballing; that listing is
/// how a MISSING search root (a repo whose include path is `include/` or `src/` rather than the root) would
/// show up, since such a repo resolves far fewer of its quoted includes.
final class RealRepoIncludeTests: XCTestCase {

    func testRealRepoIncludeResolution() throws {
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_REAL_REPO"],
              FileManager.default.fileExists(atPath: root) else {
            throw XCTSkip("set VERBINAL_REAL_REPO=<repo path> to run the real-repo include validation")
        }
        let repo = try XCTUnwrap(RepoLoader.load(root: root), "could not load a repo at \(root)")
        let known = Set(repo.files.map(\.path))

        var cFiles = 0, quoted = 0, resolved = 0, offSlice = 0
        var unresolvedSample: [String] = []
        var libraries: [String: Int] = [:]
        var selfEdges = 0

        for f in repo.files {
            guard ImportExtractor.isCLike(extensionOf(f.path)) else { continue }
            guard let data = FileManager.default.contents(atPath: root + "/" + f.path), data.count < 1_500_000,
                  let content = String(data: data, encoding: .utf8) else { continue }
            cFiles += 1
            for spec in ImportExtractor.extract(path: f.path, content: content) {
                if spec.isExternal { libraries[spec.module, default: 0] += 1; continue }
                quoted += 1
                if let target = BaseClustering.resolveInternalImport(importer: f.path, spec: spec.module, known: known) {
                    resolved += 1
                    if target == f.path { selfEdges += 1 }
                } else if existsOnDisk(root: root, importer: f.path, spec: spec.module) {
                    offSlice += 1   // the RULE is right; the target just isn't in the loaded slice
                } else if unresolvedSample.count < 40 {
                    unresolvedSample.append("\(f.path)  →  \"\(spec.module)\"")
                }
            }
        }

        try XCTSkipIf(cFiles == 0, "\(root) has no C-family files in the loaded slice")
        // `resolved` is capped by `RepoLoader`'s maxFiles slice — on a repo bigger than that, a correct
        // include simply names a file the board never loaded. `correct` is the resolver's own accuracy: the
        // share of quoted includes whose spec lands on a real file under either search rule.
        let correct = Double(resolved + offSlice) / Double(max(1, quoted))
        print("=== REAL REPO INCLUDES: \(root) ===")
        print("c-family files=\(cFiles)  quoted includes=\(quoted)  libraries=\(libraries.count)")
        print("  resolved in-slice=\(resolved)  correct-but-off-slice=\(offSlice)  unresolved=\(quoted - resolved - offSlice)")
        print("  resolver accuracy=\(Int(correct * 100))%  in-slice edge yield=\(Int(Double(resolved) / Double(max(1, quoted)) * 100))%")
        if ProcessInfo.processInfo.environment["VERBINAL_INCLUDE_LIST"] != nil {
            print("top libraries:")
            for (lib, n) in libraries.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }).prefix(25) { print("  \(lib)  ×\(n)") }
            print("unresolved sample (expect generated headers — *_jni.h, *.mojom.h, build-dir outputs):")
            for u in unresolvedSample { print("  \(u)") }
        }

        // `accuracy` is REPORTED, not asserted. It is only meaningful when the opened root is also the
        // build's include root: measured that way it runs 92–100% (brotli, woff2, libpng) and 95% on
        // Chromium, the rest being build-time-generated headers (*_jni.h, *.mojom.h, buildflags.h).
        // Open a SUBDIRECTORY of a bigger checkout (say chromium/third_party/zlib) and it drops to ~47%,
        // because specs like "base/logging.h" name files above the opened root — correctly unresolved, since
        // those files are not in the repo at all. No threshold can tell that apart from a real regression, so
        // the test asserts only what must hold for EVERY layout.
        XCTAssertEqual(selfEdges, 0, "no include resolves to its own includer")
        XCTAssertNil(libraries.keys.first { $0.isEmpty }, "an angle include never yields an empty library name")
        XCTAssertNil(libraries.keys.first { $0.contains("<") || $0.contains(">") || $0.contains("\"") },
                     "a library name never keeps its delimiters")
    }

    /// Re-derives the documented search rule INDEPENDENTLY of `resolveInternalImport`, against the real
    /// filesystem rather than the loaded slice: the includer's own directory, then the repo root. Lets the
    /// harness tell "the resolver is wrong" apart from "the board only loaded the first N files".
    private func existsOnDisk(root: String, importer: String, spec: String) -> Bool {
        let dir = importer.split(separator: "/").dropLast().joined(separator: "/")
        let candidates = [dir.isEmpty ? spec : dir + "/" + spec, spec]
        return candidates.contains { FileManager.default.fileExists(atPath: root + "/" + $0) }
    }

    private func extensionOf(_ path: String) -> String {
        guard let dot = path.lastIndex(of: ".") else { return "" }
        if let slash = path.lastIndex(of: "/"), slash > dot { return "" }
        return String(path[path.index(after: dot)...]).lowercased()
    }
}
