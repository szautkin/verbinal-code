import XCTest
@testable import VerbinalCode

/// The whole-repo call graph is SKIPPED above `Analyzer.maxCallGraphFiles`. At that size a checkout is a
/// federation of unrelated projects, so name matching mostly links things that merely share a word — and the
/// ~10M edges it still yields after the fan-out cap do not fit in memory alongside the rest of the analysis,
/// which is what turned a 4.4 s `CodeGraph.build` into 627 s. Structure comes from imports instead, which
/// `BaseClustering` already prefers. The threshold is injectable so this runs on a handful of files.
final class CallGraphScaleGateTests: XCTestCase {

    /// A repo whose files call each other across file boundaries, so a call graph WOULD be non-empty.
    private func makeRepo(_ n: Int) throws -> (root: String, model: RepoModel) {
        let root = NSTemporaryDirectory() + "verbinal-gate-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root + "/src", withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: root) }
        var entries: [FileEntry] = []
        for i in 0..<n {
            let body = """
            export function handler\(i)() {
              helper\((i + 1) % n)();
            }
            export function helper\(i)() {
              return \(i);
            }
            """
            let rel = "src/f\(i).ts"
            try body.write(toFile: root + "/" + rel, atomically: true, encoding: .utf8)
            entries.append(FileEntry(path: rel, loc: 6, bytes: body.utf8.count))
        }
        return (root, RepoModel(root: root, files: entries))
    }

    private func analyze(_ repo: (root: String, model: RepoModel), maxCallGraphFiles: Int) async -> Analyzer.AnalysisResult? {
        let store = FileMetaRepoStore(root: URL(fileURLWithPath: NSTemporaryDirectory() + "verbinal-gate-store-" + UUID().uuidString))
        let outcome = await Analyzer.run(repo: repo.model, readRoot: repo.root, live: false, freshOnly: true,
                                         projID: nil, store: store, maxCallGraphFiles: maxCallGraphFiles,
                                         progress: { _ in }, paintWarm: { _ in })
        guard case .full(let result) = outcome else { return nil }
        return result
    }

    func testUnderTheThresholdTheCallGraphIsBuilt() async throws {
        let repo = try makeRepo(6)
        let produced = await analyze(repo, maxCallGraphFiles: 1_000)
        let result = try XCTUnwrap(produced)
        XCTAssertFalse(result.functionsByFile.isEmpty, "functions are extracted either way")
        XCTAssertFalse(result.callEdges.isEmpty, "under the gate, cross-file calls resolve")
    }

    func testOverTheThresholdTheCallGraphIsSkippedButEverythingElseSurvives() async throws {
        let repo = try makeRepo(6)
        let produced = await analyze(repo, maxCallGraphFiles: 3)   // 6 files > 3
        let result = try XCTUnwrap(produced)
        XCTAssertTrue(result.callEdges.isEmpty, "over the gate, no whole-repo call graph is built")
        // Everything the board actually needs at this scale is still produced:
        XCTAssertFalse(result.functionsByFile.isEmpty, "functions still drive glyphs and the file cards")
        XCTAssertFalse(result.contentsByFile.isEmpty, "the source cache is still filled for function files")
    }

    /// Skipping must not cost the I/O classification — the sky channels are per-function and independent of
    /// the call graph, so they must survive the gate.
    func testEffectsSurviveTheGate() async throws {
        let root = NSTemporaryDirectory() + "verbinal-gate-fx-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root + "/src", withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: root) }
        var entries: [FileEntry] = []
        for i in 0..<5 {
            let body = "export function load\(i)() {\n  fetch(\"https://example.com\");\n}\n"
            let rel = "src/n\(i).ts"
            try body.write(toFile: root + "/" + rel, atomically: true, encoding: .utf8)
            entries.append(FileEntry(path: rel, loc: 3, bytes: body.utf8.count))
        }
        let produced = await analyze((root, RepoModel(root: root, files: entries)), maxCallGraphFiles: 2)
        let result = try XCTUnwrap(produced)
        XCTAssertTrue(result.callEdges.isEmpty, "gate is active")
        XCTAssertTrue(result.externalRefs.contains { $0.channel == .network },
                      "I/O classification is per-function and must survive the gate")
    }

    func testProductionThresholdMatchesTheAggregationThreshold() async {
        // One judgement — "this checkout is a federation, not a project" — drives both.
        let aggregate = await MainActor.run { AppModel.aggregateAboveFiles }
        XCTAssertEqual(Analyzer.maxCallGraphFiles, aggregate)
    }
}
