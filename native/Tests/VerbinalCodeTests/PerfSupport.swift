import Foundation
import simd
@testable import VerbinalCode

// MARK: - Synthetic-scale perf fixture
//
// The MEASUREMENT FOUNDATION (native/01-architecture.md §6): there are no perf tests today, so before
// optimising anything we need a realistic large input and a way to time the hot paths against it. This
// builds, in memory and off disk, a repo at the scale the CI budgets target:
//
//   • ~5000 files across ~200 directories (≈25 files/dir), three languages (Swift/TS/Python),
//   • realistic per-file density (≈8 functions, ≈4 imports each → tens of thousands of functions),
//   • a deliberately SHARED short-name pool (run/get/update/handle/…) reused across files so the
//     call-graph's functions×matchers regex scan — the suspected O(functions × distinct-names) hot path —
//     is exercised the way a real repo's common verbs exercise it, NOT a best-case all-unique-names repo,
//     while keeping the DISTINCT-name count (≈ shared pool + per-module names) realistic for the file count
//     so the matcher set isn't artificially inflated (see `funcNames`),
//   • real source-text blobs whose function bodies call several of the file's own functions (so the call
//     graph resolves real, bounded same-file edges — see `callees` for why fan-out is kept bounded) and
//     contain effect tokens (URLSession / print( / FileManager / setTimeout) so `CallGraph` and
//     `ExternalClassifier` do genuine work rather than scanning empty bodies,
//   • and a correspondingly large `BuiltBoard` (via `BoardScene.build`) for the render measurement.
//
// The functionsByFile / importsByFile maps are produced by running the REAL extractors over the blobs,
// so the fixture is self-consistent with the shipping parser (ids, occurrence indices, spans all match
// what production would compute) and the synthetic-vs-real gap is small.
//
// Pure additive test support. Nothing here is referenced by the product; it lives only to feed
// `PerfBenchmarkTests` (env-gated behind PERF=1) and could feed future perf work.
enum PerfFixture {

    /// Everything the benchmark needs, computed once. `blobs` are the raw source strings (path → text)
    /// that drive the analyze pipeline without touching disk; the maps mirror what `Analyzer.run` would
    /// hold after a full analysis; `board` is the assembled scene for the render stage.
    struct Corpus {
        let repo: RepoModel
        let blobs: [(path: String, text: String)]            // analyze input (ordered, like RepoModel.files)
        let functionsByFile: [String: [FunctionSymbol]]
        let importsByFile: [String: [ImportSpec]]
        let contentsByFile: [String: [String]]               // raw lines (display/watcher cache mirror)
        let maskedByFile: [String: [String]]                 // strings/comments blanked (the body-scan input)
        let callEdges: [CallEdge]
        let externalRefs: [ExternalRef]
        let board: BuiltBoard

        var fileCount: Int { repo.files.count }
        var functionCount: Int { functionsByFile.values.reduce(0) { $0 + $1.count } }
        var importCount: Int { importsByFile.values.reduce(0) { $0 + $1.count } }
    }

    // A small pool of SHARED, short (>= 3 char so they qualify as `CallGraph` matchers) function names
    // reused across the whole corpus. These are what make the functions×matchers scan expensive on a real
    // repo: every file's body is tested against a matcher for each of these, and a name-only resolution
    // fans a call out to every same-named target. Mixed kinds (handler/factory verbs) so the classifier
    // and `ExternalClassifier`'s event-inference also see variety.
    private static let sharedNames = [
        "run", "get", "set", "update", "handle", "process", "fetch", "load", "save", "parse",
        "build", "make", "create", "render", "compute", "validate", "resolve", "encode", "decode", "apply",
        "onTap", "onChange", "handleClick", "makeView", "buildNode", "createStore",
    ]

    // External-effect tokens dropped into some bodies so `ExternalClassifier` finds real channels. One per
    // `ExternalChannel` so the classifier exercises each branch.
    private static let effectTokens = [
        "URLSession.shared.dataTask",   // network
        "FileManager.default.contents", // storage
        "print(\"step\")",              // console
        "Timer.scheduledTimer",         // timer
    ]

    /// Build the full corpus. `files` defaults to 5000; `dirs` to 200. Deterministic (seeded by index),
    /// so re-runs measure the same input.
    static func make(files fileTarget: Int = 5000, dirs dirCount: Int = 200) -> Corpus {
        let filesPerDir = max(1, fileTarget / dirCount)
        var fileEntries: [FileEntry] = []
        var blobs: [(path: String, text: String)] = []
        fileEntries.reserveCapacity(fileTarget)
        blobs.reserveCapacity(fileTarget)

        var fileIndex = 0
        outer: for d in 0..<dirCount {
            // Two- or three-level dir paths so the treemap has real nesting (≈200 leaf dirs under ~14 tops).
            let top = "pkg\(d % 14)"
            let mid = "mod\(d / 14)"
            let dir = "\(top)/\(mid)/dir\(d)"
            for _ in 0..<filesPerDir {
                if fileIndex >= fileTarget { break outer }
                let lang = fileIndex % 5            // 0,1,2 → swift ; 3 → ts ; 4 → py (Swift-heavy, like this repo)
                let ext = lang <= 2 ? "swift" : (lang == 3 ? "ts" : "py")
                let path = "\(dir)/file\(fileIndex).\(ext)"
                let text = source(for: fileIndex, module: d, ext: ext)
                let loc = text.reduce(into: 1) { acc, ch in if ch == "\n" { acc += 1 } }
                fileEntries.append(FileEntry(path: path, loc: loc, bytes: text.utf8.count))
                blobs.append((path, text))
                fileIndex += 1
            }
        }
        // Top up to the exact target if integer division left us short (keeps fileCount honest in the report).
        while fileEntries.count < fileTarget {
            let i = fileEntries.count
            let path = "pkg0/mod0/dir0/extra\(i).swift"
            let text = source(for: i, module: 0, ext: "swift")
            let loc = text.reduce(into: 1) { acc, ch in if ch == "\n" { acc += 1 } }
            fileEntries.append(FileEntry(path: path, loc: loc, bytes: text.utf8.count))
            blobs.append((path, text))
        }

        let repo = RepoModel(root: "/tmp/perf-synthetic", files: fileEntries)

        // Run the REAL extractors over the blobs to derive the maps (self-consistent ids/spans).
        var functionsByFile: [String: [FunctionSymbol]] = [:]
        var importsByFile: [String: [ImportSpec]] = [:]
        var contentsByFile: [String: [String]] = [:]
        for (path, text) in blobs {
            let syms = FunctionExtractor.extract(path: path, content: text)
            let imps = ImportExtractor.extract(path: path, content: text)
            if !syms.isEmpty { functionsByFile[path] = syms }
            if !imps.isEmpty { importsByFile[path] = imps }
            contentsByFile[path] = text.components(separatedBy: "\n")
        }
        var maskedByFile: [String: [String]] = [:]
        for (key, raw) in contentsByFile where functionsByFile[key] != nil {
            maskedByFile[key] = FunctionExtractor.maskedLines(raw, path: key)
        }

        // Call edges + effects over the masked bodies — the same inputs `Analyzer.run` feeds them.
        let callEdges = CallGraph.extract(functionsByFile: functionsByFile, contentsByFile: maskedByFile)
        var externalRefs: [ExternalRef] = []
        for (key, syms) in functionsByFile {
            let lines = maskedByFile[key] ?? []
            for s in syms {
                let lo = max(0, s.startLine - 1), hi = min(lines.count, s.endLine)
                guard lo < hi else { continue }
                externalRefs.append(contentsOf: ExternalClassifier.classify(s, bodyLines: Array(lines[lo..<hi])))
            }
        }

        let board = BoardScene.build(repo: repo, functionsByFile: functionsByFile, importsByFile: importsByFile,
                                     callEdges: callEdges, externalRefs: externalRefs, mode: .function)

        return Corpus(repo: repo, blobs: blobs, functionsByFile: functionsByFile, importsByFile: importsByFile,
                      contentsByFile: contentsByFile, maskedByFile: maskedByFile, callEdges: callEdges,
                      externalRefs: externalRefs, board: board)
    }

    // MARK: - Per-file source synthesis

    /// A realistic-ish source file with ≈8 functions and ≈4 imports. Bodies reference several SHARED names
    /// (so the call graph has cross-file fan-out) plus a couple of file-unique names, and ~1/3 of files
    /// sprinkle an effect token. Swift bodies are valid enough for SwiftSyntax (ParserKit) to parse; the
    /// TS/Python forms match the heuristic extractors' shapes.
    private static func source(for i: Int, module: Int, ext: String) -> String {
        switch ext {
        case "ts":   return tsSource(i, module: module)
        case "py":   return pySource(i, module: module)
        default:     return swiftSource(i, module: module)
        }
    }

    private static func swiftSource(_ i: Int, module: Int) -> String {
        var s = "import Foundation\nimport simd\n"
        if i % 2 == 0 { s += "import os\n" }
        if i % 3 == 0 { s += "import Combine\n" }
        s += "\n"
        let names = funcNames(for: i, module: module, count: 8)
        for (j, name) in names.enumerated() {
            let effect = (i + j) % 3 == 0 ? "    _ = \(effectTokens[(i + j) % effectTokens.count])\n" : ""
            s += "func \(name)(_ x: Int) -> Int {\n"
            s += "    var total = x\n"
            for c in callees(in: names, i: i, j: j) { s += "    total += \(c)(total)\n" }
            s += effect
            s += "    return total\n"
            s += "}\n\n"
        }
        return s
    }

    private static func tsSource(_ i: Int, module: Int) -> String {
        var s = "import { foo } from './local\(i % 7)'\n"
        s += "import * as React from 'react'\n"
        if i % 2 == 0 { s += "import axios from 'axios'\n" }
        s += "\n"
        let names = funcNames(for: i, module: module, count: 8)
        for (j, name) in names.enumerated() {
            let effect = (i + j) % 3 == 0 ? "  console.log('step')\n" : ""
            s += "export function \(name)(x: number): number {\n"
            s += "  let total = x\n"
            for c in callees(in: names, i: i, j: j) { s += "  total += \(c)(total)\n" }
            s += effect
            s += "  return total\n"
            s += "}\n\n"
        }
        return s
    }

    private static func pySource(_ i: Int, module: Int) -> String {
        var s = "import os\nimport sys\n"
        if i % 2 == 0 { s += "import requests\n" }
        s += "\n"
        let names = funcNames(for: i, module: module, count: 8)
        for (j, name) in names.enumerated() {
            let effect = (i + j) % 3 == 0 ? "    print('step')\n" : ""
            s += "def \(name)(x):\n"
            s += "    total = x\n"
            for c in callees(in: names, i: i, j: j) { s += "    total += \(c)(total)\n" }
            s += effect
            s += "    return total\n\n"
        }
        return s
    }

    /// The 8 function names for file `i` in `module`: a deterministic blend of SHARED pool names (so the same
    /// names recur across files — the matcher hot path) and a couple of MODULE-scoped names.
    ///
    /// Why this name distribution: `CallGraph.buildIndex` makes one regex matcher per DISTINCT name, and
    /// `edges(forFile:)` tests every function body against all of them — the O(functions × distinct-names) hot
    /// path. Real repos reuse names heavily, so distinct names grow far slower than files (a 5000-file repo has
    /// on the order of hundreds–low-thousands of distinct function names, not 5000×). Drawing unique names from
    /// a small PER-MODULE pool keeps the matcher count realistic (≈ shared pool + dirs × few) instead of
    /// exploding to 2× the file count. Both the shared names (recur repo-wide) and module-scoped names (recur
    /// across the module's ~25 files) feed that matcher set.
    private static func funcNames(for i: Int, module: Int, count: Int) -> [String] {
        var out: [String] = []
        for j in 0..<count {
            if j < count - 2 {
                out.append(sharedNames[(i * 7 + j * 3) % sharedNames.count])
            } else {
                // Module-scoped name: recurs across the ~25 files of this module (bounds distinct names).
                out.append("mod\(module)fn\(j)")
            }
        }
        return out
    }

    /// The 3 callee names for the j-th function of file `i`, drawn from the file's OWN names so the call
    /// resolves SAME-FILE — exactly one edge per call (`edges(forFile:)`'s `sameFile` branch).
    ///
    /// This is the deliberate, realistic choice that keeps the edge SET bounded (≈ functions × 3) while the
    /// expensive part — the functions×matchers regex SCAN — is fully preserved: every body still contains
    /// shared + module names, so every matcher still fires across every body (the cost we're measuring).
    /// What we DON'T do is route calls through the shared pool with no same-file definition: that triggers
    /// `CallGraph`'s documented name-only OVER-LINKING (one call → an edge to EVERY same-named function
    /// repo-wide), which at 5000 files fans a single `run()` out to the hundreds of files defining `run` and
    /// produces tens of millions of `CallEdge`s — gigabytes of `String`-keyed edges that swamp RAM and make
    /// the run measure swap, not compute. Same-file resolution mirrors how most real calls bind, gives a
    /// representative edge count, and isolates the matcher-scan cost cleanly. (A future variant could dial in
    /// a small, BOUNDED cross-file fraction to also stress the fan-out path without the blow-up.)
    private static func callees(in names: [String], i: Int, j: Int) -> [String] {
        guard !names.isEmpty else { return [] }
        var out: [String] = []
        for k in 0..<3 {
            out.append(names[(i + j * 3 + k * 5) % names.count])
        }
        return out
    }
}

// MARK: - Resident-memory probe

/// Coarse process resident-memory reading via `task_info` (the same `mach_task_basic_info.resident_size`
/// Activity Monitor's "Real Mem" approximates). Used for the rough memory-delta line in the report — it's
/// a whole-process number, so it's only meaningful as a BEFORE/AFTER delta around a single allocation, and
/// only down to ~MB granularity. Returns 0 if the call fails (the report then prints "n/a").
enum PerfMemory {
    static func residentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.resident_size : 0
    }

    static func mb(_ bytes: UInt64) -> Double { Double(bytes) / (1024 * 1024) }
}
