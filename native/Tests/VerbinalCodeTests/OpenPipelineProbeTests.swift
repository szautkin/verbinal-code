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
        let store = FileMetaRepoStore(root: URL(fileURLWithPath: storeRoot))
        let proj = store.createOrActivate(repoRoot: root, name: "probe", now: Date())
        final class Phases: @unchecked Sendable {
            var marks: [(String, CFAbsoluteTime)] = []
            let lock = NSLock()
            func mark(_ s: String) { lock.lock(); if marks.last?.0 != s { marks.append((s, CFAbsoluteTimeGetCurrent())) }; lock.unlock() }
        }
        let phases = Phases()
        let coldStart = CFAbsoluteTimeGetCurrent()
        let cold = await Analyzer.run(repo: repo, readRoot: root, live: true, freshOnly: true, projID: proj.id, store: store,
                                      progress: { p in phases.mark(p.phase.rawValue) }, paintWarm: { _ in })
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
        let snapURL = URL(fileURLWithPath: storeRoot).appendingPathComponent(proj.id).appendingPathComponent(Shard.snapshot.filename)
        let snapBytes = (try? FileManager.default.attributesOfItem(atPath: snapURL.path)[.size] as? Int) ?? 0
        print(String(format: "[open]    snapshot on disk: %.1f MB (gzipped JSON)", Double(snapBytes) / 1_048_576))

        // A federation (past the call-graph gate) writes no snapshot: a reopen IS a cold analysis. Don't hold two more
        // half-million-file analyses in memory to show it — that measured swap, not the app.
        let huge = Analyzer.skipsCallGraph(fileCount: repo.files.count)
        if huge { print("[open]    warm · no snapshot is written past \(Analyzer.maxCallGraphFiles) files: every reopen re-runs the cold analysis") }
        t = CFAbsoluteTimeGetCurrent()
        if !huge {
        // 3. Warm: what a reopen of an unchanged tree costs — the snapshot decoded, then every source file re-read.
        let warmStart = t
        final class Stamp: @unchecked Sendable { var painted: CFAbsoluteTime = 0 }
        let stamp = Stamp()
        let warm = await Analyzer.run(repo: repo, readRoot: root, live: true, freshOnly: false, projID: proj.id, store: store,
                                      progress: { _ in }, paintWarm: { _ in stamp.painted = CFAbsoluteTimeGetCurrent() })
        if case .warm = warm {
            print(String(format: "[open]    warm · snapshot load + decode (first paint) %9.0f ms", (stamp.painted - warmStart) * 1000))
            print(String(format: "[open]    warm · source re-read for the watcher    %9.0f ms", (CFAbsoluteTimeGetCurrent() - stamp.painted) * 1000))
        } else { print("[open]    warm · snapshot NOT valid — the warm path re-analysed") }
        lap("analysis WARM (unchanged tree)")

        // 4. One file changed: the whole-repo fingerprint fails → everything is parsed again.
        if let i = repo.files.firstIndex(where: { FunctionExtractor.handles(path: $0.path) }) {
            var files = repo.files
            files[i] = FileEntry(path: files[i].path, loc: files[i].loc + 1, bytes: files[i].bytes + 1)
            let touched = RepoModel(root: repo.root, files: files)
            let one = await Analyzer.run(repo: touched, readRoot: root, live: true, freshOnly: false, projID: proj.id, store: store,
                                         progress: { _ in }, paintWarm: { _ in })
            if case .full = one { lap("analysis after ONE file changed (full re-parse)") } else { lap("analysis after one file changed (warm)") }
        }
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
