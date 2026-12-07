// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// The model's side of dependency rules (C7): judging the island links, and saying which break a rule and why.
extension AppModel {
    /// One island link that breaks a rule, with the file-level dependencies behind it.
    /// Two files, and how many calls or imports run from one to the other.
    struct FilePair: Equatable {
        let from: String, to: String
        let edges: Int
    }

    struct RuleBreak: Equatable {
        let from: String, to: String
        let weight: Int
        let rule: DependencyRule?   // nil: the default (deny) — no rule names it
        /// Each file pair once, heaviest first (QA3-03: one row per call repeated a pair a dozen times, and the first
        /// 50 rows then left real pairs out).
        let files: [FilePair]
        var edgeCount: Int { files.reduce(0) { $0 + $1.edges } }
    }

    /// What a file link is on this board: calls (the call graph), or imports (a repository too big for one).
    var fileLinkWord: String { usesStructuralPartition ? "import" : "call" }

    private func ruleSubject(_ key: String) -> (key: String, name: String, tags: [String]) {
        (key, islandDisplayName(key), islandTags(key))
    }

    /// Every island link's verdict, keyed "from\tto" — what the board colours by. Empty when there are no rules.
    func islandLinkVerdicts() -> [String: Int] {
        let set = overlay.dependencyRules
        guard basesMode, !set.isEmpty else { return [:] }
        var out: [String: Int] = [:]
        for l in effectivePartition.links where l.from != l.to {
            out[l.from + "\t" + l.to] = set.verdict(from: ruleSubject(l.from), to: ruleSubject(l.to)).verdict.rawValue
        }
        return out
    }

    /// The links that break a rule, heaviest first, each with the files behind it. Memoized on `RuleBreaksKey` so
    /// spatial/visual blueprint edits and repeated SwiftUI body reads are O(1).
    func ruleBreaks() -> [RuleBreak] {
        let set = overlay.dependencyRules
        guard basesMode, !set.isEmpty else { return [] }
        return ruleBreaksMemo.value(for: ruleBreaksKey()) {
            let part = effectivePartition
            let keyByFile = part.keyByFile
            // island pair → file pair → how many calls or imports
            var filesByPair: [String: [String: (from: String, to: String, edges: Int)]] = [:]
            for e in directedFileEdges {
                guard let a = keyByFile[e.from], let b = keyByFile[e.to], a != b else { continue }
                let fileKey = e.from + "\t" + e.to
                filesByPair[a + "\t" + b, default: [:]][fileKey, default: (e.from, e.to, 0)].edges += max(1, e.w)
            }
            return part.links.compactMap { l -> RuleBreak? in
                guard l.from != l.to else { return nil }
                let v = set.verdict(from: ruleSubject(l.from), to: ruleSubject(l.to))
                guard v.verdict == .breaks else { return nil }
                let files = (filesByPair[l.from + "\t" + l.to] ?? [:]).values
                    .sorted { ($1.edges, $0.from, $0.to) < ($0.edges, $1.from, $1.to) }
                    .map { FilePair(from: $0.from, to: $0.to, edges: $0.edges) }
                return RuleBreak(from: l.from, to: l.to, weight: l.weight, rule: v.rule, files: files)
            }.sorted { $0.weight > $1.weight }
        }
    }

    func setDependencyRules(_ set: DependencyRuleSet) {
        guard overlay.dependencyRules != set else { return }
        overlay.dependencyRules = set
        overlayChanged()
    }

    /// The files a set of breaks starts from — what the Slabs panel's "N rule breaks" selects.
    func selectRuleBreakFiles() {
        let files = Set(ruleBreaks().flatMap { $0.files.map(\.from) })
        if !files.isEmpty { selection = Set(files.map(NodeID.file)) }
    }
}
