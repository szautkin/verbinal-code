// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import CryptoKit
import TestSupport
@testable import VerbinalCode

/// The topology is set in stone (the user, 2026-12-09: "the same repo opened in different apps/times, users, with
/// default settings should draw/render the same topology… people can recognize and find their part of code right away
/// just by looking at the map… no randomness").
///
/// A fixed repository — folders, sizes, imports — is opened with default settings and its map is fingerprinted: which
/// files each island holds, where each island lies, where every file stands. The fingerprint is PINNED. Every test run
/// is a fresh process with a fresh hash seed, so an unsorted walk of a dictionary or a set anywhere in the layout fails
/// here sooner or later; an intended change to the rules fails here at once, and its new pin is a deliberate edit.
/// Cross-process and cross-path checks on real repos: `qa_test/topology_stability.sh`.
@MainActor
final class TopologyIsSetInStoneTests: XCTestCase {
    /// The map of the fixed repository below. Change it ONLY with a change to the topology rules, said in the commit.
    static let pinned = "b5cccea829d1b5911de1b771427e1a4a2380b1f3c9fa855ce0c016880b3d74d4"

    func testTheSameRepoDrawsTheSameMap() async throws {
        let root = try TempDir.make("verbinal-stone-")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: root) }
        // Five areas of a small product, with imports between them — enough to make islands and offsets nontrivial.
        let areas = ["app": 34, "core": 41, "net": 27, "ui": 52, "tools": 19]
        for (area, n) in areas.sorted(by: { $0.key < $1.key }) {
            for i in 0..<n {
                let dir = "\(area)/\(["a", "b", "c"][i % 3])"
                let deps = areas.keys.sorted().filter { $0 != area }.enumerated().filter { ($0.offset + i) % 3 == 0 }.map(\.element)
                let body = deps.map { "import { f\(i % 7) } from \"../../\($0)/a/m\(i % 7)\";" }.joined(separator: "\n")
                    + "\nexport function m\(i)() {\n" + String(repeating: "  work();\n", count: 3 + (i * 7) % 40) + "}\n"
                let full = "\(root)/\(dir)/m\(i).ts"
                try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try body.write(toFile: full, atomically: true, encoding: .utf8)
            }
        }
        let paths = try FileManager.default.subpathsOfDirectory(atPath: root).filter { $0.hasSuffix(".ts") }.sorted()
        let repo = RepoModel(root: root, files: paths.compactMap { RepoLoader.statFile(root: root, path: $0) })
        let m = AppModel(defaults: ephemeralDefaults("stone-\(UUID().uuidString)"), autoLoadOnInit: false, liveWatcher: false)
        m.setRepo(repo, watch: false)
        guard case .full(let a) = await Analyzer.run(repo: repo, readRoot: root, live: false, freshOnly: true,
                                                     analysisStore: nil, progress: { _ in }) else { return XCTFail("no analysis") }
        m.functionsByFile = a.functionsByFile; m.importsByFile = a.importsByFile
        m.callEdges = a.callEdges; m.externalRefs = a.externalRefs
        let board = BoardScene.build(try XCTUnwrap(m.geometryBuildRequest()))

        func r(_ v: Float) -> Int { Int((v * 100).rounded()) }
        var lines: [String] = []
        for b in m.basePartition.bases.sorted(by: { $0.id < $1.id }) { lines.append("island \(b.id) \(b.files.sorted().joined(separator: ","))") }
        for (k, b) in board.plateBounds.sorted(by: { $0.key < $1.key }) { lines.append("plate \(k) \(r(b.x)) \(r(b.z)) \(r(b.w)) \(r(b.d))") }
        for (p, o) in m.memberFileOffsets().sorted(by: { $0.key < $1.key }) { lines.append("file \(p) \(r(o.x)) \(r(o.y))") }
        lines += board.picks.map { "\(NodeID.of($0.target)) \(r($0.mn.x)) \(r($0.mn.z)) \(r($0.mx.x)) \(r($0.mx.z))" }.sorted()
        let digest = SHA256.hash(data: Data(lines.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertGreaterThan(m.basePartition.bases.count, 1, "a map with islands")
        XCTAssertEqual(digest, Self.pinned, "the map moved — the topology is set in stone: a rule change must re-pin it on purpose")
    }
}
