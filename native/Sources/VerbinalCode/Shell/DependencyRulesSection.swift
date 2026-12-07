// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import SwiftUI

/// The person's dependency rules (C7) — the same rules `set_dependency_rules` declares, added and removed by hand.
/// Every change goes through the tool's own checks (one place says what a rule may be), and the breaks are one click
/// from their files.
struct DependencyRulesSection: View {
    @ObservedObject var model: AppModel
    @State private var from = ""
    @State private var to = ""
    @State private var allow = false

    private var set: DependencyRuleSet { model.overlay.dependencyRules }

    var body: some View {
        ForEach(Array(set.rules.enumerated()), id: \.offset) { i, r in
            HStack(spacing: 5) {
                Image(systemName: r.allow ? "checkmark.circle" : "nosign").foregroundStyle(r.allow ? .teal : .red)
                Text(label(r.from)).font(.panelBody).lineLimit(1).truncationMode(.tail)
                Text("→").font(.panelBody).foregroundStyle(.secondary).fixedSize()
                Text(label(r.to)).font(.panelBody).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Button { remove(i) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).help("Remove this rule").accessibilityLabel("Remove rule \(i + 1)")
            }
            .help(r.why ?? "\(r.allow ? "Allowed" : "Not allowed"): \(r.from) → \(r.to)")
        }
        HStack(spacing: 4) {
            TextField("from", text: $from).textFieldStyle(.roundedBorder)
            Text("→").foregroundStyle(.secondary)
            TextField("to", text: $to).textFieldStyle(.roundedBorder)
            Picker("", selection: $allow) { Text("deny").tag(false); Text("allow").tag(true) }
                .labelsHidden().frame(width: 74)
            Button("Add") { add() }.disabled(from.isEmpty || to.isEmpty)
        }
        .controlSize(.small)
        .help("An island's name, tag:<word>, kind:slab, kind:base or * — the first matching rule decides")
        HStack {
            Picker("Unlisted", selection: Binding(get: { set.defaultAllow }, set: { apply(rules: set.rules, defaultAllow: $0) })) {
                Text("allowed").tag(true); Text("break a rule").tag(false)
            }
            .controlSize(.small).frame(maxWidth: 220)
            .help("A dependency no rule names: allowed (neutral), or a break")
            Spacer()
            let n = model.ruleBreaks().count
            if !set.isEmpty {
                Button(n == 0 ? "No rule breaks" : "\(n) rule break\(n == 1 ? "" : "s")") { model.selectRuleBreakFiles() }
                    .buttonStyle(.link).foregroundStyle(n == 0 ? Color.secondary : Color.red)
                    .disabled(n == 0)
                    .help("Select the files whose imports or calls break a rule")
                    .pointable("slabs.ruleBreaks")
            }
        }
    }

    private func label(_ s: String) -> String { Self.displayLabel(s, model: model) }

    /// Human-friendly endpoint label: resolves blueprint projection tags (`tag:bp-entry` → `△ Entry`,
    /// `tag:account_store` → `⌭ Account Store`, `tag:blueprint` → `any blueprint part`) while keeping custom `#tags`.
    static func displayLabel(_ s: String, model: AppModel) -> String {
        if s.hasPrefix("tag:") {
            let tag = String(s.dropFirst(4))
            if tag == BlueprintProjection.tag { return "any blueprint part" }
            if tag.hasPrefix("bp-") {
                let roleID = String(tag.dropFirst(3))
                if let role = model.shapeCatalog[roleID] { return "\(role.glyph2D) \(role.displayName)" }
            }
            if let node = model.blueprint?.node(tag) {
                let glyph = model.shapeCatalog[node.shapeID]?.glyph2D
                return glyph.map { "\($0) \(node.name)" } ?? node.name
            }
            return "#" + tag
        }
        if s.hasPrefix("slab:") || s.hasPrefix("base:") { return model.islandDisplayName(s) }
        return s
    }

    private func remove(_ i: Int) {
        var rules = set.rules; rules.remove(at: i)
        apply(rules: rules, defaultAllow: set.defaultAllow)
    }

    private func add() {
        apply(rules: set.rules + [DependencyRule(from: from, to: to, allow: allow)], defaultAllow: set.defaultAllow)
    }

    /// Through the tool's own checks, so a person's rule and an assistant's are judged alike.
    private func apply(rules: [DependencyRule], defaultAllow: Bool) {
        let args: [String: Any] = ["rules": rules.map { r -> [String: Any] in
            var d: [String: Any] = ["from": r.from, "to": r.to, "allow": r.allow]
            if let w = r.why { d["why"] = w }
            return d
        }, "default": defaultAllow ? "allow" : "deny"]
        let result = AppActions(model: model).setDependencyRules(args)
        if ToolOutcome.isFailure(result) { model.flashInfo(String(result.dropFirst(ToolOutcome.failureMark.count))) }
        else { from = ""; to = "" }
    }
}

/// On an island's card: the rule breaks it is part of, each with the rule's why (C7).
struct IslandRuleBreaks: View {
    @ObservedObject var model: AppModel
    let key: String

    var body: some View {
        let mine = model.ruleBreaks().filter { $0.from == key || $0.to == key }
        if !mine.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(mine.count) RULE BREAK\(mine.count == 1 ? "" : "S")").font(.cadLabel).foregroundStyle(.red)
                ForEach(Array(mine.prefix(4).enumerated()), id: \.offset) { _, b in
                    Text("\(model.islandDisplayName(b.from)) → \(model.islandDisplayName(b.to)) · \(Self.pairs(b, word: model.fileLinkWord))")
                        .font(.cadCaption).lineLimit(1)
                        .help(b.rule?.why ?? (b.rule == nil ? "No rule allows it (the default is deny)" : "Not allowed"))
                }
            }
        }
    }

    /// "3 file pairs · 12 calls" — what is behind a break, counted the way it is: pairs of files, and the calls or
    /// imports between them (QA3-03: an edge count read as "36 files" for three pairs).
    static func pairs(_ b: AppModel.RuleBreak, word: String) -> String {
        let p = b.files.count, e = b.edgeCount
        return "\(p) file pair\(p == 1 ? "" : "s") · \(e) \(word)\(e == 1 ? "" : "s")"
    }
}
