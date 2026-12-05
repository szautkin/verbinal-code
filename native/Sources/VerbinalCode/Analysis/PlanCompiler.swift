// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// The documents and the build packets a blueprint projects (spec page 03 §5.2): `spec/ARCHITECTURE.md` (what it is,
/// the chain as a diagram, its parts, its invariants, its rules) and `spec/IMPLEMENTATION_PLAN.md` (what to build in
/// what order, and when each part is done) — and, for an assistant that will build it, the plan and one packet per
/// part, computed on demand (never a stale file).
enum PlanCompiler {
    static func compile(_ c: BlueprintCompileContext) -> [String: String] {
        ["spec/ARCHITECTURE.md": SpecFiles.stamp(architecture(c), markdown: true),
         "spec/IMPLEMENTATION_PLAN.md": SpecFiles.stamp(implementationPlan(c), markdown: true)]
    }

    // MARK: ARCHITECTURE.md

    static func architecture(_ c: BlueprintCompileContext) -> String {
        let g = c.g
        var out: [String] = ["# \(g.project.name.isEmpty ? "Architecture" : g.project.name)", ""]
        if !g.project.summary.isEmpty { out += [g.project.summary, ""] }
        if let notes = g.project.targetNotes, !notes.isEmpty { out += ["_Stack notes (not binding):_ \(notes)", ""] }

        let starts = g.nodes.filter(c.isTrigger)
        let byLayer = Dictionary(grouping: g.nodes, by: c.layer)
        out += ["## 5W+1H", ""]
        out.append("- **What:** \(g.project.summary.isEmpty ? "\(g.nodes.count) planned parts" : g.project.summary)")
        out.append("- **Who starts it:** " + (starts.isEmpty ? "nothing yet — add an entry (△)" : starts.map { "\($0.name) (`\($0.id)`)" }.joined(separator: ", ")))
        out.append("- **Where it lives:** " + byLayer.keys.sorted().map { "\($0): " + byLayer[$0]!.map { "`\($0.id)`" }.joined(separator: ", ") }.joined(separator: "; "))
        out.append("- **When:** " + (g.flows.isEmpty ? "no named flow yet" : g.flows.map { "\($0.name) — \($0.trigger)" }.joined(separator: "; ")))
        out.append("- **Why it holds:** " + (g.project.globalInvariants.isEmpty ? "no system-wide invariant yet" : "\(g.project.globalInvariants.count) invariant\(g.project.globalInvariants.count == 1 ? "" : "s") (below)"))
        out.append("- **How it is built:** \(g.nodes.count) part\(g.nodes.count == 1 ? "" : "s"), foundation first: " + c.buildOrder.map { "`\($0)`" }.joined(separator: " → ") + " ([IMPLEMENTATION_PLAN.md](IMPLEMENTATION_PLAN.md))")
        out.append("")

        out += ["## The chain", "", "```mermaid", "flowchart LR"]
        for id in c.flowOrder {
            guard let n = c.byID[id] else { continue }
            out.append("    \(id)\(mermaidShape(n.shapeID, label: "\(c.role(n)?.glyph2D ?? "") \(n.name)"))")
        }
        let rank = Dictionary(uniqueKeysWithValues: c.flowOrder.enumerated().map { ($1, $0) })
        let wires = g.edges.filter { c.byID[$0.from] != nil && c.byID[$0.to] != nil }
            .sorted { (rank[$0.from]!, rank[$0.to]!, $0.id) < (rank[$1.from]!, rank[$1.to]!, $1.id) }   // along the chain
        for e in wires {
            let label = mermaidText(e.label.isEmpty ? (BlueprintNames.record(e) ?? "") : e.label)
            let arrow: String
            switch c.kind(e) {
            case .call: arrow = label.isEmpty ? "-->" : "-->|\"\(label)\"|"
            case .flow: arrow = label.isEmpty ? "-.->" : "-.->|\"\(label)\"|"
            case .feedback: arrow = "-.->|\"↺ \(label)\"|"
            }
            out.append("    \(e.from) \(arrow) \(e.to)")
        }
        out += ["```", "", "Solid arrows are calls (the caller depends on what it calls); dotted arrows hand a result on; ↺ is a meant loop.", ""]

        out += ["## Parts", "", "| Part | Role | Layer | What it must do | Spec |", "|---|---|---|---|---|"]
        for id in c.flowOrder {
            guard let n = c.byID[id] else { continue }
            out.append("| `\(n.id)` \(cell(n.name)) | \(c.glyph(n)) | \(c.layer(n)) | \(cell(n.intent.isEmpty ? "—" : n.intent)) | [modules/\(n.id).psl](modules/\(n.id).psl) |")
        }
        out.append("")
        if !g.project.globalInvariants.isEmpty {
            out += ["## Invariants", ""] + g.project.globalInvariants.map { "- \($0)" } + [""]
        }
        out += ["## Dependency rules", "", "Worked out from the roles and the wires; Verbinal Code checks them once code exists (`check_dependencies`).", ""]
        for r in RuleDeriver.rules(c) {
            out.append("- **\(r.allow ? "Allowed" : "Forbidden"):** \(r.from) → \(r.to) — \(String((r.why ?? "").dropFirst(RuleDeriver.mark.count)).trimmingCharacters(in: .whitespaces))")
        }
        return out.joined(separator: "\n") + "\n"
    }

    static func mermaidShape(_ role: String, label: String) -> String {
        let t = "\"\(mermaidText(label).trimmingCharacters(in: .whitespaces))\""
        switch role {
        case "entry": return "[/\(t)\\]"
        case "store": return "[(\(t))]"
        case "decision": return "{\(t)}"
        case "view": return "[[\(t)]]"
        case "external": return "([\(t)])"
        default: return "[\(t)]"
        }
    }
    static func mermaidText(_ s: String) -> String { PSLCompiler.oneLine(s).replacingOccurrences(of: "\"", with: "'") }
    static func cell(_ s: String) -> String { PSLCompiler.oneLine(s).replacingOccurrences(of: "|", with: "\\|") }

    // MARK: IMPLEMENTATION_PLAN.md

    static func implementationPlan(_ c: BlueprintCompileContext) -> String {
        let g = c.g
        var out: [String] = ["# Implementation plan — \(g.project.name.isEmpty ? "the blueprint" : g.project.name)", "",
                             "Build in this order: each part after the parts it may depend on. Every part has a build packet (`get_build_packet`) with its role's full discipline, its contract and its acceptance checks.", ""]
        let records = c.records
        out += ["## 0. Contracts — `spec/interfaces/contracts.psl`", "",
                "The records and interfaces every part builds against: " + (records.map { "`\($0.name)`" } + c.g.nodes.filter { !c.isTrigger($0) }.map { "`\(BlueprintNames.interface($0))`" }).joined(separator: ", ") + ".", ""]
        for (i, id) in c.buildOrder.enumerated() {
            guard let n = c.byID[id] else { continue }
            let p = packet(n.id, c)!
            out += ["## \(i + 1). `\(n.id)` — \(n.name) (\(c.glyph(n)))", ""]
            out.append("- **Spec:** `\(p.pslSpecPath)`")
            if let role = c.role(n) { out.append("- **Role:** \(role.summary)") }
            out.append("- **Build:** \(n.intent.isEmpty ? "— (its intent is not written yet)" : PSLCompiler.oneLine(n.intent))")
            if !c.isTrigger(n) { out.append("- **Offers:** `\(BlueprintNames.interface(n)).\(c.signature(n))`") }
            let calls = c.calls(n)
            if !calls.isEmpty { out.append("- **Uses:** " + calls.map { "`\(BlueprintNames.interface($0))`" }.joined(separator: ", ")) }
            out.append("- **Code goes in:** " + (n.boundPaths.isEmpty ? "— (bind it: `update_blueprint_node(boundPaths:)`)" : n.boundPaths.map { "`\($0)`" }.joined(separator: ", ")))
            out += ["", "**Done when:**"] + p.acceptanceTests.map { "- [ ] \($0)" } + [""]
        }
        return out.joined(separator: "\n") + "\n"
    }

    // MARK: build plan and packets

    struct Packet {
        var nodeId: String
        var order: Int
        var of: Int
        var shape: [String: Any]
        var roleSystemPrompt: String
        var userIntent: String
        var globalInvariants: [String]
        var pslSpecPath: String
        var pslSpec: String
        var upstreamContracts: [[String: String]]
        var downstreamContracts: [[String: String]]
        var dependencyRules: [String]
        var acceptanceTests: [String]
        var boundPaths: [String]

        var json: [String: Any] {
            ["nodeId": nodeId, "order": order, "of": of, "shape": shape, "roleSystemPrompt": roleSystemPrompt, "userIntent": userIntent,
             "globalInvariants": globalInvariants, "pslSpecPath": pslSpecPath, "pslSpec": pslSpec, "upstreamContracts": upstreamContracts,
             "downstreamContracts": downstreamContracts, "dependencyRules": dependencyRules, "acceptanceTests": acceptanceTests,
             "boundPaths": boundPaths]
        }
    }

    /// One part's build packet (spec page 04 §5): everything an assistant needs to build it in any stack — a pure
    /// function of the blueprint, so it is never stale.
    static func packet(_ id: String, _ c: BlueprintCompileContext) -> Packet? {
        guard let n = c.byID[id], let order = c.buildOrder.firstIndex(of: id) else { return nil }
        let role = c.role(n)
        var prompt = role?.systemPrompt ?? ""
        if let extra = n.customSystemPrompt, !extra.isEmpty { prompt += "\nFOR THIS PART:\n" + extra }
        let spec = "spec/modules/\(n.id).psl"
        let upstream = c.ins(n.id).sorted { $0.id < $1.id }.map { e -> [String: String] in
            var d = ["from": e.from, "kind": c.kind(e).rawValue]
            if !c.isTrigger(n) { d["interface"] = "\(BlueprintNames.interface(n)).\(c.signature(n))" }
            if let r = BlueprintNames.record(e) { d["payload"] = r }
            return d
        }
        let downstream = c.outs(n.id).sorted { $0.id < $1.id }.map { e -> [String: String] in
            var d = ["to": e.to, "kind": c.kind(e).rawValue]
            if let r = BlueprintNames.record(e) { d["payload"] = r }
            if let p = e.errorPolicy { d["errorPolicy"] = p }
            return d
        }
        // Who it may and must not depend on — the rules' own words for this part.
        var rules: [String] = []
        let allowed = (c.calls(n).map(\.id) + c.ins(n.id).filter { c.kind($0) == .flow }.map(\.from)).sorted()
        rules.append("ALLOWED to depend on: " + (allowed.isEmpty ? "no other part" : allowed.joined(separator: ", ")) + " (and the shared contracts)")
        let never = role?.neverDependsOn ?? []
        let forbiddenParts = c.g.nodes.filter { $0.id != n.id && (never.contains($0.shapeID) || !allowed.contains($0.id)) }.map(\.id).sorted()
        if !forbiddenParts.isEmpty { rules.append("FORBIDDEN to depend on: " + forbiddenParts.joined(separator: ", ")) }
        if !never.isEmpty {
            let a = BlueprintNames.a(n.shapeID)
            rules.append(a.prefix(1).uppercased() + a.dropFirst() + " never depends on " + never.map(BlueprintNames.a).joined(separator: " or ") + " — its role")
        }

        var tests: [String] = []
        tests += n.contracts.requires.map { "Checks its precondition: \(PSLCompiler.oneLine($0))" }
        tests += n.contracts.ensures.map { "Ensures: \(PSLCompiler.oneLine($0))" }
        tests += n.contracts.throwsErrors.map { "Raises \($0.name) when \(PSLCompiler.oneLine($0.when))" }
        tests += n.contracts.invariants.map { "Keeps: \(PSLCompiler.oneLine($0))" }
        tests += n.contracts.entityFields.filter { $0.constraints.contains("unique") }.map { "Refuses a second record with the same \($0.name)" }
        if n.shapeID == "decision" {
            let outcomes = n.contracts.states + c.outs(n.id).map { $0.fromPort ?? $0.to }
            if !outcomes.isEmpty { tests.append("Every input reaches exactly one outcome: " + outcomes.joined(separator: ", ")) }
        }
        if n.shapeID == "view" { tests.append("Shows each state: loading, empty, success, error") }
        if !forbiddenParts.isEmpty { tests.append("Imports nothing from " + forbiddenParts.joined(separator: ", ")) }

        return Packet(nodeId: n.id, order: order + 1, of: c.buildOrder.count,
                      shape: ["id": n.shapeID, "displayName": role?.displayName ?? n.shapeID, "pslConstructs": role?.pslConstructs ?? []],
                      roleSystemPrompt: prompt, userIntent: n.intent, globalInvariants: c.g.project.globalInvariants,
                      pslSpecPath: spec, pslSpec: PSLCompiler.module(n, c), upstreamContracts: upstream, downstreamContracts: downstream,
                      dependencyRules: rules, acceptanceTests: tests, boundPaths: n.boundPaths)
    }

    /// The master roadmap an assistant reads first (`get_build_plan`).
    static func buildPlan(_ c: BlueprintCompileContext, lint: [BlueprintDiagnostic]) -> [String: Any] {
        ["project": c.g.project.name, "summary": c.g.project.summary, "globalInvariants": c.g.project.globalInvariants,
         "contracts": "spec/interfaces/contracts.psl",
         "order": c.buildOrder,
         "steps": c.buildOrder.enumerated().compactMap { i, id -> [String: Any]? in
             guard let n = c.byID[id] else { return nil }
             var d: [String: Any] = ["order": i + 1, "nodeId": id, "name": n.name, "role": n.shapeID, "spec": "spec/modules/\(id).psl",
                                     "dependsOn": c.calls(n).map(\.id) + c.ins(id).filter { c.kind($0) == .flow }.map(\.from)]
             if !n.boundPaths.isEmpty { d["boundPaths"] = n.boundPaths }
             return d
         },
         "lint": BlueprintLinter.summary(lint),
         "next": "for each step in order: get_build_packet(nodeId) → update_blueprint_node(building: true) → write the code under its boundPaths → update_blueprint_node(building: false)"]
    }
}
