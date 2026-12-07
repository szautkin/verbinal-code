// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// The dependency rules a blueprint implies (R1, R13) — over its parts' slab tags, so they judge real code once it is
/// there, with the `DependencyRuleSet` the board already checks:
///   1. what each role must never depend on (from its system prompt's MUST NOT lines) — forbidden;
///   2. a `call` wire — its caller may depend on what it calls; a `flow` wire — its consumer may know its source's output;
///   3. anything else between two parts — forbidden: not on the chain.
/// Scoped to the blueprint's own tags, so the person's other islands and their default are never touched; marked
/// (`why` starts "Blueprint:") and kept FIRST, replaced as a block on every compile, the person's own rules after them.
enum RuleDeriver {
    static let mark = "Blueprint:"

    static func rules(_ c: BlueprintCompileContext) -> [DependencyRule] {
        var out: [DependencyRule] = []
        let used = Set(c.g.nodes.map(\.shapeID))
        for role in c.catalog.ordered where used.contains(role.id) {
            for never in role.neverDependsOn where used.contains(never) {
                out.append(DependencyRule(from: "tag:" + BlueprintProjection.roleTag(role.id), to: "tag:" + BlueprintProjection.roleTag(never), allow: false,
                                          why: "\(mark) \(BlueprintNames.a(role.id)) never depends on \(BlueprintNames.a(never)) (its role)"))
            }
        }
        var seen = Set<String>()
        for e in c.g.edges.sorted(by: { $0.id < $1.id }) where c.byID[e.from] != nil && c.byID[e.to] != nil {
            let what = e.label.isEmpty ? "" : " (\(e.label))"
            let rule: DependencyRule
            switch c.kind(e) {
            case .call: rule = DependencyRule(from: "tag:\(e.from)", to: "tag:\(e.to)", allow: true, why: "\(mark) \(e.from) calls \(e.to)\(what)")
            case .flow: rule = DependencyRule(from: "tag:\(e.to)", to: "tag:\(e.from)", allow: true, why: "\(mark) \(e.to) reads what \(e.from) hands on\(what)")
            case .feedback: continue
            }
            if seen.insert("\(rule.from)>\(rule.to)").inserted { out.append(rule) }
            // Express/Fastify/Koa idiom: route endpoint modules import middleware functions directly even though
            // requests flow middleware → endpoint at runtime. Allow the reverse import when wired middleware → endpoint.
            if c.kind(e) == .call, c.byID[e.from]?.shapeID == "middleware", c.byID[e.to]?.shapeID == "endpoint" {
                let rev = DependencyRule(from: "tag:\(e.to)", to: "tag:\(e.from)", allow: true,
                                         why: "\(mark) \(e.to) attaches middleware \(e.from)\(what)")
                if seen.insert("\(rev.from)>\(rev.to)").inserted { out.append(rev) }
            }
        }
        if !c.g.nodes.isEmpty {
            out.append(DependencyRule(from: "tag:" + BlueprintProjection.tag, to: "tag:" + BlueprintProjection.tag, allow: false,
                                      why: "\(mark) not on the chain — wire the parts, or change the blueprint"))
        }
        return out
    }

    /// The person's rules with the blueprint's in front of them — the blueprint's previous rules replaced, the person's
    /// own and their default kept as they were.
    static func merged(_ generated: [DependencyRule], into set: DependencyRuleSet) -> DependencyRuleSet {
        var s = set
        s.rules = generated + set.rules.filter { !($0.why ?? "").hasPrefix(mark) }
        return s
    }
}

/// A walk-through per named flow (spec page 03 §5.3): one step per part in flow order, framed on its slab, with the
/// wire to the next part as a hop — so ▶ plays the planned architecture before a line of it exists.
enum FlowDeriver {
    static func slug(_ f: BlueprintFlow) -> String { "blueprint-" + f.id.replacingOccurrences(of: "_", with: "-") }

    static func flows(_ c: BlueprintCompileContext) -> [(slug: String, spec: CodeFlowSpec)] {
        c.g.flows.map { f in (slug(f), steps(c.g.steps(of: f), title: f.name.isEmpty ? f.id : f.name, c)) }
    }

    static let lens = CodeFlowSpec.Lens(viewMode: nil, links: "flowOnly", slabs: nil, gitGlow: nil, spotlight: nil, slabsOnly: nil, changes: nil)

    /// Every part in flow order — the walk-through of a blueprint with no named flow.
    static func wholeChain(_ c: BlueprintCompileContext) -> CodeFlowSpec {
        let f = BlueprintFlow(id: "whole_chain", name: c.g.project.name.isEmpty ? "The blueprint" : c.g.project.name, trigger: "", entry: "")
        var spec = steps(c.flowOrder, title: f.name, c)
        spec.title = f.name
        return spec
    }

    private static func steps(_ ids: [String], title: String, _ c: BlueprintCompileContext) -> CodeFlowSpec {
        let specSteps = ids.compactMap { id -> CodeFlowSpec.Step? in
            guard let n = c.byID[id] else { return nil }
            let hops = c.outs(id).filter { ids.contains($0.to) }.map { e in
                CodeFlowSpec.Hop(from: BlueprintProjection.slabID(e.from), to: BlueprintProjection.slabID(e.to),
                                 label: BlueprintNames.record(e), color: c.role(n)?.color)
            }
            let intent = n.intent.isEmpty ? "" : " — " + PSLCompiler.oneLine(n.intent)
            return CodeFlowSpec.Step(title: n.name, caption: "\(c.glyph(n))\(intent)", focus: BlueprintProjection.slabID(id),
                                     highlight: nil, openCode: nil, flow: hops.isEmpty ? nil : hops, changes: nil, camera: nil)
        }
        return CodeFlowSpec(title: title, lens: lens, steps: specSteps)
    }
}
