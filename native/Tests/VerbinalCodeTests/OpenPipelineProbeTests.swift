// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import Metal
import simd
import TestSupport
@testable import VerbinalCode

/// Where an OPEN spends its time, stage by stage — the measurement behind the optimization plan
/// (dev_info/optimization-plan-2026-12.md). Point it at a checkout:
///
///   VERBINAL_SCALE_REPO=/path/to/repo [VERBINAL_SCALE_CAP=6000|all] swift test -c release --filter OpenPipelineProbeTests
///
/// It runs what the app runs on an open, in order, each on a clock: list + stat (+ the line count) · analysis cold
/// (every file parsed) · the snapshot written · analysis WARM (the snapshot read back, then the source re-read) ·
/// partition · treemap · per-file offsets · scene build · GPU prepare. Nothing is shared between the cold and warm
/// runs but the snapshot on disk, as across two launches.
final class OpenPipelineProbeTests: XCTestCase {
    @MainActor
    func testWhereAnOpenSpendsItsTime() async throws {
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_SCALE_REPO"],
              FileManager.default.fileExists(atPath: root) else {
            throw XCTSkip("set VERBINAL_SCALE_REPO=<repo path> to run the open-pipeline probe")
        }
        let capEnv = ProcessInfo.processInfo.environment["VERBINAL_SCALE_CAP"] ?? "6000"
        let cap = capEnv == "all" ? RepoLoader.noFileLimit : (Int(capEnv) ?? 6000)
        var t = CFAbsoluteTimeGetCurrent()
        var rows: [(String, Double)] = []
        func lap(_ what: String) {
            let now = CFAbsoluteTimeGetCurrent()
            rows.append((what, (now - t) * 1000)); print(String(format: "[open] %-46@ %9.0f ms", what as NSString, (now - t) * 1000))
            t = now
        }

        // 1. List + stat. Past the 6000 default the app takes the fast path (size/42 estimate, no read).
        guard let repo = RepoLoader.loadOutcome(root: root, maxFiles: cap)?.model else { XCTFail("no repo"); return }
        let bytes = repo.files.reduce(0) { $0 + $1.bytes }
        lap("list + stat \(repo.files.count) files (\(bytes / 1_048_576) MB)")

        // 2. Cold analysis, timed phase by phase through its own progress beats.
        let storeRoot = try TempDir.make("verbinal-open-probe-")
        defer { try? FileManager.default.removeItem(atPath: storeRoot) }
        let store = try XCTUnwrap(AnalysisStore(url: URL(fileURLWithPath: storeRoot + "/analysis.sqlite")))
        final class Phases: @unchecked Sendable {
            var marks: [(String, CFAbsoluteTime)] = []
            let lock = NSLock()
            func mark(_ s: String) { lock.lock(); if marks.last?.0 != s { marks.append((s, CFAbsoluteTimeGetCurrent())) }; lock.unlock() }
        }
        let phases = Phases()
        let coldStart = CFAbsoluteTimeGetCurrent()
        let cold = await Analyzer.run(repo: repo, readRoot: root, live: true, freshOnly: true, analysisStore: store,
                                      progress: { p in phases.mark(p.phase.rawValue) })
        store.flush()
        let coldEnd = CFAbsoluteTimeGetCurrent()
        var prev = coldStart
        for (i, m) in phases.marks.enumerated() {
            let next = i + 1 < phases.marks.count ? phases.marks[i + 1].1 : coldEnd
            print(String(format: "[open]    cold · %-36@ %9.0f ms", m.0 as NSString, (next - m.1) * 1000))
            prev = next
        }
        _ = prev
        guard case .full(let result) = cold else { XCTFail("cold analysis did not run"); return }
        let fns = result.functionsByFile.values.reduce(0) { $0 + $1.count }
        lap("analysis COLD (\(fns) functions, \(result.callEdges.count) calls, \(result.externalRefs.count) I/O)")
        let dbBytes = ["analysis.sqlite", "analysis.sqlite-wal"].reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: storeRoot + "/" + $1)[.size] as? Int) ?? 0) }
        print(String(format: "[open]    analysis store on disk: %.1f MB (%d files kept)", Double(dbBytes) / 1_048_576, store.count))

        // 3. A reopen: the store opened afresh (its index read from disk), as a new launch would, then the analysis —
        // nothing changed, so nothing is read.
        t = CFAbsoluteTimeGetCurrent()
        let reopened = try XCTUnwrap(AnalysisStore(url: URL(fileURLWithPath: storeRoot + "/analysis.sqlite")))
        lap("store reopened (\(reopened.count) files indexed)")
        let warm = await Analyzer.run(repo: repo, readRoot: root, live: true, freshOnly: false, analysisStore: reopened,
                                      progress: { _ in })
        if case .full(let w) = warm { lap("analysis WARM (unchanged tree): \(w.kept) kept, \(w.read) read") }

        // 4. One file re-saved (a new stamp): that file is read, no other.
        if let i = repo.files.firstIndex(where: { FunctionExtractor.handles(path: $0.path) }) {
            var files = repo.files
            files[i].mtime += 1
            let one = await Analyzer.run(repo: RepoModel(root: repo.root, files: files), readRoot: root, live: true,
                                         freshOnly: false, analysisStore: reopened, progress: { _ in })
            if case .full(let o) = one { lap("analysis after ONE file changed: \(o.kept) kept, \(o.read) read") }
        }
        reopened.flush()

        // 4b. The next listing: line counts the store kept at the same stamps are not counted again (plan C2).
        t = CFAbsoluteTimeGetCurrent()
        let relisted = RepoLoader.loadOutcome(root: root, maxFiles: cap, knownLOC: { p, st in reopened.loc(p, at: st) })
        lap("list + stat AGAIN, line counts from the store (\(relisted?.model.files.count ?? 0) files)")

        // 4c. A federation reads islands on demand (dissect, enter): the biggest island, the first time and again.
        if Analyzer.skipsCallGraph(fileCount: repo.files.count) {
            let top = Dictionary(grouping: repo.files, by: { $0.path.split(separator: "/").first.map(String.init) ?? "" })
                .max { $0.value.count < $1.value.count }!
            let islandStore = try XCTUnwrap(AnalysisStore(url: URL(fileURLWithPath: storeRoot + "/island.sqlite")))
            t = CFAbsoluteTimeGetCurrent()
            let first = AppModel.parseOnDemand(top.value, root: root, store: islandStore)
            lap("island \(top.key) read on demand, FIRST time (\(first.read) read, \(first.kept) kept)")
            islandStore.flush()
            let again = try XCTUnwrap(AnalysisStore(url: URL(fileURLWithPath: storeRoot + "/island.sqlite")))
            lap("island store reopened")
            let second = AppModel.parseOnDemand(top.value, root: root, store: again)
            lap("island \(top.key) read on demand AGAIN (\(second.read) read, \(second.kept) kept)")
        }

        // 5. The layout and the scene, as the app's islands view builds them.
        let part = BaseClustering.structural(files: repo.files.map { (path: $0.path, weight: $0.loc) })
        lap("partition (\(part.bases.count) islands)")
        let tree = GlobalTreemap(repo: repo)
        lap("global treemap")
        let offsets = BoardLayout.baseFileOffsets(repo: repo, baseByFile: part.baseByFile, centers: tree.centers) ?? [:]
        lap("per-file offsets")
        let board = BoardScene.build(BoardBuildRequest(
            repo: repo, functionsByFile: result.functionsByFile, importsByFile: result.importsByFile,
            callEdges: result.callEdges, externalRefs: result.externalRefs, legend: .default, offsets: offsets,
            visibleTiers: [.surface], paradigmHue: false, platesActive: true, baseOf: part.baseByFile,
            collapsedBases: [], mode: .function, globalTreemap: tree))
        let instances = board.instancesByClass.values.reduce(0) { $0 + $1.count }
        lap("scene build, functions view (\(instances) instances, \(board.picks.count) picks)")
        if let device = MTLCreateSystemDefaultDevice() {
            _ = PreparedScene.make(board, device: device)
            lap("GPU prepare")
        }
        let total = rows.filter { !$0.0.hasPrefix("analysis WARM") && !$0.0.hasPrefix("analysis after") }.reduce(0) { $0 + $1.1 }
        print(String(format: "[open] COLD open, compute only (no UI): %.0f ms", total))
    }
}
