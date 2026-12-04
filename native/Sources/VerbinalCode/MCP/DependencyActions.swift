// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// `set_dependency_rules` / `list_dependency_rules` / `check_dependencies` (C7).
extension AppActions {
    /// Replaces the rules (declarative). Selectors: an island id or name (kept as its id — names change), `tag:<word>`,
    /// `kind:slab|base`, `*`. Every rule is checked first; a bad one changes nothing.
    func setDependencyRules(_ a: [String: Any]) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        guard m.basesMode else { return fail("dependency rules judge the island links — set_bases(on: true) first") }
        let raw = a["rules"] as? [Any] ?? []
        var rules: [DependencyRule] = []
        var bad: [String] = []
        func selector(_ s: String, _ where_: String) -> String? {
            if DependencyRuleSet.isSelectorSyntax(s), !(s.hasPrefix("slab:") || s.hasPrefix("base:")) { return s }
            switch resolveIslandKey(s) {
            case .key(let k): return k
            case .error(let why): bad.append("\(where_): \(ToolOutcome.isFailure(why) ? String(why.dropFirst(ToolOutcome.failureMark.count)) : why) (or use tag:…, kind:slab|base, *)"); return nil
            }
        }
        for (i, r) in raw.enumerated() {
            guard let d = r as? [String: Any], let from = d["from"] as? String, let to = d["to"] as? String else {
                bad.append("rule \(i + 1) needs from and to"); continue
            }
            let allow: Bool
            if let b = d["allow"] as? Bool { allow = b } else if let s = d["allow"] as? String, ["allow", "deny"].contains(s) { allow = s == "allow" }
            else { bad.append("rule \(i + 1): allow is true / false"); continue }
            let extra = Set(d.keys).subtracting(["from", "to", "allow", "why"])
            if !extra.isEmpty { bad.append("rule \(i + 1): unknown \(extra.sorted().joined(separator: ", ")) — a rule is {from, to, allow, why?}"); continue }
            guard let f = selector(from, "rule \(i + 1) from"), let t = selector(to, "rule \(i + 1) to") else { continue }
            rules.append(DependencyRule(from: f, to: t, allow: allow, why: (d["why"] as? String).flatMap { $0.isEmpty ? nil : $0 }))
        }
        let def = a["default"] as? String ?? "allow"
        if !["allow", "deny"].contains(def) { bad.append("default is allow or deny") }
        guard bad.isEmpty else { return fail("nothing changed — " + bad.joined(separator: "; ")) }
        m.setDependencyRules(DependencyRuleSet(rules: rules, defaultAllow: def == "allow"))
        let breaks = m.ruleBreaks()
        return "\(rules.count) rule\(rules.count == 1 ? "" : "s"), default \(def) — \(breaks.count) island link\(breaks.count == 1 ? "" : "s") break\(breaks.count == 1 ? "s" : "") them (check_dependencies names the files)"
    }

    func listDependencyRules() -> String {
        let set = m.overlay.dependencyRules
        return json(["default": set.defaultAllow ? "allow" : "deny",
                     "rules": set.rules.map { r -> [String: Any] in
                         var d: [String: Any] = ["from": r.from, "to": r.to, "allow": r.allow]
                         if let w = r.why { d["why"] = w }
                         return d
                     },
                     "breaks": m.ruleBreaks().count])
    }

    /// Each island link that breaks a rule, with the imports or calls behind it and the rule's why.
    func checkDependencies() -> String {
        guard m.basesMode else { return fail("dependency rules judge the island links — set_bases(on: true) first") }
        guard !m.overlay.dependencyRules.isEmpty else { return fail("no dependency rules yet — set_dependency_rules first") }
        let breaks = m.ruleBreaks()
        let word = m.fileLinkWord + "s"
        return json(["breaks": breaks.map { b -> [String: Any] in
            // Each file pair once, with how many calls or imports it carries — heaviest first, at most 50 (QA3-03).
            var d: [String: Any] = ["from": b.from, "fromName": m.islandDisplayName(b.from), "to": b.to, "toName": m.islandDisplayName(b.to),
                                    "weight": b.weight, "pairs": b.files.count, word: b.edgeCount,
                                    "files": b.files.prefix(50).map { ["from": $0.from, "to": $0.to, word: $0.edges] }]
            if let r = b.rule { d["rule"] = "\(r.from) → \(r.to): \(r.allow ? "allow" : "deny")"; if let w = r.why { d["why"] = w } }
            else { d["rule"] = "default: deny" }
            return d
        }, "count": breaks.count])
    }
}
