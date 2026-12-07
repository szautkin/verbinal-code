// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// The names the specs use (R8) — every one derived the same way every time, so a compile is a pure function and the
/// golden files can be checked byte for byte. A part's own `exports` wins over every default.
enum BlueprintNames {
    /// "validate_access" → "ValidateAccess"; "Sign-Up Entry" → "SignUpEntry".
    static func pascal(_ s: String) -> String {
        s.split { !($0.isLetter || $0.isNumber) }.map { w in w.prefix(1).uppercased() + w.dropFirst() }.joined()
    }
    static func camel(_ s: String) -> String {
        let p = pascal(s)
        return p.prefix(1).lowercased() + p.dropFirst()
    }
    /// The words that name a role, not a thing — dropped from an id's end before it names an interface or an entity
    /// ("account_store" is the Account REPOSITORY, not the AccountStore repository).
    static let roleWords: Set<String> = ["store", "repository", "repo", "db", "table", "service", "svc", "router", "gateway", "client", "api",
                                         "entry", "intake", "form", "view", "screen", "page", "process", "processor", "handler"]
    static func subject(_ id: String) -> String {
        var parts = id.split(separator: "_").map(String.init)
        if parts.count > 1, let last = parts.last, roleWords.contains(last) { parts.removeLast() }
        return pascal(parts.joined(separator: "_"))
    }
    /// The noun each role's interface ends in.
    static let nouns: [String: String] = ["entry": "Intake", "process": "Service", "store": "Repository", "decision": "Router",
                                          "view": "View", "external": "Gateway",
                                          "route": "Route", "client_state": "ClientState", "middleware": "Middleware", "endpoint": "Endpoint"]
    static func interface(_ n: BlueprintNode) -> String {
        if let i = n.exports?.interface, !i.isEmpty { return i }
        return subject(n.id) + (nouns[n.shapeID] ?? "Port")
    }
    static func operation(_ n: BlueprintNode) -> String {
        if let o = n.exports?.operation, !o.isEmpty { return o }
        return camel(n.id)
    }
    static func entity(_ n: BlueprintNode) -> String { subject(n.id) }
    /// A parameter named for its type: SignupRequest → request, ValidatedIdentity → identity.
    static func param(_ type: String) -> String {
        let base = type.replacingOccurrences(of: "?", with: "").split(separator: " ").last.map(String.init) ?? type
        var words: [String] = []; var cur = ""
        for ch in base {
            if ch.isUppercase, !cur.isEmpty, !(cur.last?.isUppercase ?? false) { words.append(cur); cur = "" }
            cur.append(ch)
        }
        if !cur.isEmpty { words.append(cur) }
        let w = (words.last ?? base).lowercased()
        return w.isEmpty ? "input" : w
    }
    /// "a store", "an entry".
    static func a(_ word: String) -> String { (word.first.map { "aeiou".contains($0.lowercased()) } == true ? "an " : "a ") + word }
    /// The RECORD a wire travels as: its payloadType, else its label as a type name.
    static func record(_ e: BlueprintEdge) -> String? {
        if let p = e.payloadType, !p.isEmpty { return p }
        let l = pascal(e.label)
        return l.isEmpty ? nil : l
    }
}

/// What every compiler reads off one blueprint: the parts by id, their roles, each wire's kind, the records, the
/// orders. Built once per compile.
struct BlueprintCompileContext {
    let g: BlueprintGraph
    let catalog: ShapeCatalog
    let byID: [String: BlueprintNode]
    /// The flow order: Kahn over the wires (entry first).
    let flowOrder: [String]
    /// The build order (foundation first): every part after the parts it may depend on — a call's target before its
    /// caller, a flow's source before its consumer.
    let buildOrder: [String]

    init(_ graph: BlueprintGraph, catalog: ShapeCatalog) {
        g = graph.canonical
        self.catalog = catalog
        byID = Dictionary(g.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let order = g.topologicalOrder().order
        flowOrder = order + g.nodes.map(\.id).filter { !order.contains($0) }
        // before[x] = the parts that must come before x.
        var before: [String: Set<String>] = [:]
        for e in g.edges where e.kind != .feedback && byID[e.from] != nil && byID[e.to] != nil && e.from != e.to {
            switch catalog.kind(of: e, in: g) {
            case .call: before[e.from, default: []].insert(e.to)
            case .flow: before[e.to, default: []].insert(e.from)
            case .feedback: break
            }
        }
        var done: [String] = [], left = Set(g.nodes.map(\.id))
        while !left.isEmpty {
            let ready = left.filter { (before[$0] ?? []).isSubset(of: Set(done)) }.sorted()
            guard let next = ready.first else { done += left.sorted(); break }   // contradictory wires: the rest by id
            done.append(next); left.remove(next)
        }
        buildOrder = done
    }

    func role(_ n: BlueprintNode) -> ShapeArchetype? { catalog[n.shapeID] }
    func kind(_ e: BlueprintEdge) -> BlueprintEdge.Kind { catalog.kind(of: e, in: g) }
    func ins(_ id: String) -> [BlueprintEdge] { g.edges.filter { $0.to == id && $0.kind != .feedback } }
    func outs(_ id: String) -> [BlueprintEdge] { g.edges.filter { $0.from == id && $0.kind != .feedback } }
    func isTrigger(_ n: BlueprintNode) -> Bool { role(n)?.isTrigger ?? false }
    func glyph(_ n: BlueprintNode) -> String { role(n).map { "\($0.glyph2D) \($0.displayName)" } ?? n.shapeID }
    func layer(_ n: BlueprintNode) -> String { role(n)?.defaultTag ?? "domain" }

    /// Every record the wires carry, with its fields (R8), by name.
    var records: [(name: String, fields: [BlueprintField])] {
        var out: [String: [BlueprintField]] = [:]
        for e in g.edges where e.kind != .feedback {
            guard let r = BlueprintNames.record(e) else { continue }
            let f = BlueprintGraph.recordFields(of: e, source: byID[e.from])
            if out[r] == nil || (out[r]!.isEmpty && !f.isEmpty) { out[r] = f }
        }
        return out.keys.sorted().map { ($0, out[$0]!) }
    }

    /// What a part's operation takes: the records its wires bring in, else its declared inputs.
    func params(_ n: BlueprintNode) -> [(name: String, type: String)] {
        let recs = Array(Set(ins(n.id).compactMap(BlueprintNames.record))).sorted()
        if !recs.isEmpty {
            var seen = Set<String>()
            return recs.map { r in
                var p = BlueprintNames.param(r)
                if !seen.insert(p).inserted { p = BlueprintNames.camel(r) }
                return (p, r)
            }
        }
        return n.contracts.inputs.map { ($0.name, $0.type) }
    }
    /// A decision's outcomes as a type (its terminal states), declared in the contracts.
    func outcomeType(_ n: BlueprintNode) -> String? {
        n.shapeID == "decision" && !n.contracts.states.isEmpty ? BlueprintNames.pascal(n.id) + "Outcome" : nil
    }
    /// What it gives: a decision's outcome type, else the records its wires carry on, else its one declared output, else Nothing.
    func returns(_ n: BlueprintNode) -> String {
        if let o = outcomeType(n) { return o }
        let recs = Array(Set(outs(n.id).compactMap(BlueprintNames.record))).sorted()
        if !recs.isEmpty { return recs.joined(separator: " or ") }
        if n.contracts.outputs.count == 1 { return n.contracts.outputs[0].type }
        return "Nothing"
    }
    func signature(_ n: BlueprintNode) -> String {
        "\(BlueprintNames.operation(n))(\(params(n).map { "\($0.name): \($0.type)" }.joined(separator: ", "))) -> \(returns(n))"
    }
    /// The interfaces a part calls (its call wires' targets).
    func calls(_ n: BlueprintNode) -> [BlueprintNode] {
        outs(n.id).filter { kind($0) == .call }.compactMap { byID[$0.to] }.sorted { $0.id < $1.id }
    }
}

/// Spec files from a blueprint (spec page 03 §5.1, with the plan's R8/R9/R11): `spec/interfaces/contracts.psl`, one
/// `spec/modules/<id>.psl` per part (named by id — adding a part never renames another's file), one
/// `spec/flows/<flow>.psl` per flow. Pure and byte-deterministic: the same blueprint is the same bytes.
enum PSLCompiler {
    static func compile(_ c: BlueprintCompileContext) -> [String: String] {
        var files: [String: String] = ["spec/interfaces/contracts.psl": SpecFiles.stamp(contracts(c), markdown: false)]
        for n in c.g.nodes { files["spec/modules/\(n.id).psl"] = SpecFiles.stamp(module(n, c), markdown: false) }
        for f in c.g.flows { files["spec/flows/\(f.id).psl"] = SpecFiles.stamp(flow(f, c), markdown: false) }
        return files
    }

    // MARK: contracts

    static func contracts(_ c: BlueprintCompileContext) -> String {
        let records = c.records
        let offered = c.flowOrder.compactMap { c.byID[$0] }.filter { !c.isTrigger($0) }
        var out: [String] = ["MODULE contracts", "  LAYER: shared"]
        let outcomes = c.flowOrder.compactMap { c.byID[$0] }.compactMap { n in c.outcomeType(n).map { (n, $0) } }
        let exports = records.map(\.name) + outcomes.map(\.1) + offered.map(BlueprintNames.interface)
        if !exports.isEmpty { out.append("  EXPORTS: " + exports.joined(separator: ", ")) }
        out.append("---")
        for r in records {
            out.append("")
            out.append("RECORD \(r.name):")
            if r.fields.isEmpty { out.append("  NOTE: fields to be specified (the outputs of the part that sends it)") }
            for f in r.fields { out.append("  \(f.name) : \(f.type)" + (f.constraints.isEmpty ? "" : "  -- " + f.constraints.joined(separator: ", "))) }
            out.append("END RECORD")
        }
        for (n, name) in outcomes {
            out.append("")
            out.append("ENUM \(name) = " + n.contracts.states.map(BlueprintNames.pascal).joined(separator: " | "))
        }
        for n in offered {
            out.append("")
            out.append("INTERFACE \(BlueprintNames.interface(n))")
            out.append("  FUNCTION \(c.signature(n))")
            out += clauses(n, indent: "    ")
            out.append("END INTERFACE")
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// SUMMARY, REQUIRES, ENSURES, THROWS — a part's contract, under its operation.
    static func clauses(_ n: BlueprintNode, indent: String) -> [String] {
        var out: [String] = []
        if !n.intent.isEmpty { out.append("\(indent)SUMMARY: \(oneLine(n.intent))") }
        out += n.contracts.requires.map { "\(indent)REQUIRES: \(oneLine($0))" }
        out += n.contracts.ensures.map { "\(indent)ENSURES: \(oneLine($0))" }
        out += n.contracts.throwsErrors.map { "\(indent)THROWS: \($0.name) WHEN \(oneLine($0.when))" }
        return out
    }

    // MARK: modules

    static func module(_ n: BlueprintNode, _ c: BlueprintCompileContext) -> String {
        let role = c.role(n)
        let iface = BlueprintNames.interface(n)
        let usedRecords = Set((c.ins(n.id) + c.outs(n.id)).compactMap(BlueprintNames.record))
        let uses = (usedRecords.sorted() + [c.outcomeType(n)].compactMap { $0 }).map { "contracts.\($0)" }
            + c.calls(n).map { "contracts.\(BlueprintNames.interface($0))" }
        var exports: [String] = []
        if n.shapeID == "store" { exports.append(BlueprintNames.entity(n)) }
        exports.append(c.isTrigger(n) ? BlueprintNames.operation(n) : iface)

        var out: [String] = ["MODULE \(n.id)", "  LAYER: \(c.layer(n))"]
        if !uses.isEmpty { out.append("  USES: " + uses.joined(separator: ", ")) }
        out.append("  EXPORTS: " + exports.joined(separator: ", "))
        if !c.isTrigger(n) { out.append("  IMPLEMENTS: contracts.\(iface)") }
        out.append("---")
        out.append("")
        out.append("NOTE: \(c.glyph(n)) — \(oneLine(n.name))")
        if let role, !role.summary.isEmpty { out.append("NOTE: Role — \(oneLine(role.summary)) The full discipline: get_build_packet(\"\(n.id)\").roleSystemPrompt") }
        if let p = n.customSystemPrompt, !p.isEmpty { out.append("NOTE: For this part — \(oneLine(p))") }
        if let role, !role.neverDependsOn.isEmpty { out.append("NOTE: Never depends on — \(role.neverDependsOn.joined(separator: ", ")) (its role)") }
        if !n.boundPaths.isEmpty { out.append("NOTE: Its code — \(n.boundPaths.joined(separator: ", "))") }
        for f in c.g.flows where f.entry == n.id { out.append("NOTE: Starts flow \(f.id) — TRIGGER: \(oneLine(f.trigger))") }

        for e in n.contracts.throwsErrors {
            out += ["", "EXCEPTION \(e.name)", "  MESSAGE: \"\(oneLine(e.when).replacingOccurrences(of: "\"", with: "'"))\"", "END EXCEPTION"]
        }
        out.append("")
        switch n.shapeID {
        case "entry": out += entryBody(n, c)
        case "store": out += storeBody(n, c)
        case "decision": out += decisionBody(n, c)
        case "view": out += viewBody(n, c)
        case "external": out += serviceBody(n, c, keyword: "EXTERNAL SERVICE")
        default: out += serviceBody(n, c, keyword: "SERVICE")
        }
        if !n.contracts.invariants.isEmpty {
            out.append("")
            out += n.contracts.invariants.map { "INVARIANT: \(oneLine($0))" }
        }
        return out.joined(separator: "\n") + "\n"
    }

    static func entryBody(_ n: BlueprintNode, _ c: BlueprintCompileContext) -> [String] {
        let params = n.contracts.inputs.map { "\($0.name): \($0.type)" }.joined(separator: ", ")
        var out = ["FUNCTION \(BlueprintNames.operation(n))(\(params)) -> \(c.returns(n))"]
        out += clauses(n, indent: "  ")
        let calls = c.calls(n)
        if !calls.isEmpty {
            out.append("  DETAIL:")
            for t in calls { out.append("    CALL \(BlueprintNames.interface(t)).\(BlueprintNames.operation(t))(…)") }
            out.append("  END DETAIL")
        }
        out.append("END FUNCTION")
        return out
    }

    static func serviceBody(_ n: BlueprintNode, _ c: BlueprintCompileContext, keyword: String) -> [String] {
        let iface = BlueprintNames.interface(n)
        var out = ["\(keyword) \(iface)"]
        let deps = c.calls(n).map(BlueprintNames.interface)
        if !deps.isEmpty { out.append("  REQUIRES: " + deps.joined(separator: ", ")) }   // PSL: a service's dependencies
        out.append("  PROVIDES: \(iface)")
        out.append("  FUNCTION \(c.signature(n))")
        out += clauses(n, indent: "    ")
        out.append("  END FUNCTION")
        out.append("END \(keyword)")
        return out
    }

    static func storeBody(_ n: BlueprintNode, _ c: BlueprintCompileContext) -> [String] {
        let entity = BlueprintNames.entity(n)
        var out = ["ENTITY \(entity)"]
        let fields = n.contracts.entityFields
        if let pk = fields.first(where: { $0.constraints.contains("primary_key") }) { out.append("  PRIMARY KEY: \(pk.name)") }
        if fields.isEmpty { out.append("  NOTE: fields to be specified") }
        for f in fields {
            let attrs = f.constraints.filter { $0 != "primary_key" }
            out.append("  \(f.name) : \(f.type)" + (attrs.isEmpty ? "" : "  [\(attrs.joined(separator: ", "))]"))
        }
        let indexed = fields.filter { $0.constraints.contains("unique") }.map(\.name)
        if !indexed.isEmpty { out.append("  INDEX: " + indexed.joined(separator: ", ")) }
        out.append("END ENTITY")
        out.append("")
        out.append("REPOSITORY \(BlueprintNames.interface(n))")
        out.append("  ENTITY: \(entity)")
        out.append("  QUERY \(c.signature(n)):")
        out += clauses(n, indent: "    ")
        out.append("END REPOSITORY")
        return out
    }

    static func decisionBody(_ n: BlueprintNode, _ c: BlueprintCompileContext) -> [String] {
        var out: [String] = []
        let params = c.params(n)
        out.append("FUNCTION \(c.signature(n))")   // its outcomes are a type of the contracts
        out += clauses(n, indent: "  ")
        let branches = c.outs(n.id)
        if !branches.isEmpty || !n.contracts.states.isEmpty {
            out.append("  DETAIL:")
            out.append("    MATCH \(params.first?.name ?? "input") WITH")
            for e in branches {
                guard let t = c.byID[e.to] else { continue }
                out.append("      | \(BlueprintNames.pascal(e.fromPort ?? e.to)) -> CALL \(BlueprintNames.interface(t)).\(BlueprintNames.operation(t))(…)")
            }
            for s in n.contracts.states { out.append("      | \(BlueprintNames.pascal(s)) -> RETURN \(BlueprintNames.pascal(s))") }
            out.append("    END MATCH")
            out.append("  END DETAIL")
        }
        out.append("END FUNCTION")
        return out
    }

    static func viewBody(_ n: BlueprintNode, _ c: BlueprintCompileContext) -> [String] {
        let name = BlueprintNames.pascal(n.id)
        var out = ["ENUM \(name)Phase = Loading | Empty | Success | Error", "", "COMPONENT \(name)(Props)"]
        if !n.intent.isEmpty { out.append("  SUMMARY: \(oneLine(n.intent))") }
        let props = c.params(n)
        if !props.isEmpty {
            out.append("  PROPS:")
            out += props.map { "    \($0.name) : \($0.type)" }
        }
        out.append("  STATE phase : \(name)Phase = Loading")
        for e in c.outs(n.id) {
            guard let r = BlueprintNames.record(e) else { continue }
            out.append("  HANDLER on\(BlueprintNames.pascal(e.fromPort ?? r))(\(BlueprintNames.param(r)): \(r)):")
            out.append("    EMIT \(r)")
            out.append("  END HANDLER")
        }
        out.append("END COMPONENT")
        return out
    }

    // MARK: flows

    static func flow(_ f: BlueprintFlow, _ c: BlueprintCompileContext) -> String {
        let steps = c.g.steps(of: f)
        var out = ["FLOW \(f.id)"]
        if !f.trigger.isEmpty { out.append("  TRIGGER: \(oneLine(f.trigger))") }
        out.append("  STEPS:")
        let width = String(steps.count).count
        for (i, id) in steps.enumerated() {
            guard let n = c.byID[id] else { continue }
            let carries = Array(Set(c.outs(id).filter { steps.contains($0.to) }.compactMap(BlueprintNames.record))).sorted()
            let num = String(repeating: " ", count: width - String(i + 1).count) + "\(i + 1)"
            out.append("    \(num). \(id) -- \(c.glyph(n)): \(oneLine(n.name))" + (carries.isEmpty ? "" : " → " + carries.joined(separator: ", ")))
        }
        for (i, id) in steps.enumerated() {
            guard let n = c.byID[id] else { continue }
            for e in n.contracts.throwsErrors { out.append("  ERROR AT \(i + 1): \(e.name) -> \(oneLine(e.handling ?? "raised to the caller"))") }
            guard n.contracts.throwsErrors.isEmpty else { continue }   // its own errors say it; a wire's policy otherwise
            for e in c.outs(id) where steps.contains(e.to) {
                if let p = e.errorPolicy, !p.isEmpty { out.append("  ERROR AT \(i + 1): \(oneLine(p))") }
            }
        }
        for (i, id) in steps.enumerated() {
            for e in c.outs(id) where steps.contains(e.to) {
                if let p = e.cancelPolicy, !p.isEmpty { out.append("  CANCEL AT \(i + 1): \(oneLine(p))") }
            }
        }
        out.append("END FLOW")
        if !c.g.project.globalInvariants.isEmpty {
            out.append("")
            out += c.g.project.globalInvariants.map { "INVARIANT: \(oneLine($0))" }
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// One line of text: a spec line never breaks mid-clause.
    static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
    }
}
