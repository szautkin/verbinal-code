// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// Which dependencies an architecture allows (C7) — declared by the person or an assistant, never built in. No
/// architecture is named in code: layered, hexagonal, MVC, a pipeline are each a few rules over island tags.
///
/// A rule names the islands a dependency goes FROM and TO by a selector — an island id, `tag:<word>`,
/// `kind:slab|base`, or `*` — and whether it is allowed. The FIRST rule that matches decides; a dependency no rule
/// names follows the default (allow: neutral; deny: a break).
struct DependencyRule: Codable, Equatable, Sendable {
    var from: String
    var to: String
    var allow: Bool
    var why: String?
}

struct DependencyRuleSet: Codable, Equatable, Sendable {
    var rules: [DependencyRule] = []
    var defaultAllow = true
    var isEmpty: Bool { rules.isEmpty && defaultAllow }

    /// The three verdicts an island link can have.
    enum Verdict: Int, Sendable { case breaks = -1, uncovered = 0, allowed = 1 }

    /// Does `selector` name the island `key` (called `name`, tagged `tags`)?
    static func matches(_ selector: String, key: String, name: String, tags: [String]) -> Bool {
        if selector == "*" { return true }
        if selector.hasPrefix("tag:") { return tags.contains(String(selector.dropFirst(4)).lowercased()) }
        if selector == "kind:slab" { return key.isSlabKey }
        if selector == "kind:base" { return !key.isSlabKey }
        return selector == key || selector.caseInsensitiveCompare(name) == .orderedSame
    }

    /// Whether a selector is well formed. (Whether an id names an island on this board is the model's to say.)
    static func isSelectorSyntax(_ s: String) -> Bool {
        s == "*" || s == "kind:slab" || s == "kind:base" || (s.hasPrefix("tag:") && s.count > 4) || s.hasPrefix("slab:") || s.hasPrefix("base:")
    }

    /// The verdict on a dependency from island `a` to island `b`, and the rule that gave it (nil: the default).
    func verdict(from a: (key: String, name: String, tags: [String]), to b: (key: String, name: String, tags: [String]))
        -> (verdict: Verdict, rule: DependencyRule?) {
        for r in rules where Self.matches(r.from, key: a.key, name: a.name, tags: a.tags)
                           && Self.matches(r.to, key: b.key, name: b.name, tags: b.tags) {
            return (r.allow ? .allowed : .breaks, r)
        }
        return (defaultAllow ? .uncovered : .breaks, nil)
    }
}
