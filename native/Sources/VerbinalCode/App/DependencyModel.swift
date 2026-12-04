// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// The model's side of dependency rules (C7): judging the island links, and saying which break a rule and why.
extension AppModel {
    /// One island link that breaks a rule, with the file-level dependencies behind it.
    struct RuleBreak: Equatable {
        let from: String, to: String
        let weight: Int
        let rule: DependencyRule?   // nil: the default (deny) — no rule names it
        let files: [(from: String, to: String)]
        static func == (a: RuleBreak, b: RuleBreak) -> Bool { a.from == b.from && a.to == b.to && a.weight == b.weight && a.rule == b.rule }
    }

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

    /// The links that break a rule, heaviest first, each with the files behind it.
    func ruleBreaks() -> [RuleBreak] {
        let set = overlay.dependencyRules
        guard basesMode, !set.isEmpty else { return [] }
        let keyByFile = effectivePartition.keyByFile
        var filesByPair: [String: [(String, String)]] = [:]
        for e in directedFileEdges {
            guard let a = keyByFile[e.from], let b = keyByFile[e.to], a != b else { continue }
            filesByPair[a + "\t" + b, default: []].append((e.from, e.to))
        }
        return effectivePartition.links.compactMap { l -> RuleBreak? in
            guard l.from != l.to else { return nil }
            let v = set.verdict(from: ruleSubject(l.from), to: ruleSubject(l.to))
            guard v.verdict == .breaks else { return nil }
            let files = (filesByPair[l.from + "\t" + l.to] ?? []).sorted { ($0.0, $0.1) < ($1.0, $1.1) }
            return RuleBreak(from: l.from, to: l.to, weight: l.weight, rule: v.rule, files: files.map { (from: $0.0, to: $0.1) })
        }.sorted { $0.weight > $1.weight }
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
