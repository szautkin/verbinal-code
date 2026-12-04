// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation
import QuartzCore

/// CodeFlow (CF-04): an assistant explains a feature in ONE call — a temporary view (slabs, colours, links) plus
/// numbered steps the person walks through at their own pace — instead of ~30 calls that rebuilt their saved layout
/// for good (QA, Part 3). Every id is checked BEFORE anything changes (all the unknown ones in one answer), so a
/// flow either starts whole or not at all.
extension AppActions {
    /// `present_code_flow`. `mode`: "ephemeral" (default — a temporary view; Exit restores) or "persist" (the lens's
    /// slabs and colours are real changes).
    func presentCodeFlow(_ args: [String: Any]) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        let modeName = args["mode"] as? String ?? "ephemeral"
        guard ["ephemeral", "persist"].contains(modeName) else { return fail("nothing changed — mode is “\(modeName)”: use ephemeral or persist") }
        // Every problem at once, before anything changes (A5): unknown keys, values no type can check.
        let body = Self.flowBody(args)
        let problems = CodeFlowSpec.problems(in: body)
        guard problems.isEmpty else { return fail("nothing changed — this flow has \(problems.count) problem\(problems.count == 1 ? "" : "s"): " + problems.joined(separator: "; ")) }
        let spec: CodeFlowSpec
        do { spec = try Self.codeFlowSpec(from: args) } catch { return fail("not a code flow: \(error.localizedDescription)") }
        guard !spec.steps.isEmpty else { return fail("a code flow needs at least one step") }
        // A view's slab on a folder with no files would be an empty island that looks like a working one (QA3-07).
        let folderTrouble = (spec.lens?.slabs ?? []).enumerated().compactMap { i, s in
            folderProblems(s.under?.values).map { "lens.slabs[\(i)] (“\(s.name)”): \($0)" }
        }
        guard folderTrouble.isEmpty else { return fail("nothing changed — " + folderTrouble.joined(separator: "; ")) }
        let lensSlabNames = Set((spec.lens?.slabs ?? []).map(\.name))
        let unknown = Self.unknownIDs(in: spec) { self.resolves($0, lensSlabs: lensSlabNames) }
        guard unknown.isEmpty else {
            return fail("nothing changed — these ids are not on the board: \(unknown.joined(separator: ", ")). Ids: file:<path>, fn:<id>, dir:<folder>, slab:<name>, base:<folder>")
        }
        let ephemeral = modeName != "persist"
        if m.lensActive { m.endLens(keep: false) }   // a new walk-through replaces the one on screen
        if ephemeral { m.beginLens(title: spec.title) }
        applyLens(spec.lens, ephemeral: ephemeral)
        // C8: the view's own changes, then every step's in turn once — a flow starts whole or not at all.
        func abandon(_ why: String) -> String {
            if ephemeral { m.endLens(keep: false) }
            return fail("nothing shown — " + why)
        }
        if let changes = spec.lens?.changes, !changes.isEmpty {
            let r = applyFlowChanges(changes)
            if ToolOutcome.isFailure(r) { return abandon("lens.changes: " + String(r.dropFirst(ToolOutcome.failureMark.count))) }
        }
        let base = m.authoredState
        if spec.steps.contains(where: { !($0.changes ?? []).isEmpty }) {
            for (i, step) in spec.steps.enumerated() where !(step.changes ?? []).isEmpty {
                let r = applyFlowChanges(step.changes!)
                if ToolOutcome.isFailure(r) {
                    m.restoreAuthored(base)
                    return abandon("step \(i + 1)'s changes: " + String(r.dropFirst(ToolOutcome.failureMark.count)))
                }
            }
            m.restoreAuthored(base)
        }
        var state = CodeFlowState(spec: spec, base: base)
        if let cam = m.boardCamera { state.direction = .init(azimuth: cam.azimuth, elevation: cam.elevation) }   // C1: the flow's own view
        m.codeFlow = state
        showCodeFlowStep(0)
        let where_ = ephemeral ? "in a temporary view (nothing saved; the person can Keep or Exit)" : "with the lens applied for real"
        return "showing “\(spec.title)” — step 1 of \(spec.steps.count), \(where_). Steps: code_flow_step; finish: end_code_flow."
    }

    /// `code_flow_step`: "next", "prev", or a 1-based number. `useCurrentView`: the step on screen keeps the camera's
    /// direction as its own first (the bar's "Use this view for this step"); with no `step` it stays.
    func codeFlowStep(_ to: Any?, useCurrentView: Bool = false) -> String {
        guard let flow = m.codeFlow else { return fail("no code flow is showing") }
        if useCurrentView {
            let r = useCurrentViewForStep()
            if ToolOutcome.isFailure(r) || to == nil { return r }
        }
        let target: Int
        switch to {
        case let s as String where s == "next": target = flow.index + 1
        case let s as String where s == "prev": target = flow.index - 1
        case let n as Int: target = n - 1
        case let n as Double: target = Int(n) - 1
        case let s as String: target = (Int(s) ?? 0) - 1
        default: target = flow.index + 1
        }
        guard flow.spec.steps.indices.contains(target) else { return fail("step \(target + 1) is not in 1…\(flow.spec.steps.count)") }
        showCodeFlowStep(target)
        var out = "step \(target + 1) of \(flow.spec.steps.count): \(flow.spec.steps[target].title)"
        if let d = stepDirection(flow.spec.steps[target]) {
            out += " — seen from azimuth \(Int((d.azimuth * 180 / .pi).rounded()))°, elevation \(Int((d.elevation * 180 / .pi).rounded()))°"
                + (flow.spec.steps[target].camera == nil ? " (the walk-through's own view)" : " (the step's camera)")
                + "; get_current_view says what it sees once it lands"
        }
        return out
    }

    /// `end_code_flow`: `keep` saves the temporary view as the person's; otherwise everything goes back.
    func endCodeFlow(keep: Bool) -> String {
        guard m.codeFlow != nil || m.lensActive else { return fail("no code flow is showing") }
        if m.lensActive { m.endLens(keep: keep) } else { m.codeFlow = nil }
        return keep ? "ended — the view is kept as the person's layout" : "ended — the board is back as it was"
    }

    /// `save_code_flow`: the walk-through on screen, into `.verbinal-code/flows/` — a file in the repository.
    func saveCodeFlow(slug: String?) -> String {
        guard let root = m.repo?.root else { return fail("no repo loaded") }
        guard let spec = m.codeFlow?.spec else { return fail("no code flow is showing — present_code_flow first") }
        // Without a slug this call is a NEW file, never over one: a flow saved under the same title is not replaced
        // behind the person's back — naming it (`slug`) makes it the overwrite it is.
        let target = CodeFlowStore.path(slug: CodeFlowStore.slug(slug ?? spec.title))
        if slug == nil, FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(target)) {
            return fail("\(target) exists — pass slug: \"\(CodeFlowStore.slug(spec.title))\" to replace it, or another slug to keep both")
        }
        do {
            let p = try CodeFlowStore.save(spec, slug: slug, root: root)
            return "saved “\(spec.title)” to \(p) — commit it and anyone can replay it (Flows tab, or play_code_flow)"
        } catch { return fail("could not save: \(error.localizedDescription)") }
    }

    /// `list_code_flows`: the walk-throughs saved in this repository.
    func listCodeFlows() -> String {
        guard let root = m.repo?.root else { return fail("no repo loaded") }
        return json(["flows": CodeFlowStore.list(root: root).map { e -> [String: Any] in
            var d: [String: Any] = ["slug": e.slug, "title": e.spec?.title ?? e.slug, "steps": e.spec?.steps.count ?? 0]
            if let p = e.problem { d["problem"] = p }   // listed, not hidden: a broken file says what is wrong with it
            return d
        }])
    }

    /// `play_code_flow`: a saved walk-through, shown in a temporary view — the same as presenting it.
    func playCodeFlow(_ slug: String) -> String {
        guard let root = m.repo?.root else { return fail("no repo loaded") }
        guard let entry = CodeFlowStore.list(root: root).first(where: { $0.slug == slug }) else { return fail("no saved flow “\(slug)” — list_code_flows") }
        guard let raw = entry.json else { return fail("“\(slug)” can't be played — \(entry.problem ?? "unreadable")") }
        return presentCodeFlow(raw)   // the file as written, so its own problems are named, not dropped by a re-encode
    }

    // MARK: - the parts

    static func codeFlowSpec(from args: [String: Any]) throws -> CodeFlowSpec {
        try JSONDecoder().decode(CodeFlowSpec.self, from: JSONSerialization.data(withJSONObject: flowBody(args)))
    }

    /// The flow itself: the call's arguments without the tool's own (`mode`, `why`).
    static func flowBody(_ args: [String: Any]) -> [String: Any] {
        var body = args
        body.removeValue(forKey: "mode"); body.removeValue(forKey: "why")
        return body
    }

    /// Every id the flow names that `resolves` rejects, in order, once each.
    static func unknownIDs(in spec: CodeFlowSpec, resolves: (String) -> Bool) -> [String] {
        var ids: [String] = []
        for s in spec.steps {
            ids += [s.focus].compactMap { $0 } + (s.highlight ?? [])
            ids += (s.flow ?? []).flatMap { [$0.from, $0.to] }
            if let o = s.openCode { ids.append("file:" + o.path) }
        }
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted && !resolves($0) }
    }

    /// Whether `id` names something on this repository's board (or a slab the flow's own lens will make).
    func resolves(_ id: String, lensSlabs: Set<String>) -> Bool {
        let files = m.repo?.files.map(\.path) ?? []
        if let p = NodeID.filePath(id) { return files.contains(p) }
        if let f = NodeID.functionID(id) { return m.functionsByFile.values.contains { $0.contains { $0.id == f } } }
        if let d = NodeID.dirPath(id) { return files.contains { $0.hasPrefix(d + "/") } }
        if id.hasPrefix("slab:") {
            let name = String(id.dropFirst(5))
            return lensSlabs.contains(name) || m.overlay.slabs.contains { $0.name == name || $0.id == id }
        }
        if id.hasPrefix("base:") { return m.basePartition.bases.contains { $0.id == id } }
        return files.contains(id)   // a bare path
    }

    private func applyLens(_ lens: CodeFlowSpec.Lens?, ephemeral: Bool) {
        guard let lens else { return }
        if let v = lens.viewMode { _ = setViewMode(v) }
        if lens.links == "flowOnly" { m.showLinks = false }
        if let glow = lens.gitGlow { m.gitGlow.enabled = glow }
        if let only = lens.slabsOnly { m.setSlabsOnly(only) }
        let saved = m.slabsOrdered.map(\.id)
        for s in lens.slabs ?? [] {
            _ = createSlab(s.name, nil, s.query, s.under?.values, nil, s.color, s.shape)
        }
        guard !(lens.slabs ?? []).isEmpty else { return }
        // QA2-02: slabs claim files top-down, and new ones were appended BELOW the person's — which then claimed every
        // file, leaving the walk-through's as empty plates. The flow's slabs go on top, in the flow's order…
        let made = m.slabsOrdered.map(\.id).filter { !saved.contains($0) }
        for (i, id) in (made + saved).enumerated() { m.setSlabOrder(id, i) }
        // …and in a temporary view the person's are set aside while it is up (Exit restores them; Keep puts them back
        // below). For real (`persist`) they stay on, under the new ones.
        if ephemeral {
            let on = saved.filter { id in m.overlay.slabs.first { $0.id == id }?.enabled == true }
            for id in on { m.setSlabEnabled(id, false) }
            m.lens?.setAside = on
        }
    }

    /// Shows step `i`: frames its focus, highlights its nodes, opens its code. The flow's hops are drawn by the board.
    func showCodeFlowStep(_ i: Int) {
        guard var flow = m.codeFlow, flow.spec.steps.indices.contains(i) else { return }
        flow.index = i
        m.codeFlow = flow
        let step = flow.spec.steps[i]
        // C8: a step's board is the view's start plus every step's changes up to it — so ◀ goes back exactly and a
        // saved flow replays the same.
        if let base = flow.base, flow.spec.steps.contains(where: { !($0.changes ?? []).isEmpty }) {
            m.restoreAuthored(base)
            for s in flow.spec.steps[...i] where !(s.changes ?? []).isEmpty {
                let r = applyFlowChanges(s.changes!)
                if ToolOutcome.isFailure(r) { m.flashInfo("This step's changes no longer apply: " + String(r.dropFirst(ToolOutcome.failureMark.count))); break }
            }
        }
        if flow.spec.lens?.spotlight != false {
            let files = spotlightFiles(step)
            m.codeFlow?.spotlight = files.isEmpty ? nil : files   // a step about nothing in particular fades nothing
        }
        // An island the step is about alone is the board's focus too (the others recede), as before.
        if (step.flow ?? []).isEmpty, (step.highlight ?? []).isEmpty, let f = step.focus, let key = islandKey(f) {
            m.activePlateModule = key
        }
        // The camera waits for the board this step shows (X-4): its changes, its focus, a view's slabs may all be
        // rebuilding it right now.
        m.codeFlow?.view = nil
        if m.boardIsCurrent { frameCodeFlowStep(step) } else { m.codeFlow?.frameWhenBuilt = true }
        // The code first: opening a file selects that one file (QA2-05a: done last, it replaced a two-node highlight)…
        if let code = step.openCode { _ = openFile(code.path, line: code.line) }
        // …then the step says what is lit. A step with no highlight clears the last one's, so its ribbons don't linger
        // (the opened file, if any, stays the subject).
        let lit = (step.highlight ?? []).compactMap { canonicalNode($0) }
        if !lit.isEmpty { m.selection = Set(lit) } else if step.openCode == nil { m.clearSelection() }
    }

    /// What a step is about, as files: its focus, highlights and hop ends — an island or a folder as all its files, a
    /// function as its file.
    func spotlightFiles(_ step: CodeFlowSpec.Step) -> Set<String> {
        let ids = [step.focus].compactMap { $0 } + (step.highlight ?? []) + (step.flow ?? []).flatMap { [$0.from, $0.to] }
        return Set(ids.flatMap { files(of: $0) })
    }

    /// The files an id names on this board.
    func files(of id: String) -> [String] {
        let all = m.repo?.files.map(\.path) ?? []
        if let p = NodeID.filePath(id) { return [p] }
        if let f = NodeID.functionID(id) {
            return m.functionsByFile.first { $0.value.contains { $0.id == f } }.map { [$0.key] } ?? []
        }
        if let d = NodeID.dirPath(id) { return all.filter { $0.hasPrefix(d + "/") } }
        if let key = islandKey(id) {
            return m.effectivePartition.keyByFile.compactMap { $0.value == key ? $0.key : nil }
        }
        return all.contains(id) ? [id] : []
    }

    /// file:/fn: and bare paths → the board's canonical ids (what selection holds); islands and folders → nil.
    private func canonicalNode(_ id: String) -> String? {
        if id.hasPrefix("file:") || id.hasPrefix("fn:") { return id }
        if id.hasPrefix("dir:") || id.hasPrefix("slab:") || id.hasPrefix("base:") { return nil }
        return NodeID.file(id)
    }

    /// The board key of an island named in a flow (`slab:<name or id>`, `base:<id or name>`) — through the same lookup
    /// every tool uses, so a step aims at the island on the board, never at a slab the view set aside (QA3-01).
    func islandKey(_ id: String) -> String? {
        guard id.hasPrefix("slab:") || id.hasPrefix("base:") else { return nil }
        if case .key(let k) = m.resolveIsland(id) { return k }
        return nil
    }

    /// Frames the step on screen (the viewport calls this once the board the step shows is built).
    func frameCurrentCodeFlowStep() {
        if let step = m.codeFlow?.step { frameCodeFlowStep(step) }
    }

    /// Where a step is seen from (C1): its own camera, else the direction the walk-through opened with — never just
    /// wherever the camera was left (QA3-05: step 1 after step 6 was seen from step 6's side).
    func stepDirection(_ step: CodeFlowSpec.Step) -> StepView.Direction? {
        if let c = step.camera { return c.direction }
        if let d = m.codeFlow?.direction { return d }
        return m.boardCamera.map { .init(azimuth: $0.azimuth, elevation: $0.elevation) }
    }

    /// Frames what the step is about — its focus, highlights and hops with their arcs and names — not its focus alone
    /// (QA2-04: a step framed tight on one island had its hop arcs and their names off screen), from the step's own
    /// direction (C1), so a step looks the same however it is reached.
    private func frameCodeFlowStep(_ step: CodeFlowSpec.Step) {
        let parts = [step.focus].compactMap { $0 } + (step.highlight ?? [])
        let hops = step.flow ?? []
        guard let proxy = m.boardRenderProxy, let cam = m.boardCamera, let dir = stepDirection(step) else {
            if let f = step.focus { frameCodeFlowNode(f) }
            return
        }
        func box(_ id: String) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
            if let f = NodeID.functionID(id), let b = proxy.boundingBox(ofIDs: [NodeID.function(f)]) { return b }   // a function: itself
            let files = files(of: id)
            let ids = Set(files.map(NodeID.file) + files.flatMap { (m.functionsByFile[$0] ?? []).map { NodeID.function($0.id) } })
            return proxy.boundingBox(ofIDs: ids)
        }
        let hopBoxes = hops.compactMap { h in box(h.from).flatMap { a in box(h.to).map { (from: a, to: $0) } } }
        guard let b = FlowPaths.stepBox(parts: parts.compactMap(box), hops: hopBoxes) else {
            if let f = step.focus { frameCodeFlowNode(f) }
            return
        }
        let vs = m.boardView?.bounds.size
        let aspect: Float = (vs.map { $0.height > 1 ? Float($0.width / $0.height) : 1.45 }) ?? 1.45
        // The fit from a direction (a camera like this one, turned there) — keeps the top HUD and the bar clear.
        func pose(_ d: StepView.Direction) -> (target: SIMD3<Float>, distance: Float) {
            cam.looking(azimuth: d.azimuth, elevation: d.elevation).elementFramePose(boxMin: b.min, boxMax: b.max, aspect: aspect)
        }
        // C2: nothing may stand between the camera and the step. From the step's direction, is its subject in sight?
        // If not, the nearest turn that sees it all (or most). A step's OWN camera is the author's to keep: it is
        // never turned, only reported on.
        var chosen = dir
        var report: StepView.Report?
        if let input = stepViewInputs(step) {
            let occ = StepView.relevant(input.occluders, above: input.samples)
            func see(_ d: StepView.Direction) -> StepView.Report {
                let p = pose(d), back = StepView.back(d)
                return StepView.visibility(input.samples, back: back, eye: cam.isOrthographic ? nil : p.target + back * p.distance, occluders: occ)
            }
            if step.camera != nil {
                report = see(dir)
            } else if let best = StepView.choose(StepView.candidates(around: dir), see: see) {
                chosen = best.direction; report = best.report
            }
        }
        m.codeFlow?.view = report.map { CodeFlowState.View(direction: chosen, report: $0, own: step.camera != nil) }
        let p = pose(chosen)
        cam.flyTo(target: p.target, distance: p.distance, azimuth: chosen.azimuth, elevation: chosen.elevation,
                  duration: 0.5, now: CACurrentMediaTime())
    }

    /// The bar's "Use this view for this step" (and `code_flow_step(use_current_view: true)`): the step on screen is
    /// seen from where the camera looks now — saved with the flow.
    @discardableResult
    func useCurrentViewForStep() -> String {
        guard let flow = m.codeFlow, flow.step != nil else { return fail("no code flow is showing") }
        guard let cam = m.boardCamera else { return fail("no board to look from") }
        let el = min(max(Double(cam.elevation) * 180 / .pi, CodeFlowSpec.StepCamera.elevations.lowerBound), CodeFlowSpec.StepCamera.elevations.upperBound)
        var az = (Double(cam.azimuth) * 180 / .pi).truncatingRemainder(dividingBy: 360)
        if az < 0 { az += 360 }
        let c = CodeFlowSpec.StepCamera(azimuth: (az * 10).rounded() / 10, elevation: (el * 10).rounded() / 10)
        m.codeFlow?.spec.steps[flow.index].camera = c
        return "step \(flow.index + 1) is now seen from azimuth \(c.azimuth)°, elevation \(c.elevation)° — save_code_flow keeps it"
    }

    private func frameCodeFlowNode(_ id: String) {
        if let key = islandKey(id) { m.focusPlate(key, fit: true); return }
        if let dir = NodeID.dirPath(id) {
            let ids = Set((m.repo?.files ?? []).map(\.path).filter { $0.hasPrefix(dir + "/") }.map(NodeID.file))
            if let box = m.boardRenderProxy?.boundingBox(ofIDs: ids), let cam = m.boardCamera {
                let pose = cam.fitPose(boxMin: box.min, boxMax: box.max, around: (box.min + box.max) * 0.5, aspect: 1.45, floor: 6)
                cam.flyTo(target: pose.target, distance: pose.distance, duration: 0.5, now: CACurrentMediaTime())
            }
            return
        }
        _ = cameraFrame(id)
    }

    /// A flow's changes, applied as one batch — the same path as `apply_changes`, with the same checks.
    func applyFlowChanges(_ changes: [CodeFlowSpec.Change]) -> String {
        let registry = Dictionary(VerbinalTools.all(model: m).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let steps: [[String: Any]] = changes.map { ["tool": $0.tool, "args": ($0.args ?? [:]).mapValues(\.any)] }
        return applyChanges(["steps": steps], registry: registry)
    }
}
