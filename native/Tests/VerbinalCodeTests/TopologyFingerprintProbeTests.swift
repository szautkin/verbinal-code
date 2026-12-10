// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import CryptoKit
import TestSupport
@testable import VerbinalCode

/// The topology is set in stone: the same repository, default settings, draws the same map — in any process, on any
/// day, for anyone — so a person finds their code by its place. Swift seeds its hashing per PROCESS, so any layout step
/// that walks a dictionary or a set unsorted differs from launch to launch; only separate processes can catch it.
///
///   VERBINAL_SCALE_REPO=<repo> [VERBINAL_SCALE_CAP=6000|all] swift test --filter TopologyFingerprintProbeTests
///
/// prints `[topology] <sha>`; `qa_test/topology_stability.sh` runs it in several processes and compares.
final class TopologyFingerprintProbeTests: XCTestCase {
    @MainActor
    func testTheTopologyFingerprint() async throws {
        guard let root = ProcessInfo.processInfo.environment["VERBINAL_SCALE_REPO"],
              FileManager.default.fileExists(atPath: root) else {
            throw XCTSkip("set VERBINAL_SCALE_REPO=<repo path> to fingerprint its topology")
        }
        let capEnv = ProcessInfo.processInfo.environment["VERBINAL_SCALE_CAP"] ?? "6000"
        let cap = capEnv == "all" ? RepoLoader.noFileLimit : (Int(capEnv) ?? 6000)
        guard let repo = RepoLoader.loadOutcome(root: root, maxFiles: cap)?.model else { return XCTFail("no repo") }
        let m = AppModel(defaults: ephemeralDefaults("topology-\(UUID().uuidString)"), autoLoadOnInit: false, liveWatcher: false)
        m.setRepo(repo, watch: false)
        // The analysis a default open makes (none past the gate: a federation reads islands on demand).
        if !Analyzer.skipsCallGraph(fileCount: repo.files.count) {
            if case .full(let a) = await Analyzer.run(repo: repo, readRoot: root, live: false, freshOnly: true,
                                                      analysisStore: nil, progress: { _ in }) {
                m.functionsByFile = a.functionsByFile; m.importsByFile = a.importsByFile
                m.callEdges = a.callEdges; m.externalRefs = a.externalRefs
            }
        }
        let request = try XCTUnwrap(m.geometryBuildRequest())
        let board = BoardScene.build(request)

        // What a person sees as the map: the islands (which files each holds, where each lies) and every pick's box.
        func r(_ v: Float) -> Int { Int((v * 100).rounded()) }
        var lines: [String] = []
        for (key, b) in board.plateBounds.sorted(by: { $0.key < $1.key }) {
            lines.append("plate \(key) \(r(b.x)) \(r(b.z)) \(r(b.w)) \(r(b.d))")
        }
        for b in m.basePartition.bases.sorted(by: { $0.id < $1.id }) {
            lines.append("island \(b.id) \(b.files.sorted().joined(separator: ","))")
        }
        // …and where every file stands in it (its offset onto its island), collapsed or not.
        for (path, o) in m.memberFileOffsets().sorted(by: { $0.key < $1.key }) { lines.append("file \(path) \(r(o.x)) \(r(o.y))") }
        let picks = board.picks.map { p in "\(NodeID.of(p.target)) \(r(p.mn.x)) \(r(p.mn.z)) \(r(p.mx.x)) \(r(p.mx.z)) \(r(p.mx.y))" }.sorted()
        lines.append(contentsOf: picks)
        let digest = SHA256.hash(data: Data(lines.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
        print("[topology] \(digest) islands \(board.plateBounds.count) picks \(board.picks.count) files placed \(m.memberFileOffsets().count)")
        if let out = ProcessInfo.processInfo.environment["VERBINAL_TOPOLOGY_OUT"] {
            try lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
    }
}
