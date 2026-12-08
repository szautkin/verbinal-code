// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// Where a planned part stands (spec page 06 §2), worked out from the repository on every analysis — never stored (R3),
/// so the board never says a part is done when it isn't:
///   planned      no code on its slab yet — a ghost
///   building     an assistant said it is on it — a breathing ghost
///   implemented  code stands on its slab
///   verified     …and nothing is wrong with it: no gap in its spec, no broken rule into or out of it
enum BlueprintLifecycle: String, Codable, CaseIterable, Sendable {
    case planned, building, implemented, verified
    var label: String { rawValue.uppercased() }
}

/// The convergence check (spec page 07, Phase 4): the blueprint against the live code — what each part has on its slab,
/// which dependency rules its code breaks (with the file pairs), and its lifecycle. Pure: the model hands it the
/// counts, the breaks and the lint.
enum BlueprintVerifier {
    struct Break: Equatable, Sendable {
        let from: String            // the island the dependency leaves (a part's id when it is one)
        let to: String
        let why: String             // the rule's own words, or "no rule allows it"
        let files: [String]         // "a.swift → b.swift", heaviest first
    }
    struct State: Equatable, Sendable {
        let lifecycle: BlueprintLifecycle
        let files: Int
        let tests: Int              // test files on the part's slab or exercising its code
        let breaks: [Break]
        let gaps: Int               // lint findings on the part or its wires
    }

    /// Recognises a test file by its path or basename across Swift, TS/JS, Python, Go, Rust, Java and C#.
    static func isTestFile(_ path: String) -> Bool {
        let rawParts = path.split(separator: "/").map(String.init)
        if rawParts.dropLast().contains(where: { let d = $0.lowercased(); return d == "tests" || d == "test" || d == "__tests__" }) {
            return true
        }
        guard let rawFile = rawParts.last else { return false }
        let file = rawFile.lowercased()
        let rawStem = rawFile.split(separator: ".").first.map(String.init) ?? rawFile
        let stem = rawStem.lowercased()
        return file.contains(".test.") || file.contains(".spec.")
            || stem.hasPrefix("test_") || stem.hasSuffix("_test")
            || (rawStem.hasSuffix("Tests") && rawStem.count > 5)
            || (rawStem.hasSuffix("Test") && rawStem.count > 4)
    }

    /// Count distinct test files per island key: either colocated on the island or referencing a file on it.
    /// `only`: the islands to count for (the blueprint's parts) — the path test runs only on their files and on edges
    /// into them, not on every path of the repository (506,924 on Show all Chromium: 1.2 s on the main actor).
    static func testCounts(keyByFile: [String: String], edges: [(from: String, to: String, w: Int)],
                           only: Set<String>? = nil) -> [String: Int] {
        var seen: [String: Set<String>] = [:]
        for (path, key) in keyByFile where (only?.contains(key) ?? true) && isTestFile(path) {
            seen[key, default: []].insert(path)
        }
        for e in edges {
            guard let targetKey = keyByFile[e.to], only?.contains(targetKey) ?? true, isTestFile(e.from) else { continue }
            seen[targetKey, default: []].insert(e.from)
        }
        return seen.mapValues(\.count)
    }

    static func verify(_ g: BlueprintGraph, fileCount: [String: Int], testCount: [String: Int] = [:],
                       breaks: [Break], lint: [BlueprintDiagnostic]) -> [String: State] {
        var out: [String: State] = [:]
        for n in g.nodes {
            let slab = BlueprintProjection.slabID(n.id)
            let files = fileCount[slab] ?? 0
            let tests = testCount[slab] ?? 0
            let mine = breaks.filter { $0.from == n.id || $0.to == n.id }
            let wires = Set(g.edges.filter { $0.from == n.id || $0.to == n.id }.map(\.id))
            let gaps = lint.filter { $0.node == n.id || wires.contains($0.edge ?? "") }.count
            // Once code lands on the slab, files > 0 supersedes `building` (R3: derived from the repository).
            let lifecycle: BlueprintLifecycle =
                files == 0 ? (n.building ? .building : .planned)
                : (mine.isEmpty && gaps == 0) ? .verified : .implemented
            out[n.id] = State(lifecycle: lifecycle, files: files, tests: tests, breaks: mine, gaps: gaps)
        }
        return out
    }
}
