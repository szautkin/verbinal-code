// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// One thing the linter found: where (a part or a wire), what, and how to fix it (NN/g #9).
struct BlueprintDiagnostic: Codable, Equatable, Sendable {
    enum Severity: String, Codable, Sendable { case error, warning }
    var severity: Severity
    var rule: String
    var node: String?
    var edge: String?
    var message: String
    var suggestion: String

    var line: String { "\(rule) \(severity == .error ? "error" : "warning")\(node.map { " [\($0)]" } ?? "")\(edge.map { " [\($0)]" } ?? ""): \(message) — \(suggestion)" }
}

/// Don't live with broken windows: the blueprint is checked on every edit and before every compile, in memory. Only
/// ERRORS (a reference to nothing, a bad id, an unmarked loop) stop a compile; everything else is a calm warning, so a
/// sketch can be rough at first and refined (the spec's own mitigation for over-specification).
enum BlueprintLinter {
    static func lint(_ g: BlueprintGraph, catalog: ShapeCatalog) -> [BlueprintDiagnostic] {
        var out: [BlueprintDiagnostic] = []
        func err(_ rule: String, node: String? = nil, edge: String? = nil, _ m: String, _ s: String) {
            out.append(BlueprintDiagnostic(severity: .error, rule: rule, node: node, edge: edge, message: m, suggestion: s))
        }
        func warn(_ rule: String, node: String? = nil, edge: String? = nil, _ m: String, _ s: String) {
            out.append(BlueprintDiagnostic(severity: .warning, rule: rule, node: node, edge: edge, message: m, suggestion: s))
        }
        let ids = Set(g.nodes.map(\.id))
        // Indexed once: every rule below reads a part's wires or a part by id (keeps a lint well under a keystroke).
        let byID = Dictionary(g.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let outsOf = Dictionary(grouping: g.edges, by: \.from), insOf = Dictionary(grouping: g.edges, by: \.to)

        // ── errors ─────────────────────────────────────────────────────────────────────────────────────────────
        for n in g.nodes where catalog[n.shapeID] == nil {
            err("BP-E01", node: n.id, "“\(n.name)” is a “\(n.shapeID)”, a shape the catalog doesn't have",
                "use one of \(catalog.ordered.map(\.id).joined(separator: ", ")), or add the shape's file to \(ShapeCatalog.projectFolder)")
        }
        for e in g.edges {
            let missing = [e.from, e.to].filter { !ids.contains($0) }
            if !missing.isEmpty {
                err("BP-E02", edge: e.id, "the wire \(e.from) → \(e.to) joins \(missing.map { "“\($0)”" }.joined(separator: " and ")), which isn't a part",
                    "connect parts that exist, or remove the wire")
            }
        }
        var seen = Set<String>()
        for n in g.nodes {
            if !BlueprintGraph.isSlug(n.id) {
                err("BP-E03", node: n.id, "“\(n.id)” can't name a file or a PSL module",
                    "use lowercase letters, digits and _, starting with a letter (e.g. \(BlueprintGraph.slug(n.name)))")
            }
            if !seen.insert(n.id).inserted {
                err("BP-E03", node: n.id, "two parts have the id “\(n.id)”", "give one of them another id")
            }
        }
        var seenEdges = Set<String>()
        for e in g.edges where !seenEdges.insert(e.id).inserted {
            err("BP-E03", edge: e.id, "two wires have the id “\(e.id)”", "give one of them another id")
        }
        if let loop = g.topologicalOrder().cycle {
            err("BP-E04", node: loop.first, "the wires make a loop: \(loop.joined(separator: " → "))",
                "if the loop is meant (a retry, a state machine), mark its last wire kind: feedback; otherwise remove a wire")
        }

        // ── warnings ───────────────────────────────────────────────────────────────────────────────────────────
        for n in g.nodes where n.intent.trimmingCharacters(in: .whitespacesAndNewlines).count < 10 {
            warn("BP-W01", node: n.id, "“\(n.name)” doesn't say what to build",
                 "write its intent in a sentence: what it must do, in plain words")
        }
        if !g.nodes.isEmpty, !g.nodes.contains(where: { catalog[$0.shapeID]?.isTrigger == true }) {
            warn("BP-W02", "nothing starts the chain", "add an entry (△): where input comes in")
        }
        for n in g.nodes {
            guard let a = catalog[n.shapeID] else { continue }
            let outs = (outsOf[n.id] ?? []).filter { $0.kind != .feedback }
            let ins = insOf[n.id] ?? []
            // W03: a decision's outcomes — its named branches plus its terminal states — must be at least two.
            if a.lintPolicy.minOutgoingBranches > 0 {
                let outcomes = outs.count + n.contracts.states.count
                if outcomes < a.lintPolicy.minOutgoingBranches {
                    warn("BP-W03", node: n.id, "“\(n.name)” decides between \(outcomes) outcome\(outcomes == 1 ? "" : "s")",
                         "give it at least \(a.lintPolicy.minOutgoingBranches): a wire per branch, or its terminal states")
                }
                if a.ports.branches, outs.count > 1 {
                    for e in outs where (e.fromPort ?? "").isEmpty {
                        warn("BP-W03", node: n.id, edge: e.id, "a branch of “\(n.name)” (to \(e.to)) has no name",
                             "name it (fromPort), e.g. granted / denied")
                    }
                }
            }
            // W04: a fallible part says what can go wrong.
            if a.lintPolicy.requiresErrorPolicy, n.contracts.throwsErrors.isEmpty, !outs.contains(where: { $0.errorPolicy != nil }) {
                warn("BP-W04", node: n.id, "“\(n.name)” never says what happens when it fails",
                     "add the errors it can raise (throwsErrors), or an error policy on its wire out")
            }
            // W05: connected where its role needs it.
            if g.nodes.count > 1, outs.isEmpty, ins.isEmpty {
                warn("BP-W05", node: n.id, "“\(n.name)” isn't connected to anything", "wire it into the chain, or remove it")
            } else {
                if a.lintPolicy.requiresIncomingEdge, ins.isEmpty {
                    warn("BP-W05", node: n.id, "nothing reaches “\(n.name)”", "wire a part into it")
                }
                if a.lintPolicy.requiresOutgoingEdge, outs.isEmpty {
                    warn("BP-W05", node: n.id, "“\(n.name)” leads nowhere", "wire it to the part it hands its input to")
                }
            }
            // W07: a store says what identifies a record.
            if n.shapeID == "store" {
                if n.contracts.entityFields.isEmpty {
                    warn("BP-W07", node: n.id, "“\(n.name)” stores records with no fields", "add its entity fields")
                } else if !n.contracts.entityFields.contains(where: { $0.constraints.contains("primary_key") }) {
                    warn("BP-W07", node: n.id, "nothing identifies a record in “\(n.name)”", "mark one field primary_key")
                }
            }
        }
        for e in g.edges where ids.contains(e.from) && ids.contains(e.to) {
            if e.label.trimmingCharacters(in: .whitespaces).isEmpty {
                warn("BP-W06", edge: e.id, "the wire \(e.from) → \(e.to) doesn't say what travels on it", "label it, e.g. SignupRequest")
            }
            // W08: the record a wire carries has fields (R8).
            if e.kind != .feedback, e.payloadType != nil, BlueprintGraph.recordFields(of: e, source: byID[e.from]).isEmpty {
                warn("BP-W08", edge: e.id, "\(e.payloadType!) (from \(e.from)) has no fields yet",
                     "list \(e.from)'s outputs, so the record is specified")
            }
            // W09: a call its source's role forbids (R1) — the rules will flag it once code exists.
            if let from = byID[e.from], let fa = catalog[from.shapeID], let to = byID[e.to], let ta = catalog[to.shapeID],
               (e.kind ?? (ta.defaultElevation <= fa.defaultElevation ? .call : .flow)) == .call, fa.neverDependsOn.contains(to.shapeID) {
                warn("BP-W09", edge: e.id, "\(e.from) calls \(e.to), but the \(fa.id) role never depends on a \(to.shapeID)",
                     "route the call through a part whose role may make it, or mark the wire kind: flow if \(e.from) only hands its result on")
            }
        }
        return out
    }

    static func errors(_ d: [BlueprintDiagnostic]) -> [BlueprintDiagnostic] { d.filter { $0.severity == .error } }

    /// "0 errors · 2 warnings (BP-W04 ×1, BP-W06 ×1)" — the one line every edit answers with.
    static func summary(_ d: [BlueprintDiagnostic]) -> String {
        let e = d.filter { $0.severity == .error }.count, w = d.count - e
        guard !d.isEmpty else { return "lint: clean" }
        let byRule = Dictionary(grouping: d, by: \.rule).map { "\($0.key) ×\($0.value.count)" }.sorted().joined(separator: ", ")
        return "lint: \(e) error\(e == 1 ? "" : "s") · \(w) warning\(w == 1 ? "" : "s") (\(byRule))"
    }
}
