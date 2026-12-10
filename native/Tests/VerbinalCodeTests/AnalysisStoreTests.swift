// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import TestSupport
@testable import VerbinalCode

/// Optimization plan Phase B — compute once, reuse: a file's analysis is kept, keyed by its stamp, and never derived
/// again while the file is unchanged (dev_info/optimization-plan-2026-12.md).
final class AnalysisStoreTests: XCTestCase {
    private var root: String!
    override func setUpWithError() throws {
        root = try TempDir.make("verbinal-store-")
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root!) }
    }
    private func write(_ rel: String, _ text: String) throws {
        let full = root + "/" + rel
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: full, atomically: true, encoding: .utf8)
    }
    private func repo() -> RepoModel {
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: root))?.filter { $0.hasSuffix(".swift") || $0.hasSuffix(".ts") || $0.hasSuffix(".md") }.sorted() ?? []
        return RepoModel(root: root, files: paths.compactMap { RepoLoader.statFile(root: root, path: $0) })
    }
    private func storeURL() -> URL { URL(fileURLWithPath: root + "/.store/analysis.sqlite") }

    private let a = """
    import Foundation
    func alpha() {
        beta()
        let u = URL(string: "https://x")!
        _ = try? Data(contentsOf: u)
    }
    func gamma() { alpha() }
    """
    private let b = """
    func beta() {
        gamma()
        print("not a call: alpha(")
    }
    """

    func testARecordRoundTripsThroughItsBinaryForm() {
        let r = FileRecord.analyze(path: "src/a.swift", content: a)
        XCTAssertFalse(r.functions.isEmpty); XCTAssertFalse(r.refs.isEmpty); XCTAssertEqual(r.calls.count, r.functions.count)
        XCTAssertEqual(FileRecord.decode(r.encoded(), path: "src/a.swift"), r)
        XCTAssertNil(FileRecord.decode(Data([9, 9, 9]), path: "x"), "another format is re-derived, never misread")
    }

    /// The call graph from kept called names is the call graph from source — the same edges, by construction.
    func testTheCallGraphFromRecordsIsTheCallGraphFromSource() {
        let files = ["src/a.swift": a, "src/b.swift": b]
        let records = files.mapValues { _ in FileRecord() }.merging(files.map { ($0.key, FileRecord.analyze(path: $0.key, content: $0.value)) }) { $1 }
        let fbf = records.compactMapValues { $0.functions.isEmpty ? nil : $0.functions }
        let masked = files.mapValues { FunctionExtractor.maskedLines($0.components(separatedBy: "\n"), path: "x.swift") }
        let fromSource = Set(CallGraph.extract(functionsByFile: fbf, contentsByFile: masked))
        let index = CallGraph.buildIndex(functionsByFile: fbf)
        let fromRecords = Set(fbf.keys.flatMap { CallGraph.edges(symbols: fbf[$0]!, calls: records[$0]!.calls, index: index) })
        XCTAssertFalse(fromSource.isEmpty)
        XCTAssertEqual(fromRecords, fromSource)
        XCTAssertFalse(fromRecords.contains { $0.toID.contains("alpha") && $0.fromID.contains("beta") }, "a string is not a call")
    }

    func testTheStoreKeepsRowsAcrossAReopenAndAStampChangeMakesOneStale() throws {
        let s1 = try XCTUnwrap(AnalysisStore(url: storeURL()))
        let stamp = FileStamp(size: 10, mtime: 123, inode: 7)
        let rec = FileRecord.analyze(path: "a.swift", content: a)
        s1.put([.init(path: "a.swift", stamp: stamp, version: AnalysisVersion.of("a.swift"), loc: 7, record: rec.encoded()),
                .init(path: "gone.swift", stamp: stamp, version: AnalysisVersion.of("gone.swift"), loc: 1, record: nil)])
        s1.forget(keeping: ["a.swift"])
        s1.flush()
        let s2 = try XCTUnwrap(AnalysisStore(url: storeURL()))
        XCTAssertEqual(s2.count, 1)
        XCTAssertTrue(s2.isCurrent("a.swift", at: stamp))
        XCTAssertEqual(s2.loc("a.swift", at: stamp), 7)
        XCTAssertFalse(s2.isCurrent("a.swift", at: FileStamp(size: 10, mtime: 124, inode: 7)), "re-saved: stale")
        XCTAssertNil(s2.loc("a.swift", at: FileStamp(size: 11, mtime: 123, inode: 7)))
        XCTAssertFalse(s2.isCurrent("a.swift", at: FileStamp(size: 10, mtime: 0, inode: 0)), "an unstamped file is never a hit")
        XCTAssertEqual(s2.records(["a.swift"])["a.swift"].flatMap { FileRecord.decode($0, path: "a.swift") }, rec)
    }

    /// An open reads only what changed: the second analysis reads nothing, a re-saved file is the only one read —
    /// and the results are the same as reading everything.
    func testAReopenReadsNothingAndOneChangeReadsOne() async throws {
        try write("src/a.swift", a); try write("src/b.swift", b); try write("README.md", "# hi\n")
        let store = try XCTUnwrap(AnalysisStore(url: storeURL()))
        guard case .full(let cold)? = await analyze(repo(), store) else { return XCTFail("no analysis") }
        XCTAssertEqual(cold.read, 2); XCTAssertEqual(cold.kept, 0)
        store.flush()

        let reopened = try XCTUnwrap(AnalysisStore(url: storeURL()))
        guard case .full(let warm)? = await analyze(repo(), reopened) else { return XCTFail("no analysis") }
        XCTAssertEqual(warm.read, 0, "nothing changed: nothing read"); XCTAssertEqual(warm.kept, 2)
        XCTAssertEqual(warm.functionsByFile, cold.functionsByFile)
        XCTAssertEqual(Set(warm.callEdges), Set(cold.callEdges))
        XCTAssertEqual(Set(warm.externalRefs), Set(cold.externalRefs))
        XCTAssertEqual(reopened.loc("README.md", at: FileStamp(repo().files.first { $0.path == "README.md" }!)), 1,
                       "a doc's exact line count is kept too: the next listing reads none")

        try await Task.sleep(for: .milliseconds(5))
        try write("src/b.swift", b.replacingOccurrences(of: "gamma()", with: "alpha()"))
        guard case .full(let one)? = await analyze(repo(), reopened) else { return XCTFail("no analysis") }
        XCTAssertEqual(one.read, 1, "the re-saved file only"); XCTAssertEqual(one.kept, 1)
        XCTAssertTrue(one.callEdges.contains { $0.fromID.hasPrefix("src/b.swift#beta") && $0.toID.hasPrefix("src/a.swift#alpha") })

        guard case .full(let fresh)? = await analyze(repo(), reopened, fresh: true) else { return XCTFail("no analysis") }
        XCTAssertEqual(fresh.read, 2, "Reanalyze derives everything again")
    }

    private func analyze(_ r: RepoModel, _ store: AnalysisStore, fresh: Bool = false) async -> Analyzer.Outcome? {
        await Analyzer.run(repo: r, readRoot: root, live: true, freshOnly: fresh, analysisStore: store, progress: { _ in })
    }

    /// C2: a line count kept at this very stamp is not counted again — the file is not even read.
    func testTheListingTakesAKeptLineCountWithoutReading() throws {
        try write("doc.md", "one\ntwo\nthree\n")
        let first = try XCTUnwrap(RepoLoader.statFile(root: root, path: "doc.md"))
        XCTAssertEqual(first.loc, 3)
        let again = try XCTUnwrap(RepoLoader.statFile(root: root, path: "doc.md") { path, stamp in
            stamp == FileStamp(first) ? 42 : nil   // what the store would say at this stamp
        })
        XCTAssertEqual(again.loc, 42, "taken from what was kept, not counted")
        XCTAssertNotEqual(first.mtime, 0); XCTAssertNotEqual(first.inode, 0)
    }

    /// B4: an entered island's call graph from kept called names is the one from its source.
    func testAnIslandsCallGraphFromKeptNamesIsTheOneFromSource() {
        let files = ["tools/a.swift": a, "tools/b.swift": b]
        let records = files.map { ($0.key, FileRecord.analyze(path: $0.key, content: $0.value)) }
        let fbf = Dictionary(records.map { ($0.0, $0.1.functions) }, uniquingKeysWith: { x, _ in x })
        let fromSource = IslandCallGraph.build(islandFiles: Array(files.keys), functionsByFile: fbf, cachedLines: [:]) {
            files[$0]?.components(separatedBy: "\n")
        }
        let fromNames = IslandCallGraph.build(islandFiles: Array(files.keys), functionsByFile: fbf,
                                              calls: Dictionary(records.map { ($0.0, $0.1.calls) }, uniquingKeysWith: { x, _ in x }))
        XCTAssertFalse(fromSource.isEmpty)
        XCTAssertEqual(fromNames, fromSource)
    }

    /// A file too big to read keeps an empty record: an open doesn't try it again.
    func testAnUnreadableFileIsNotTriedOnEveryOpen() async throws {
        try write("src/ok.swift", a)
        try write("src/huge.swift", String(repeating: "// x\n", count: SourceRead.maxAnalyzedBytes / 4))
        let store = try XCTUnwrap(AnalysisStore(url: storeURL()))
        _ = await analyze(repo(), store)
        guard case .full(let again)? = await analyze(repo(), store) else { return XCTFail("no analysis") }
        XCTAssertEqual(again.read, 0, "neither file is read the second time")
    }

    /// B4: a rename re-links the call graph from every file's kept called names — no untouched file is read.
    func testARenameReLinksFromKeptNamesReadingNoSource() {
        let ra = FileRecord.analyze(path: "a.swift", content: a), rb = FileRecord.analyze(path: "b.swift", content: b)
        let fbf = ["a.swift": ra.functions, "b.swift": rb.functions]
        let index = CallGraph.buildIndex(functionsByFile: fbf)
        let edges = fbf.keys.flatMap { CallGraph.edges(symbols: fbf[$0]!, calls: ($0 == "a.swift" ? ra : rb).calls, index: index) }
        let base = IncrementalAnalysis.Result(functionsByFile: fbf, importsByFile: [:], contentsByFile: [:], callEdges: edges,
                                              externalRefs: ra.refs + rb.refs, callsByFile: ["a.swift": ra.calls, "b.swift": rb.calls])
        let renamed = FileRecord.analyze(path: "a.swift", content: a.replacingOccurrences(of: "func gamma()", with: "func delta()"))
        var asked: [String] = []
        let r = IncrementalAnalysis.patch(records: ["a.swift": renamed], removed: [], base: base) { asked.append($0); return nil }
        XCTAssertTrue(asked.isEmpty, "every file's called names were kept: nothing to derive")
        XCTAssertTrue(r.callEdges.contains { $0.fromID.hasPrefix("b.swift#beta") && $0.toID.hasPrefix("a.swift#alpha") } == false)
        XCTAssertFalse(r.callEdges.contains { $0.toID.contains("#gamma#") }, "the renamed function's old edges went")
        XCTAssertTrue(r.callEdges.contains { $0.fromID.hasPrefix("a.swift#delta") && $0.toID.hasPrefix("a.swift#alpha") })
    }
}
