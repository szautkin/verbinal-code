// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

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
        g.nodes.append(node)
        m.applyBlueprint(g)
        let slab = BlueprintProjection.slabID(id)
        let at = m.overlay.slabs.first { $0.id == slab }
        let place = at.map { "at x \(Int($0.centerX ?? 0)), z \(Int($0.centerZ ?? 0)), height \(Int(role.defaultElevation))" } ?? ""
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
        let fromPort = a["fromPort"] as? String
        let edge = BlueprintEdge(id: a["id"] as? String, from: from, to: to, fromPort: fromPort, toPort: a["toPort"] as? String,
                                 label: a["label"] as? String ?? "", payloadType: a["payloadType"] as? String,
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
