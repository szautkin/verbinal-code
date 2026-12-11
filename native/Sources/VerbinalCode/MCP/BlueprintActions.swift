// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import CoreGraphics
import Foundation
import simd

/// Blueprint Mode's tools (dev_info/architecture-builder-dev-plan.md): an assistant plans an architecture as parts and
/// wires — the same edits the person makes on the board — each checked first (crash early), each answering with the
/// blueprint's lint line, so a gap is seen the moment it opens. Every edit is a layout change: one approval, one undo
/// step, and composable in `apply_changes` (a whole chain in one call).
extension AppActions {
    /// `get_blueprint`: the blueprint as it is, what the linter says, the build order, and the roles it can use.
    func getBlueprint() -> String {
        guard let root = m.repo?.root else { return fail("no repo loaded") }
        let file = BlueprintStore.load(root: root)
        var out: [String: Any] = ["file": BlueprintStore.path, "exists": file.exists]
        if let p = file.problem { out["problem"] = p + " — fix the file; the board keeps the blueprint it had" }
        let catalog = m.shapeCatalog
        out["roles"] = catalog.ordered.map { ["id": $0.id, "name": $0.displayName, "glyph": $0.glyph2D, "tier": $0.defaultElevation, "summary": $0.summary] }
        guard let g = m.blueprint else {
            out["blueprint"] = NSNull()
            out["next"] = "add_blueprint_node(shapeID, name, intent) starts one — or apply_changes with several, wired by connect_blueprint_nodes"
            return json(out)
        }
        if let data = try? BlueprintStore.encode(g), let obj = try? JSONSerialization.jsonObject(with: data) { out["blueprint"] = obj }
        let diags = BlueprintLinter.lint(g, catalog: catalog)
        out["lint"] = ["summary": BlueprintLinter.summary(diags), "diagnostics": diags.map(Self.diagnosticDict)]
        out["order"] = g.topologicalOrder().order
        out["slabs"] = Dictionary(uniqueKeysWithValues: g.nodes.map { ($0.id, BlueprintProjection.slabID($0.id)) })
        out["kinds"] = Dictionary(uniqueKeysWithValues: g.edges.map { ($0.id, catalog.kind(of: $0, in: g).rawValue) })
        return json(out)
    }

    /// `add_blueprint_node`: one planned part, on its role's tier, to the right of the build order.
    func addBlueprintNode(_ a: [String: Any]) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        let catalog = m.shapeCatalog
        let shapeID = a["shapeID"] as? String ?? ""
        guard let role = catalog[shapeID] else {
            return fail("nothing added — no role “\(shapeID)”: use \(catalog.ordered.map(\.id).joined(separator: ", ")) (list_shape_catalog)")
        }
        let name = (a["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return fail("nothing added — a part needs a name") }
        var g = m.blueprint ?? BlueprintGraph(project: BlueprintProjectMeta(name: m.repo.map { ($0.root as NSString).lastPathComponent } ?? "architecture"))
        let id: String
        if let given = a["id"] as? String {
            guard BlueprintGraph.isSlug(given) else { return fail("nothing added — id “\(given)”: lowercase letters, digits and _, starting with a letter (e.g. \(BlueprintGraph.slug(name)))") }
            guard g.node(given) == nil else { return fail("nothing added — a part “\(given)” is already there (update_blueprint_node changes it)") }
            id = given
        } else {
            id = g.freeID(BlueprintGraph.slug(name))
        }
        var node = BlueprintNode(id: id, shapeID: shapeID, name: name, intent: a["intent"] as? String ?? "",
                                 customSystemPrompt: a["customSystemPrompt"] as? String)
        if let raw = a["contracts"] {
            switch Self.decodeContracts(raw) {
            case .success(let c): node.contracts = c
            case .failure(let why): return fail("nothing added — " + why.description)
            }
        }
        if let paths = a["boundPaths"] as? [String] {
            if let p = Self.boundPathProblem(paths) { return fail("nothing added — " + p) }
            node.boundPaths = paths
        }
        if let ex = a["exports"] as? [String: Any] {
            node.exports = BlueprintExports(interface: ex["interface"] as? String, operation: ex["operation"] as? String)
        }
        if let lane = a["lane"] as? String {
            let trimmed = lane.trimmingCharacters(in: .whitespacesAndNewlines)
            node.lane = trimmed.isEmpty ? nil : trimmed
        }
        if let cid = a["container"] as? String {
            let trimmed = cid.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                guard g.container(trimmed) != nil else {
                    let avail = g.containers.map(\.id).joined(separator: ", ")
                    return fail("nothing added — no container “\(trimmed)”" + (avail.isEmpty ? " (add_blueprint_container creates one)" : "; containers: \(avail)"))
                }
                node.container = trimmed
            }
        }
        g.nodes.append(node)
        m.applyBlueprint(g)
        let slab = BlueprintProjection.slabID(id)
        if let rawX = a["x"] as? NSNumber, let rawZ = a["z"] as? NSNumber {
            _ = m.setIslandPosition(slab, x: rawX.floatValue, y: Float(role.defaultElevation), z: rawZ.floatValue)
        } else if (a["autoArrange"] as? Bool) == true {
            m.arrangeBlueprint()
        }
        let at = m.overlay.slabs.first { $0.id == slab }
        let actualY = m.overlay.plateOffsets[slab]?.y ?? Float(role.defaultElevation)
        let yText = actualY.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(actualY))" : String(format: "%.1f", actualY)
        let place = at.map { "at x \(Int($0.centerX ?? 0)), z \(Int($0.centerZ ?? 0)), height \(yText)" } ?? ""
        return "added part \(id) — “\(name)”, \(role.glyph2D) \(role.displayName.lowercased()); its slab \(slab) stands \(place). "
            + lintLine(g) + ". Next: connect_blueprint_nodes to wire it."
    }

    /// `connect_blueprint_nodes`: a wire from one part to another — what travels, and what happens when it fails.
    func connectBlueprintNodes(_ a: [String: Any]) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        guard var g = m.blueprint else { return fail("nothing wired — there is no blueprint yet (add_blueprint_node starts one)") }
        let from = a["from"] as? String ?? "", to = a["to"] as? String ?? ""
        for end in [from, to] where g.node(end) == nil {
            let near = Suggest.nearest(end, in: g.nodes.map(\.id)).map { " (did you mean “\($0)”?)" } ?? ""
            return fail("nothing wired — no part “\(end)”\(near); parts: \(g.nodes.map(\.id).joined(separator: ", "))")
        }
        var kind: BlueprintEdge.Kind?
        if let k = a["kind"] as? String {
            guard let parsed = BlueprintEdge.Kind(rawValue: k) else {
                return fail("nothing wired — kind “\(k)”: use call, flow or feedback, or leave it out (from the tiers)")
            }
            kind = parsed
        }
        var payloadFields: [BlueprintField] = []
        if let rawFields = a["payloadFields"] {
            switch Self.decodeFields(rawFields) {
            case .success(let f): payloadFields = f
            case .failure(let why): return fail("nothing wired — " + why.description)
            }
        }
        let fromPort = a["fromPort"] as? String
        let edge = BlueprintEdge(id: a["id"] as? String, from: from, to: to, fromPort: fromPort, toPort: a["toPort"] as? String,
                                 label: a["label"] as? String ?? "", payloadType: a["payloadType"] as? String,
                                 payloadFields: payloadFields,
                                 errorPolicy: a["errorPolicy"] as? String, cancelPolicy: a["cancelPolicy"] as? String, kind: kind)
        if g.edges.contains(where: { $0.from == from && $0.to == to && $0.fromPort == fromPort }) {
            return fail("nothing wired — \(from) → \(to)\(fromPort.map { " (\($0))" } ?? "") is already wired")
        }
        guard g.edge(edge.id) == nil else { return fail("nothing wired — a wire “\(edge.id)” is already there (give another id, or update_blueprint_edge)") }
        var trial = g; trial.edges.append(edge)
        if kind != .feedback, let loop = trial.topologicalOrder().cycle, g.topologicalOrder().cycle == nil {
            return fail("nothing wired — it would close the loop \(loop.joined(separator: " → ")). If the loop is meant (a retry, a state machine), give kind: feedback")
        }
        g.edges.append(edge)
        m.applyBlueprint(g)
        if !m.blueprintLayoutLocked && !g.containers.isEmpty {
            m.reprojectBlueprint(resetPositions: true)
        }
        let k = m.shapeCatalog.kind(of: edge, in: g)
        let meaning: String
        switch k {
        case .call: meaning = "a call: \(from) may depend on \(to)"
        case .flow: meaning = "a flow: \(from) hands its result on; \(to) may know \(from)'s output"
        case .feedback: meaning = "feedback: a meant loop, left out of the build order"
        }
        return "wired \(from) → \(to) (\(edge.id)) — \(meaning). " + lintLine(g)
    }

    // MARK: helpers

    func lintLine(_ g: BlueprintGraph) -> String { BlueprintLinter.summary(BlueprintLinter.lint(g, catalog: m.shapeCatalog)) }

    static func diagnosticDict(_ d: BlueprintDiagnostic) -> [String: Any] {
        var out: [String: Any] = ["severity": d.severity.rawValue, "rule": d.rule, "message": d.message, "suggestion": d.suggestion]
        if let n = d.node { out["node"] = n }
        if let e = d.edge { out["edge"] = e }
        return out
    }

    /// A part's contracts from a tool's argument, every misspelt key named (plain Codable would drop it silently).
    static func decodeContracts(_ raw: Any) -> Result<BlueprintContracts, BlueprintArgError> {
        guard let dict = raw as? [String: Any] else { return .failure(BlueprintArgError("contracts is an object: {inputs, outputs, requires, ensures, invariants, throwsErrors, entityFields, states}")) }
        let probe: [String: Any] = ["nodes": [["id": "x", "shapeID": "x", "name": "x", "contracts": dict]]]
        let problems = BlueprintGraph.problems(in: probe).map { $0.replacingOccurrences(of: "nodes[0].", with: "") }
        guard problems.isEmpty else { return .failure(BlueprintArgError(problems.joined(separator: "; "))) }
        do {
            return .success(try JSONDecoder().decode(BlueprintContracts.self, from: JSONSerialization.data(withJSONObject: dict)))
        } catch {
            return .failure(BlueprintArgError("contracts can't be read: \(error.localizedDescription)"))
        }
    }

    /// A wire's optional narrow `payloadFields` list (`[{name, type, constraints?}]`).
    static func decodeFields(_ raw: Any) -> Result<[BlueprintField], BlueprintArgError> {
        guard let arr = raw as? [Any] else { return .failure(BlueprintArgError("payloadFields is a list of {name, type, constraints?}")) }
        let probe: [String: Any] = ["edges": [["from": "x", "to": "x", "payloadFields": arr]]]
        let problems = BlueprintGraph.problems(in: probe).map { $0.replacingOccurrences(of: "edges[0].", with: "") }
        guard problems.isEmpty else { return .failure(BlueprintArgError(problems.joined(separator: "; "))) }
        do {
            return .success(try JSONDecoder().decode([BlueprintField].self, from: JSONSerialization.data(withJSONObject: arr)))
        } catch {
            return .failure(BlueprintArgError("payloadFields can't be read: \(error.localizedDescription)"))
        }
    }

    /// Where a part's code will live: repo-relative folders or files (they need not exist yet — the part is planned).
    static func boundPathProblem(_ paths: [String]) -> String? {
        let bad = paths.filter { $0.isEmpty || $0.hasPrefix("/") || $0.split(separator: "/").contains("..") }
        return bad.isEmpty ? nil : "boundPaths are repo-relative folders or files: \(bad.map { "“\($0)”" }.joined(separator: ", "))"
    }
}

struct BlueprintArgError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

// MARK: - Phase 3: the whole authoring surface — every field of the blueprint reachable by a tool

extension AppActions {
    private func part(_ g: BlueprintGraph, _ id: String) -> Result<Int, BlueprintArgError> {
        if let i = g.nodes.firstIndex(where: { $0.id == id }) { return .success(i) }
        let near = Suggest.nearest(id, in: g.nodes.map(\.id)).map { " (did you mean “\($0)”?)" } ?? ""
        return .failure(BlueprintArgError("no part “\(id)”\(near); parts: \(g.nodes.map(\.id).joined(separator: ", "))"))
    }
    private func wire(_ g: BlueprintGraph, _ a: [String: Any]) -> Result<Int, BlueprintArgError> {
        if let id = a["id"] as? String {
            if let i = g.edges.firstIndex(where: { $0.id == id }) { return .success(i) }
            let near = Suggest.nearest(id, in: g.edges.map(\.id)).map { " (did you mean “\($0)”?)" } ?? ""
            return .failure(BlueprintArgError("no wire “\(id)”\(near)"))
        }
        if let from = a["from"] as? String, let to = a["to"] as? String {
            let hits = g.edges.indices.filter { g.edges[$0].from == from && g.edges[$0].to == to }
            if hits.count == 1 { return .success(hits[0]) }
            return .failure(BlueprintArgError(hits.isEmpty ? "no wire \(from) → \(to)" : "\(hits.count) wires \(from) → \(to) — name one by id: \(hits.map { g.edges[$0].id }.joined(separator: ", "))"))
        }
        return .failure(BlueprintArgError("name the wire by id (get_blueprint lists them), or by from and to"))
    }

    /// `update_blueprint_node`: change what a part is — its name, role, intent, contracts (the sections given replace
    /// those sections), where its code lives, its prompt, or whether an assistant is building it. Its id stays: the
    /// specs, its slab and the wires name it.
    func updateBlueprintNode(_ a: [String: Any]) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        guard var g = m.blueprint else { return fail("nothing changed — there is no blueprint yet") }
        let i: Int
        switch part(g, a["id"] as? String ?? "") { case .success(let x): i = x; case .failure(let e): return fail("nothing changed — " + e.description) }
        var n = g.nodes[i]
        noteReading(BlueprintProjection.slabID(n.id))   // an architect walks over to the part being changed
        if let name = a["name"] as? String {
            guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return fail("nothing changed — a part needs a name") }
            n.name = name
        }
        if let shapeID = a["shapeID"] as? String {
            guard m.shapeCatalog[shapeID] != nil else {
                return fail("nothing changed — no role “\(shapeID)”: use \(m.shapeCatalog.ordered.map(\.id).joined(separator: ", "))")
            }
            n.shapeID = shapeID
        }
        if let intent = a["intent"] as? String { n.intent = intent }
        if let p = a["customSystemPrompt"] as? String { n.customSystemPrompt = p.isEmpty ? nil : p }
        if let raw = a["contracts"] {
            guard let patch = raw as? [String: Any] else { return fail("nothing changed — contracts is an object of the sections to replace") }
            var merged = ((try? JSONSerialization.jsonObject(with: JSONEncoder().encode(n.contracts))) as? [String: Any]) ?? [:]
            for (k, v) in patch { merged[k] = v }
            switch Self.decodeContracts(merged) {
            case .success(let c): n.contracts = c
            case .failure(let why): return fail("nothing changed — " + why.description)
            }
        }
        if let paths = a["boundPaths"] as? [String] {
            if let p = Self.boundPathProblem(paths) { return fail("nothing changed — " + p) }
            n.boundPaths = paths
        }
        if let ex = a["exports"] {
            if ex is NSNull { n.exports = nil }
            else if let d = ex as? [String: Any] { n.exports = BlueprintExports(interface: d["interface"] as? String, operation: d["operation"] as? String) }
        }
        if let lane = a["lane"] as? String {
            let trimmed = lane.trimmingCharacters(in: .whitespacesAndNewlines)
            n.lane = trimmed.isEmpty ? nil : trimmed
        }
        if let cid = a["container"] as? String {
            let trimmed = cid.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { n.container = nil }
            else {
                guard g.container(trimmed) != nil else {
                    return fail("nothing changed — no container “\(trimmed)” (containers: \(g.containers.map(\.id).joined(separator: ", ")))")
                }
                n.container = trimmed
            }
        }
        if let b = a["building"] as? Bool { n.building = b }
        if let cs = a["customShape"] as? String {
            if cs.isEmpty { n.customShape = nil }
            else {
                let key = cs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard let parsed = ShapeCatalog.geometries[key]
                        ?? ShapeClass.allCases.first(where: { $0.label.caseInsensitiveCompare(key) == .orderedSame }) else {
                    return fail("nothing changed — customShape “\(cs)”: use \(ShapeClass.allCases.map(\.label).joined(separator: ", ")), or \"\" to reset")
                }
                n.customShape = parsed
            }
        }
        if let cc = a["customColor"] as? String {
            if cc.isEmpty { n.customColor = nil }
            else {
                guard CodeFlowSpec.isHex(cc) else { return fail("nothing changed — customColor “\(cc)”: use #RRGGBB or \"\" to reset") }
                n.customColor = cc
            }
        }
        if let sc = a["customScale"] as? NSNumber {
            let v = min(max(sc.floatValue, 0.5), 2.5)
            n.customScale = abs(v - 1.0) < 0.005 ? nil : v
        }
        if let status = a["status"] as? String {
            switch status {
            case "planned": n.building = false
            case "building", "inProgress", "in_progress": n.building = true
            case "implemented", "verified":
                return fail("nothing changed — “\(status)” is worked out from the repository, never set: bind the part's code (boundPaths) and the board shows it built; verified is built with no lint errors and no broken rules")
            default: return fail("nothing changed — status “\(status)”: use planned or building")
            }
        }
        guard n != g.nodes[i] else { return "nothing to change — \(n.id) already says that. " + lintLine(g) }
        g.nodes[i] = n
        m.applyBlueprint(g)
        return "updated part \(n.id) (“\(n.name)”). " + lintLine(g)
    }

    /// `remove_blueprint_node`: a part, its wires, and any flow that started at it — one change, one undo.
    func removeBlueprintNode(_ a: [String: Any]) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        guard var g = m.blueprint else { return fail("nothing removed — there is no blueprint") }
        let i: Int
        switch part(g, a["id"] as? String ?? "") { case .success(let x): i = x; case .failure(let e): return fail("nothing removed — " + e.description) }
        let id = g.nodes[i].id, name = g.nodes[i].name
        let wires = g.edges.filter { $0.from == id || $0.to == id }.map(\.id)
        let flows = g.flows.filter { $0.entry == id }.map(\.id)
        g.nodes.remove(at: i)
        g.edges.removeAll { wires.contains($0.id) }
        g.flows.removeAll { flows.contains($0.id) }
        m.applyBlueprint(g)
        var line = "removed part \(id) (“\(name)”) and its slab"
        if !wires.isEmpty { line += ", its wire\(wires.count == 1 ? "" : "s") \(wires.joined(separator: ", "))" }
        if !flows.isEmpty { line += ", the flow\(flows.count == 1 ? "" : "s") it started (\(flows.joined(separator: ", ")))" }
        return line + ". " + lintLine(g)
    }

    /// `update_blueprint_edge`: what travels on a wire, what happens when it fails, its ports, its kind ("" = by the
    /// tiers). Its ends stay — to move a wire, remove it and connect again.
    func updateBlueprintEdge(_ a: [String: Any]) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        guard var g = m.blueprint else { return fail("nothing changed — there is no blueprint") }
        let i: Int
        switch wire(g, a) { case .success(let x): i = x; case .failure(let e): return fail("nothing changed — " + e.description) }
        var e = g.edges[i]
        func text(_ key: String) -> String?? { a[key].map { ($0 as? String).flatMap { $0.isEmpty ? nil : $0 } } }
        if let l = a["label"] as? String { e.label = l }
        if let v = text("payloadType") { e.payloadType = v }
        if let rawFields = a["payloadFields"] {
            switch Self.decodeFields(rawFields) {
            case .success(let f): e.payloadFields = f
            case .failure(let why): return fail("nothing changed — " + why.description)
            }
        }
        if let v = text("errorPolicy") { e.errorPolicy = v }
        if let v = text("cancelPolicy") { e.cancelPolicy = v }
        if let v = text("fromPort") { e.fromPort = v }
        if let v = text("toPort") { e.toPort = v }
        if let k = a["kind"] as? String {
            if k.isEmpty { e.kind = nil }
            else {
                guard let parsed = BlueprintEdge.Kind(rawValue: k) else { return fail("nothing changed — kind “\(k)”: use call, flow or feedback, or \"\" for the tiers") }
                e.kind = parsed
            }
        }
        guard e != g.edges[i] else { return "nothing to change — \(e.id) already says that. " + lintLine(g) }
        var trial = g; trial.edges[i] = e
        if let loop = trial.topologicalOrder().cycle, g.topologicalOrder().cycle == nil {
            return fail("nothing changed — it would close the loop \(loop.joined(separator: " → ")); keep it kind: feedback")
        }
        g = trial
        m.applyBlueprint(g)
        return "updated wire \(e.id) (\(e.from) → \(e.to), \(m.shapeCatalog.kind(of: e, in: g).rawValue)). " + lintLine(g)
    }

    /// `remove_blueprint_edge`: one wire.
    func removeBlueprintEdge(_ a: [String: Any]) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        guard var g = m.blueprint else { return fail("nothing removed — there is no blueprint") }
        let i: Int
        switch wire(g, a) { case .success(let x): i = x; case .failure(let e): return fail("nothing removed — " + e.description) }
        let e = g.edges.remove(at: i)
        m.applyBlueprint(g)
        return "removed wire \(e.id) (\(e.from) → \(e.to)). " + lintLine(g)
    }

    /// `update_blueprint`: the project itself — its name, summary, system-wide invariants, notes on the stack — and
    /// its named flows (the list given replaces them). Starts the blueprint when there is none.
    func updateBlueprint(_ a: [String: Any]) -> String {
        guard let repo = m.repo else { return fail("no repo loaded") }
        var g = m.blueprint ?? BlueprintGraph(project: BlueprintProjectMeta(name: (repo.root as NSString).lastPathComponent))
        if let v = a["name"] as? String {
            guard !v.trimmingCharacters(in: .whitespaces).isEmpty else { return fail("nothing changed — the project needs a name") }
            g.project.name = v
        }
        if let v = a["summary"] as? String { g.project.summary = v }
        if let v = a["globalInvariants"] as? [String] { g.project.globalInvariants = v }
        if let v = a["targetNotes"] as? String { g.project.targetNotes = v.isEmpty ? nil : v }
        if let p = a["pattern"] as? String {
            if p.isEmpty { g.project.pattern = nil }
            else {
                guard let parsed = BlueprintPattern(rawValue: p) else {
                    return fail("nothing changed — pattern “\(p)”: use \(BlueprintPattern.allCases.map(\.rawValue).joined(separator: ", ")), or \"\" to clear")
                }
                g.project.pattern = parsed
            }
        }
        if let raw = a["flows"] {
            guard let list = raw as? [[String: Any]] else { return fail("nothing changed — flows is a list of {id, name, trigger, entry}") }
            var flows: [BlueprintFlow] = []
            for (k, f) in list.enumerated() {
                guard let id = f["id"] as? String, BlueprintGraph.isSlug(id) else { return fail("nothing changed — flows[\(k)].id: lowercase letters, digits and _") }
                guard let entry = f["entry"] as? String, g.node(entry) != nil else {
                    return fail("nothing changed — flows[\(k)].entry names no part (parts: \(g.nodes.map(\.id).joined(separator: ", ")))")
                }
                guard !flows.contains(where: { $0.id == id }) else { return fail("nothing changed — two flows have the id “\(id)”") }
                flows.append(BlueprintFlow(id: id, name: f["name"] as? String ?? id, trigger: f["trigger"] as? String ?? "", entry: entry))
            }
            g.flows = flows
        }
        guard g != m.blueprint else { return "nothing to change. " + lintLine(g) }
        m.applyBlueprint(g)
        let flows = g.flows.map { "\($0.id) (\(g.steps(of: $0).count) step\(g.steps(of: $0).count == 1 ? "" : "s"))" }
        return "updated the blueprint “\(g.project.name)”" + (flows.isEmpty ? "" : " — flows: " + flows.joined(separator: ", ")) + ". " + lintLine(g)
    }

    /// `list_shape_catalog`: every role a part can play — built in, the person's, the project's — with its system
    /// prompt; a definition file that can't be used is listed with what is wrong with it.
    func listShapeCatalog() -> String {
        let c = m.shapeCatalog
        let used = Set(c.ordered.map(\.id))
        return json(["roles": c.ordered.map { a -> [String: Any] in
            var d: [String: Any] = ["id": a.id, "name": a.displayName, "glyph": a.glyph2D, "geometry": a.geometry, "color": a.color,
                                    "tier": a.defaultElevation, "layer": a.defaultTag, "summary": a.summary, "pslConstructs": a.pslConstructs,
                                    "ports": ["in": a.ports.in.map(\.name), "out": a.ports.out.map(\.name), "branches": a.ports.branches],
                                    "neverDependsOn": a.neverDependsOn, "systemPrompt": a.systemPrompt]
            if let e = c.entries.last(where: { $0.id == a.id && $0.archetype != nil }) { d["source"] = e.source.label }
            return d
        }, "problems": c.entries.filter { $0.problem != nil }.map { ["id": $0.id, "file": $0.source.label, "problem": $0.problem!] },
           "geometries": ShapeCatalog.geometries.keys.sorted(),
           "unused": c.entries.filter { $0.archetype != nil && !used.contains($0.id) }.map(\.id)])
    }

    /// `register_shape_type`: a new role (or the project's own version of one) as a JSON definition — written into
    /// `.verbinal-code/shapes/<id>.json` (committed, shared with the team) or the person's own shapes folder.
    func registerShapeType(_ a: [String: Any]) -> String {
        guard let def = a["definition"] as? [String: Any] else { return fail("nothing registered — definition is the shape's JSON object (list_shape_catalog shows the format)") }
        let known = Set(["id", "displayName", "glyph2D", "geometry", "color", "defaultElevation", "defaultTag", "summary", "pslConstructs",
                         "ports", "lintPolicy", "neverDependsOn", "systemPrompt", "pslTemplate", "$schema"])
        let unknown = def.keys.filter { !known.contains($0) }.sorted()
        guard unknown.isEmpty else { return fail("nothing registered — unknown key\(unknown.count == 1 ? "" : "s") \(unknown.map { "`\($0)`" }.joined(separator: ", ")) — valid: \(known.sorted().joined(separator: ", "))") }
        let shape: ShapeArchetype
        do { shape = try JSONDecoder().decode(ShapeArchetype.self, from: JSONSerialization.data(withJSONObject: def)) }
        catch let DecodingError.keyNotFound(key, _) { return fail("nothing registered — missing `\(key.stringValue)`") }
        catch { return fail("nothing registered — \(error.localizedDescription)") }
        let problems = ShapeCatalog.problems(shape)
        guard problems.isEmpty else { return fail("nothing registered — " + problems.joined(separator: "; ")) }
        let data: Data
        do { data = try ShapeCatalog.encode(shape) } catch { return fail("nothing registered — \(error.localizedDescription)") }
        let scope = a["scope"] as? String ?? "project"
        let builtIn = ShapeCatalog.builtIn.contains { $0.id == shape.id }
        switch scope {
        case "project":
            guard let root = m.repo?.root else { return fail("no repo loaded — a project shape lives in the repository") }
            do { try RepoPaths.write(data, to: "\(ShapeCatalog.projectFolder)/\(shape.id).json", root: root) }
            catch { return fail("nothing registered — \(error.localizedDescription)") }
        case "global":
            let dir = ShapeCatalog.globalFolder
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try data.write(to: dir.appendingPathComponent("\(shape.id).json"))
            } catch { return fail("nothing registered — \(error.localizedDescription)") }
        default: return fail("nothing registered — scope “\(scope)”: project or global")
        }
        m.reloadShapeCatalog()
        m.reprojectBlueprint()
        return "registered \(shape.glyph2D) \(shape.displayName) (\(shape.id)) for \(scope == "project" ? "this project (\(ShapeCatalog.projectFolder)/\(shape.id).json — commit it to share it)" : "you, in every project")"
            + (builtIn ? " — it replaces the built-in \(shape.id) here" : "") + ". add_blueprint_node(shapeID: \"\(shape.id)\") uses it."
    }
}

// MARK: - Phase 4: compiling the blueprint, and what an assistant builds from

extension AppActions {
    /// `compile_blueprint`: the specs (PSL), the architecture and the implementation plan into `spec/`; the dependency
    /// rules onto the board; a walk-through per flow into `.verbinal-code/flows`. Refused while the linter has errors.
    /// A spec file edited by hand is kept (overwrite: true replaces it); one no longer made is removed.
    func compileBlueprint(_ a: [String: Any]) -> String {
        guard let root = m.repo?.root else { return fail("no repo loaded") }
        guard let g = m.blueprint else { return fail("nothing compiled — there is no blueprint (add_blueprint_node starts one)") }
        let catalog = m.shapeCatalog
        let lint = BlueprintLinter.lint(g, catalog: catalog)
        let errors = BlueprintLinter.errors(lint)
        guard errors.isEmpty else {
            return fail("nothing compiled — fix \(errors.count == 1 ? "this error" : "these errors") first:\n" + errors.map(\.line).joined(separator: "\n"))
        }
        let c = BlueprintCompileContext(g, catalog: catalog)
        let files = PSLCompiler.compile(c).merging(PlanCompiler.compile(c)) { a, _ in a }
        let report = SpecFiles.write(files, root: root, overwrite: (a["overwrite"] as? Bool) ?? false)
        var lines = ["compiled \(files.count) spec files: \(report.written.count) written, \(report.unchanged.count) unchanged"
                     + (report.removed.isEmpty ? "" : ", \(report.removed.count) removed (\(report.removed.joined(separator: ", ")))")]
        if !report.keptEdited.isEmpty { lines.append("kept, edited by hand: \(report.keptEdited.joined(separator: ", ")) — overwrite: true replaces them") }
        if !report.keptNotOurs.isEmpty { lines.append("left alone, not the compiler's files: \(report.keptNotOurs.joined(separator: ", "))") }
        if !report.failed.isEmpty { lines.append("couldn't write: \(report.failed.joined(separator: ", "))") }
        if (a["updateDependencyRules"] as? Bool) ?? true {
            let generated = RuleDeriver.rules(c)
            let merged = RuleDeriver.merged(generated, into: m.overlay.dependencyRules)
            if merged != m.overlay.dependencyRules { m.overlay.dependencyRules = merged; m.overlayChanged() }
            lines.append("dependency rules: \(generated.count) from the blueprint, ahead of your own (check_dependencies judges the code)")
        }
        if (a["generateCodeFlow"] as? Bool) ?? true {
            var saved: [String] = []
            for (slug, spec) in FlowDeriver.flows(c) {
                do { _ = try CodeFlowStore.save(spec, slug: slug, root: root); saved.append(slug) }
                catch { lines.append("couldn't save the walk-through \(slug): \(error.localizedDescription)") }
            }
            if !saved.isEmpty { lines.append("walk-throughs: \(saved.joined(separator: ", ")) — play_code_flow plays one") }
        }
        let warnings = lint.count
        lines.append(warnings == 0 ? "lint: clean" : BlueprintLinter.summary(lint) + " — gaps the specs carry as they are")
        return lines.joined(separator: "\n")
    }

    /// `get_build_plan`: the order to build the parts in (foundation first), each part's spec and what it depends on.
    func getBuildPlan() -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        guard let g = m.blueprint else { return fail("there is no blueprint") }
        let c = BlueprintCompileContext(g, catalog: m.shapeCatalog)
        return json(PlanCompiler.buildPlan(c, lint: BlueprintLinter.lint(g, catalog: m.shapeCatalog)))
    }

    /// `get_build_packet`: one part, everything needed to build it in any stack.
    func getBuildPacket(_ nodeId: String) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        guard let g = m.blueprint else { return fail("there is no blueprint") }
        let c = BlueprintCompileContext(g, catalog: m.shapeCatalog)
        noteReading(BlueprintProjection.slabID(nodeId))   // an assistant takes up a part: an architect points at it
        guard let p = PlanCompiler.packet(nodeId, c) else {
            let near = Suggest.nearest(nodeId, in: g.nodes.map(\.id)).map { " (did you mean “\($0)”?)" } ?? ""
            return fail("no part “\(nodeId)”\(near) — get_build_plan lists them in order")
        }
        return json(p.json)
    }
}

// MARK: - Phase 5: a new architecture project

extension AppActions {
    /// `init_architecture_project`: a new folder with its blueprint, first specs and git repository, opened. In the
    /// sandboxed app the person says where, in the Save panel (an app may only create where the person points); the
    /// unsandboxed development build takes `path`.
    func initArchitectureProject(_ a: [String: Any]) -> String {
        let name = (a["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return fail("nothing created — the project needs a name") }
        let starter = a["starter"] as? String ?? "blank"
        guard ["blank", "signup"].contains(starter) else { return fail("nothing created — starter “\(starter)”: blank or signup") }
        let sandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
        let path = (a["path"] as? String).map { ($0 as NSString).expandingTildeInPath }
        let url: URL
        if let path, !path.isEmpty, !sandboxed {
            url = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            let near = path.map { URL(fileURLWithPath: ($0 as NSString).deletingLastPathComponent, isDirectory: true) }
            guard let picked = chooseNewProjectLocation(name: path.map { ($0 as NSString).lastPathComponent } ?? name, near: near) else {
                return fail("nothing created — the person closed the Save panel")
            }
            url = picked
        }
        switch m.createArchitectureProject(at: url, name: name, summary: a["summary"] as? String ?? "", example: starter == "signup") {
        case .failure(let f): return fail("nothing created — " + f.description)
        case .success(let r):
            return "created \(r.root) and opened it — its blueprint (\(BlueprintStore.path)), its first specs (spec/)"
                + (r.gitInitialized ? ", a git repository" + (r.committed ? " with a first commit" : "") : "")
                + (r.warning.map { "; \($0)" } ?? "") + ". Next: add_blueprint_node, or get_blueprint."
        }
    }
}

// MARK: - Phase 6: the blueprint against the live code

extension AppActions {
    /// `verify_blueprint`: each part's lifecycle from the repository — its code, its gaps, the dependency rules its code
    /// breaks (with the file pairs) — and what is left to build.
    func verifyBlueprint() -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        guard let g = m.blueprint else { return fail("there is no blueprint") }
        let states = m.blueprintStates
        let c = BlueprintCompileContext(g, catalog: m.shapeCatalog)
        var counts: [String: Int] = [:]
        let parts = c.buildOrder.compactMap { id -> [String: Any]? in
            guard let n = g.node(id), let s = states[id] else { return nil }
            counts[s.lifecycle.rawValue, default: 0] += 1
            var d: [String: Any] = ["id": id, "name": n.name, "lifecycle": s.lifecycle.rawValue, "files": s.files, "tests": s.tests, "gaps": s.gaps]
            if !n.boundPaths.isEmpty { d["boundPaths"] = n.boundPaths } else { d["unbound"] = "no boundPaths — its code has nowhere to land (update_blueprint_node)" }
            if !s.breaks.isEmpty {
                d["breaks"] = s.breaks.map { ["from": $0.from, "to": $0.to, "rule": $0.why, "files": $0.files] as [String: Any] }
            }
            return d
        }
        let breaks = states.values.flatMap(\.breaks)
        var out: [String: Any] = ["parts": parts, "lifecycles": counts,
                                  "summary": "\(counts["verified"] ?? 0) verified · \(counts["implemented"] ?? 0) implemented · \(counts["building"] ?? 0) building · \(counts["planned"] ?? 0) planned of \(g.nodes.count)"]
        if m.overlay.dependencyRules.rules.contains(where: { ($0.why ?? "").hasPrefix(RuleDeriver.mark) }) == false {
            out["rules"] = "the blueprint's rules aren't on the board — compile_blueprint puts them there, then breaks are checked"
        }
        if !breaks.isEmpty {
            var seen = Set<String>()
            out["breaks"] = breaks.filter { seen.insert("\($0.from)>\($0.to)").inserted }
                .map { ["from": $0.from, "to": $0.to, "rule": $0.why, "files": $0.files] as [String: Any] }
        }
        return json(out)
    }

    /// `arrange_blueprint`: re-compose all blueprint parts using an architectural pattern (`pipeline`, `vertical_slices`,
    /// `layered`, `hexagonal`, `hub_and_spoke`) and frame them in the gallery hero view.
    func arrangeBlueprint(_ a: [String: Any] = [:]) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        guard let g = m.blueprint, (!g.nodes.isEmpty || !g.containers.isEmpty) else { return fail("nothing to arrange — the blueprint has no parts yet") }
        var pattern: BlueprintPattern? = nil
        if let p = a["pattern"] as? String, !p.isEmpty {
            guard let parsed = BlueprintPattern(rawValue: p) else {
                return fail("nothing arranged — pattern “\(p)”: use \(BlueprintPattern.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            pattern = parsed
        }
        let active = pattern ?? g.project.pattern ?? .pipeline
        let layout = BlueprintLayout.compose(g, catalog: m.shapeCatalog, pattern: active)
        let cols = max((layout.values.map(\.column).max() ?? 0) + 1, g.containers.count)
        m.arrangeBlueprint(pattern: pattern)
        return "arranged \(g.nodes.count) blueprint part\(g.nodes.count == 1 ? "" : "s") with \(active.displayName) (\(active.rawValue)) across \(cols) column\(cols == 1 ? "" : "s") and framed the board."
    }

    // MARK: - Hierarchical Containers (C4 Level 1 ↔ Level 2) & Architectural Shape Packs

    /// `add_blueprint_container`: adds a high-level architectural district (e.g. Frontend, Backend, Data & Security)
    /// rendered as a 3D platform enclosing its member parts (or a sleek Level-1 monolith when collapsed/empty).
    func addBlueprintContainer(_ a: [String: Any]) -> String {
        guard let repo = m.repo else { return fail("no repo loaded") }
        let name = (a["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return fail("nothing added — a container needs a name") }
        var g = m.blueprint ?? BlueprintGraph(project: BlueprintProjectMeta(name: (repo.root as NSString).lastPathComponent))
        let id: String
        if let given = a["id"] as? String, !given.isEmpty {
            guard BlueprintGraph.isSlug(given) else { return fail("nothing added — id “\(given)”: lowercase letters, digits and _, starting with a letter") }
            guard g.container(given) == nil else { return fail("nothing added — container “\(given)” already exists (update_blueprint_container changes it)") }
            id = given
        } else {
            let base = BlueprintGraph.slug(name)
            var candidate = base, idx = 2
            while g.container(candidate) != nil { candidate = "\(base)_\(idx)"; idx += 1 }
            id = candidate
        }
        let color = a["color"] as? String ?? "#3B82F6"
        guard CodeFlowSpec.isHex(color) else { return fail("nothing added — color “\(color)”: use #RRGGBB") }
        let order = (a["order"] as? NSNumber)?.intValue ?? ((g.containers.map(\.order).max() ?? -1) + 1)
        let elevation = (a["elevation"] as? NSNumber)?.floatValue ?? 0
        let collapsed = (a["collapsed"] as? Bool) ?? false
        let container = BlueprintContainer(id: id, name: name, subtitle: a["subtitle"] as? String ?? "",
                                           color: color, elevation: elevation, order: order, collapsed: collapsed)
        g.containers.append(container)
        m.applyBlueprint(g)
        m.pendingBlueprintAutoFit = true
        return "added container \(id) — “\(name)”\(container.subtitle.isEmpty ? "" : " (\(container.subtitle))") at order \(order), elevation \(Int(elevation)). Next: add_blueprint_node(..., container: \"\(id)\")."
    }

    /// `update_blueprint_container`: update a container's name, subtitle, color, elevation, order, or collapsed state.
    func updateBlueprintContainer(_ a: [String: Any]) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        guard var g = m.blueprint else { return fail("nothing changed — there is no blueprint yet") }
        let id = a["id"] as? String ?? ""
        guard let idx = g.containers.firstIndex(where: { $0.id == id }) else {
            return fail("nothing changed — no container “\(id)” (containers: \(g.containers.map(\.id).joined(separator: ", ")))")
        }
        var c = g.containers[idx]
        if let name = a["name"] as? String {
            guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return fail("nothing changed — a container needs a name") }
            c.name = name
        }
        if let sub = a["subtitle"] as? String { c.subtitle = sub }
        if let col = a["color"] as? String {
            guard CodeFlowSpec.isHex(col) else { return fail("nothing changed — color “\(col)”: use #RRGGBB") }
            c.color = col
        }
        if let el = a["elevation"] as? NSNumber { c.elevation = el.floatValue }
        if let ord = a["order"] as? NSNumber { c.order = ord.intValue }
        if let col = a["collapsed"] as? Bool { c.collapsed = col }
        if let sh = a["shape"] as? String {
            guard let parsed = PlateShape(rawValue: sh.lowercased()) else {
                return fail("nothing changed — shape “\(sh)”: use rect, octagon, or circle")
            }
            c.shape = parsed
        }
        if let sc = a["scale"] as? NSNumber { c.scale = min(max(sc.floatValue, 0.65), 2.0) }
        guard c != g.containers[idx] else { return "nothing to change — container \(id) already matches." }
        let oldElevation = g.containers[idx].elevation
        let collapsedChanged = (c.collapsed != g.containers[idx].collapsed)
        g.containers[idx] = c
        if abs(c.elevation - oldElevation) > 1e-4 {
            let dy = c.elevation - oldElevation
            for sid in m.blueprintContainerMemberSlabs(c.id) {
                m.overlay.plateOffsets[sid, default: .zero].y += dy
            }
        }
        m.applyBlueprint(g)
        if collapsedChanged { m.pendingBlueprintAutoFit = true }
        return "updated container \(c.id) (“\(c.name)” — \(c.shape.rawValue), \(String(format: "%.2f×", c.scale)), \(c.collapsed ? "overview/collapsed" : "detailed/expanded"))."
    }

    /// `remove_blueprint_container`: removes a container boundary while keeping its member parts intact (unassigned).
    func removeBlueprintContainer(_ a: [String: Any]) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        guard var g = m.blueprint else { return fail("nothing removed — there is no blueprint") }
        let id = a["id"] as? String ?? ""
        guard let idx = g.containers.firstIndex(where: { $0.id == id }) else {
            return fail("nothing removed — no container “\(id)”")
        }
        let removed = g.containers.remove(at: idx)
        if (a["removeParts"] as? Bool) == true {
            // The foundation with everything on it: its parts, their wires, and the flows they start.
            let parts = Set(g.nodes.filter { $0.container == id }.map(\.id))
            let wires = g.edges.filter { parts.contains($0.from) || parts.contains($0.to) }.count
            g.nodes.removeAll { parts.contains($0.id) }
            g.edges.removeAll { parts.contains($0.from) || parts.contains($0.to) }
            g.flows.removeAll { parts.contains($0.entry) }
            m.applyBlueprint(g)
            return "removed container \(removed.id) (“\(removed.name)”) with its \(parts.count) part(s) and \(wires) wire(s). " + lintLine(g)
        }
        var unassigned = 0
        for i in g.nodes.indices where g.nodes[i].container == id {
            g.nodes[i].container = nil
            unassigned += 1
        }
        m.applyBlueprint(g)
        return "removed container \(removed.id) (“\(removed.name)”)\(unassigned > 0 ? " and unassigned \(unassigned) part(s)" : "")."
    }

    /// `set_blueprint_detail`: switches C4 progressive detail level (`overview` collapses all containers to monoliths;
    /// `detailed` expands all containers; or targets one `container`), toggles the 3 independent label switches
    /// (`showContainerLabels`, `showComponentLabels`, `showWireLabels`, or `showAllLabels`), and optionally switches
    /// the active `layer` (`blueprint` | `both` | `code`).
    func setBlueprintDetail(_ a: [String: Any]) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        var notes: [String] = []
        if let all = a["showAllLabels"] as? Bool {
            m.showBlueprintContainerLabels = all
            m.showBlueprintComponentLabels = all
            m.showBlueprintWireLabels = all
            notes.append("all labels \(all ? "on" : "off")")
        }
        if let showContainers = a["showContainerLabels"] as? Bool {
            m.showBlueprintContainerLabels = showContainers
            notes.append("high-level labels \(showContainers ? "on" : "off")")
        }
        if let showComponents = a["showComponentLabels"] as? Bool {
            m.showBlueprintComponentLabels = showComponents
            notes.append("component labels \(showComponents ? "on" : "hover/select only")")
        }
        if let showWires = a["showWireLabels"] as? Bool {
            m.showBlueprintWireLabels = showWires
            notes.append("wire labels \(showWires ? "on" : "hover/select only")")
        }
        if let layer = a["layer"] as? String, !layer.isEmpty {
            switch layer.lowercased() {
            case "blueprint", "architecture":
                m.blueprintLayer = .blueprint; notes.append("layer=blueprint")
            case "both":
                m.blueprintLayer = .both; notes.append("layer=both")
            case "code":
                m.blueprintLayer = .code; notes.append("layer=code")
            default:
                return fail("layer “\(layer)”: use blueprint, both, or code")
            }
        }
        if let cid = a["container"] as? String, !cid.isEmpty {
            guard let c = m.blueprint?.container(cid) else {
                return fail("no container “\(cid)”")
            }
            let collapsed = (a["collapsed"] as? Bool) ?? !c.collapsed
            m.setBlueprintContainerCollapsed(cid, collapsed)
            notes.append("\(cid) \(collapsed ? "collapsed (overview)" : "expanded (detailed)")")
        } else if let level = a["level"] as? String, !level.isEmpty {
            switch level.lowercased() {
            case "overview", "l1", "containers", "collapsed":
                m.setBlueprintContainersCollapsed(true)
                notes.append("C4 Level 1 overview (all containers collapsed)")
            case "detailed", "l2", "components", "expanded":
                m.setBlueprintContainersCollapsed(false)
                notes.append("C4 Level 2 detailed (all containers expanded)")
            default:
                return fail("level “\(level)”: use overview or detailed")
            }
        }
        return notes.isEmpty ? "specify level (overview | detailed), container, layer, or label switches" : "set blueprint view: " + notes.joined(separator: "; ")
    }

    /// `register_shape_pack`: writes an architectural shape pack (e.g. `web_fullstack` → `route`, `client_state`,
    /// `middleware`, `endpoint`) into `.verbinal-code/shapes/` and reloads the project's shape catalog.
    func registerShapePack(_ a: [String: Any]) -> String {
        guard let root = m.repo?.root else { return fail("no repo loaded — a project shape pack lives in the repository") }
        let packName = (a["pack"] as? String ?? "web_fullstack").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let shapes = ShapeCatalog.shapePack(named: packName) else {
            let valid = ShapeCatalog.availableShapePacks.map(\.id).joined(separator: ", ")
            return fail("no shape pack “\(packName)” — available: \(valid)")
        }
        var written: [String] = []
        for s in shapes {
            do {
                let data = try ShapeCatalog.encode(s)
                try RepoPaths.write(data, to: "\(ShapeCatalog.projectFolder)/\(s.id).json", root: root)
                written.append("\(s.glyph2D) \(s.id)")
            } catch {
                return fail("couldn't write shape \(s.id): \(error.localizedDescription)")
            }
        }
        m.reloadShapeCatalog()
        m.reprojectBlueprint()
        return "registered shape pack “\(packName)” into \(ShapeCatalog.projectFolder)/: \(written.joined(separator: ", ")). Ready for add_blueprint_node."
    }

    /// `audit_blueprint_composition`: evaluates the live spatial composition against art & legibility rules — checking
    /// label coverage, screen-space shape occlusion, world XZ clearance, off-screen clipping, and forward wire crossings
    /// so an assistant building step by step can verify and refine composition at every stage.
    func auditBlueprintComposition() -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        guard let g = m.blueprint, (!g.nodes.isEmpty || !g.containers.isEmpty) else { return fail("nothing to audit — the blueprint has no parts yet") }
        let catalog = m.shapeCatalog
        let activePattern = g.project.pattern ?? .pipeline

        // Resolve visible parts (excluding children inside collapsed containers) & live container platforms.
        let collapsedContainers = Set(g.containers.filter(\.collapsed).map(\.id))
        let visibleNodes = g.nodes.filter { n in !(n.container.map { collapsedContainers.contains($0) } ?? false) }
        let composed = BlueprintLayout.compose(g, catalog: catalog, pattern: activePattern)
        let platforms = m.blueprintPlatformsForBuild

        var pos3D: [String: SIMD3<Float>] = [:]
        for n in visibleNodes {
            let slabID = BlueprintProjection.slabID(n.id)
            if let s = m.overlay.slabs.first(where: { $0.id == slabID }), let cx = s.centerX {
                let lift = m.overlay.plateOffsets[slabID]?.y ?? Float(catalog[n.shapeID]?.defaultElevation ?? 0)
                pos3D[n.id] = SIMD3<Float>(cx, lift, s.centerZ ?? 0)
            } else if let c = composed[n.id] {
                pos3D[n.id] = SIMD3<Float>(c.x, c.y, c.z)
            }
        }

        // 1. World XZ collisions (< minClearance for flat graphs; < 34 inside containers) & forward wire crossings.
        let minDist: Float = g.containers.isEmpty ? BlueprintLayout.minClearance : 34
        let ordered = visibleNodes.map(\.id).sorted()
        var worldCollisions: [[String: Any]] = []
        for i in 0..<ordered.count {
            for j in (i + 1)..<ordered.count {
                let a = ordered[i], b = ordered[j]
                guard let pa = pos3D[a], let pb = pos3D[b] else { continue }
                let d = hypot(pb.x - pa.x, pb.z - pa.z)
                if d < minDist - 0.5 {
                    worldCollisions.append(["a": a, "b": b, "distXZ": Double(round(d * 10) / 10)])
                }
            }
        }
        let pos2D = pos3D.mapValues { SIMD2<Float>($0.x, $0.z) }
        let crossings = BlueprintLayout.forwardWireCrossings(edges: g.edges, positions: pos2D)

        // 2. Live (or synthetic gallery hero) camera projection: off-screen check, shape occlusion & label coverage.
        let viewport: CGSize = {
            if let s = m.boardView?.bounds.size, s.width > 100, s.height > 100 { return s }
            return CGSize(width: 1100, height: 760)
        }()
        let cam: Camera = {
            if let live = m.boardCamera { return live }
            let c = Camera()
            var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
            for p in pos3D.values {
                lo = simd_min(lo, p - SIMD3<Float>(7, 0, 7))
                hi = simd_max(hi, p + SIMD3<Float>(7, 10, 7))
            }
            for p in platforms {
                lo = simd_min(lo, SIMD3<Float>(p.minX, p.y - 1, p.minZ))
                hi = simd_max(hi, SIMD3<Float>(p.maxX, p.y + (p.collapsed ? 10 : 2), p.maxZ))
            }
            let safe = CGRect(x: 28, y: 100, width: viewport.width - 56, height: max(160, viewport.height - 296))
            let pose = c.fitPose(boxMin: lo, boxMax: hi, inside: safe, viewport: viewport,
                                 azimuth: BlueprintLayout.heroDirection.azimuth,
                                 elevation: BlueprintLayout.heroDirection.elevation)
            c.target = pose.target; c.distance = pose.distance
            c.azimuth = BlueprintLayout.heroDirection.azimuth; c.elevation = BlueprintLayout.heroDirection.elevation
            return c
        }()
        let vp = cam.viewProjection(aspect: Float(viewport.width / viewport.height))
        func project(_ p: SIMD3<Float>) -> CGPoint? {
            let c = vp * SIMD4<Float>(p.x, p.y, p.z, 1)
            guard c.w > 0.01 else { return nil }
            return CGPoint(x: CGFloat(c.x / c.w * 0.5 + 0.5) * viewport.width,
                           y: CGFloat(0.5 - c.y / c.w * 0.5) * viewport.height)
        }
        let viewBounds = CGRect(origin: .zero, size: viewport).insetBy(dx: 8, dy: 8)
        var screenPts: [String: CGPoint] = [:]
        var offScreenParts: [String] = []
        for (id, p) in pos3D {
            if let pt = project(p + SIMD3<Float>(0, 3, 0)) {
                screenPts[id] = pt
                if !viewBounds.contains(pt) { offScreenParts.append(id) }
            } else {
                offScreenParts.append(id)
            }
        }
        offScreenParts.sort()
        var occludedPairs: [[String: Any]] = []
        for i in 0..<ordered.count {
            for j in (i + 1)..<ordered.count {
                let a = ordered[i], b = ordered[j]
                guard let pa = screenPts[a], let pb = screenPts[b] else { continue }
                let d = hypot(pb.x - pa.x, pb.y - pa.y)
                if d < 40 {
                    occludedPairs.append(["a": a, "b": b, "screenDistPt": Double(round(d * 10) / 10)])
                }
            }
        }

        // 3. Evaluate container header & component label legibility using BoardLabels.place.
        let containerAnchors = m.blueprintContainerLabelAnchors
        let islandAnchors: [BoardLabelAnchor] = visibleNodes.sorted { $0.id < $1.id }.compactMap { n in
            guard let p = pos3D[n.id] else { return nil }
            let role = catalog[n.shapeID]
            let glyph = role?.glyph2D ?? ""
            let title = glyph.isEmpty ? n.name : "\(glyph) \(n.name)"
            return BoardLabelAnchor(id: "island:\(BlueprintProjection.slabID(n.id))", text: title, kind: .island,
                                    point: SIMD3<Float>(p.x, p.y + 0.3, p.z), size: 14, weight: 1,
                                    rim: BlueprintProjection.partRadius, allowStagger: true)
        }
        let wireAnchors: [BoardLabelAnchor] = m.showBlueprintWireLabels ? g.edges.compactMap { e in
            guard let a = pos3D[e.from], let b = pos3D[e.to] else { return nil }
            let kind = catalog.kind(of: e, in: g)
            guard let top = FlowPaths.arc(from: a + SIMD3<Float>(0, 3, 0), to: b + SIMD3<Float>(0, 3, 0),
                                          elevated: kind == .feedback).max(by: { $0.y < $1.y }) else { return nil }
            return BoardLabelAnchor(id: "bpwire:\(e.id)", text: e.label.isEmpty ? "name wire…" : "→ \(e.label)",
                                    kind: .flow, point: top, size: 1, weight: 1, allowStagger: true)
        } : []
        let orderedAnchors = BoardLabelsOverlay.orderedAnchors(flow: wireAnchors, names: containerAnchors + islandAnchors, isCodeFlow: false)
        let placed = BoardLabelsOverlay.placed(orderedAnchors, plates: [], camera: cam, viewport: viewport)
        let placedIDs = Set(placed.map(\.anchor.id))
        let hiddenComponents = visibleNodes.map(\.id).sorted().filter { !placedIDs.contains("island:\(BlueprintProjection.slabID($0))") }
        let hiddenContainers = g.containers.map(\.id).sorted().filter { !placedIDs.contains(BlueprintProjection.containerKey($0)) }
        let visibleWires = wireAnchors.filter { placedIDs.contains($0.id) }.count

        var issues: [String] = []
        var suggestions: [String] = []
        if !offScreenParts.isEmpty {
            issues.append("\(offScreenParts.count) part(s) lie outside the screen viewport: \(offScreenParts.joined(separator: ", "))")
            suggestions.append("Run camera_reset or arrange_blueprint to bring the full architecture inside the viewport.")
        }
        if !hiddenContainers.isEmpty {
            issues.append("\(hiddenContainers.count) container header(s) culled: \(hiddenContainers.joined(separator: ", "))")
            suggestions.append("Run arrange_blueprint to give container headers room.")
        }
        if !hiddenComponents.isEmpty {
            issues.append("\(hiddenComponents.count) component label(s) culled: \(hiddenComponents.joined(separator: ", "))")
            suggestions.append("Run arrange_blueprint or spread overlapping parts with set_island.")
        }
        if !occludedPairs.isEmpty {
            issues.append("\(occludedPairs.count) pair(s) of shapes project within 40pt on screen (sightline occlusion)")
            suggestions.append("Run arrange_blueprint to separate colliding sightlines, or nudge the back shape with set_island.")
        }
        if !worldCollisions.isEmpty {
            issues.append("\(worldCollisions.count) pair(s) of parts stand closer than \(Int(minDist)) units in XZ")
            suggestions.append("Run arrange_blueprint to restore generous spacing.")
        }
        if crossings > 0 {
            issues.append("\(crossings) forward wire crossing(s) in XZ")
            suggestions.append("Reorder parts or assign explicit `lane` / `container` groups and run arrange_blueprint.")
        }
        let verdict = issues.isEmpty ? "clean" : "needs_attention"
        return json([
            "verdict": verdict,
            "layer": m.blueprintLayer.rawValue,
            "labelSwitches": [
                "highLevel": m.showBlueprintContainerLabels,
                "components": m.showBlueprintComponentLabels,
                "connections": m.showBlueprintWireLabels,
            ],
            "pattern": activePattern.rawValue,
            "patternName": activePattern.displayName,
            "availablePatterns": BlueprintPattern.allCases.map { ["id": $0.rawValue, "name": $0.displayName, "summary": $0.summary] },
            "containers": g.containers.count,
            "visibleContainerHeaders": g.containers.count - hiddenContainers.count,
            "parts": visibleNodes.count,
            "totalParts": g.nodes.count,
            "wires": g.edges.count,
            "wireLabelsMode": m.showBlueprintWireLabels ? "all" : "quiet_hover_only",
            "visibleComponentLabels": visibleNodes.count - hiddenComponents.count,
            "totalComponentLabels": visibleNodes.count,
            "hiddenComponents": hiddenComponents,
            "offScreenParts": offScreenParts,
            "visibleWireLabels": visibleWires,
            "totalWireLabels": wireAnchors.count,
            "occludedPairs": occludedPairs,
            "worldCollisions": worldCollisions,
            "forwardWireCrossings": crossings,
            "issues": issues,
            "suggestions": suggestions,
        ])
    }
}
