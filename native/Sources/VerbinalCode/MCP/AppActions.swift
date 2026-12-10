import Foundation
import simd
import QuartzCore   // CACurrentMediaTime — the same clock Camera.advanceAnimations eases against
import ParserKit    // Language.detect — edit_lines comments/indents with the file's own language

/// Thin main-actor facade the MCP tools call — the single seam between the wire protocol and the app's
/// state (AppModel / Camera / Renderer / EditorDocument). Also the unit-test surface for the tools.
///
/// Injectable instance seam: hold the `AppModel` to act on (`AppActions(model: .shared)` in production)
/// instead of reaching the global singleton, so the tools can be unit-tested against any model. The only
/// pure helper kept `static` is `confinedURL` (no model needed; tested directly as a security boundary).
@MainActor
struct AppActions {
    let m: AppModel
    init(model: AppModel) { self.m = model }

    func json(_ obj: Any) -> String {
        guard JSONSerialization.isValidJSONObject(obj),
              let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "\(obj)" }
        return s
    }

    // MARK: query
    func describeApp() -> String {
        """
        Verbinal Code — a native macOS app. Its 3D repository view is called CodeWorld: a live map that \
        renders files, functions, and packages as shaped, colored 3D glyphs, where SHAPE = a function's \
        recovered architectural role and HUE = its module's paradigm; a right panel has Files, Code, \
        Legend, Selection, and History tabs. Each opened repo is a persistent MetaRepo "project".

        Start here: \(AgentSession.instructions) An allowed session ends after \(SessionApprovals.idleText(SessionApprovals.shared.idleMinutes)) without calls (the person's setting).

        Tool categories:
        • Projects — list_projects, get_current_project, open_project. One MetaRepo project per repo ever opened (persists notes / layout / overrides across reopen).
        • Query — describe_app, get_current_view, get_repo_summary, list_files, list_functions, read_file.
        • Structure — get_structure, get_node, find_nodes, get_dependencies, select_node. The canonical code graph (folders, files, functions, imported modules, channels) with stable NodeIDs: dir:/file:/fn:/pkg:/ch:.
        • Shape grammar — classify_node (a function's recovered construct + confidence), set_construct (pin its shape), list_paradigms (per-module paradigm), set_paradigm_hue (tint by paradigm).
        • Layout — set_plates (separate modules onto spatial plates — the ground/foundation per module), set_galaxy (Volatility Galaxy — plates float on a spiral at staggered heights), set_plate_shape (rect | circle | octagon), move_plate (nudge a plate in 3D: dx/dz on the ground, dy lifts it) / rotate_plate (tumble it on any axis — yaw/pitch/roll) / reset_plates, focus_plate (select a plate — it pops, others dim, camera centres on it), apply_onion_layout, scatter_group, move_group, reset_layout.
        • Bases — list_bases (the repo split into ISOLATED BASES — cohesive clusters — + the bundled links between them; hubs flagged), cluster_into_bases (tag each base as a group), set_bases (ARCHIPELAGO layout: render each base as an octagon island spread across the plane and joined by its dependency links), focus_base (pop an island + frame it + select its files), set_base_collapsed / collapse_all_bases (LOD: islands as bare slabs), set_dir_excluded / list_skipped (skip non-code dirs so they don't become islands).
        • Diagnostics — find_cycles (dependency cycles, file + function level), highlight_cycles (outline them on the map).
        • Notes — add_note, list_notes, update_note, delete_note. Persistent note-comments attached to code nodes (live in the project's MetaRepo; never edit source).
        • Camera — camera_orbit (degrees), camera_pan, camera_zoom (percent), camera_reset, camera_set_projection, camera_frame.
        • Navigation — select_function, select_file, clear_selection, open_file, set_view_mode, set_panel_tab, show_info, hide_info, load_repo, set_watch, set_people.
        • History — list_commits, get_commit, highlight_commit (outline a commit's changed files on the map), clear_commit_highlight, view_repo_at_commit (time-travel), return_to_live.
        • Capture — capture_scene (returns a PNG image of CodeWorld).
        • Legend/shape — promote_directory, set_category_style / clear_category_style, set_instance_override, clear_override, reset_legend.
        • Groups — create_group / create_group_from_selection, list_groups, select_group, add_to_group / remove_from_group, rename_group, delete_group. Saved logical groupings (explicit + rule-based) that never move files on disk.
        • Spray — set_spray, clear_spray (graffiti tags on file boxes).
        • Code edit — apply_edit, save_file, edit_lines, rename_symbol, move_function, extract_function. Changes: each takes a `why`; whether it applies at once or waits for the person (Pending) is their setting per kind (Settings ▸ AI Agent); anything that removes or resets always waits.

        Camera, scene, and layout changes apply on the next rendered frame.
        """
    }
    func currentView() -> String {
        var d: [String: Any] = [
            "repo": m.repo?.root ?? "",
            "viewMode": m.viewMode == .function ? "function" : "file",
            "tab": m.rightTab.rawValue,
            "selectedFile": m.selectedPath ?? "",
            "selectedFunction": m.selectedFunction?.name ?? "",
            "shapeEditMode": m.shapeEditMode,
            "watching": m.watchRunning,
            "people": m.showPeople
        ]
        if let c = m.boardCamera {
            let azDeg = Double(c.azimuth) * 180 / .pi
            let elDeg = Double(c.elevation) * 180 / .pi
            let dist = Double(c.distance)
            // `target` (the orbit centre) included so an agent can OBSERVE a glide/frame it requested —
            // without it camera_frame looked like a silent no-op (azimuth/distance don't change on a glide).
            d["camera"] = ["azimuthDeg": azDeg, "elevationDeg": elDeg, "distance": dist, "orthographic": c.isOrthographic,
                           "target": ["x": Double(c.target.x), "y": Double(c.target.y), "z": Double(c.target.z)]]
        }
        // What Center & Fit measures (QA): the board's free band between its chrome, each chrome frame, the shown box —
        // so where a fit lands can be explained, not guessed.
        if let room = m.boardRoom() {
            func r(_ x: CGRect) -> [Int] { [Int(x.minX), Int(x.minY), Int(x.width), Int(x.height)] }
            var fit: [String: Any] = ["board": [Int(room.size.width), Int(room.size.height)], "band": r(AppModel.framingRect(room)),
                                      "chrome": room.chrome.map(r)]
            if let v = m.boardView { fit["boardView"] = [Int(v.bounds.width), Int(v.bounds.height)] }
            if let f = m.boardFrame { fit["boardFrame"] = r(f) }
            if let b = m.shownBox() { fit["shownBox"] = [[b.min.x, b.min.y, b.min.z].map(Double.init), [b.max.x, b.max.y, b.max.z].map(Double.init)] }
            d["fit"] = fit
        }
        // The Code panel's header, agent-readable: what's open, dirty?, where's the caret, how many
        // diagnostics, is auto-save on — the same facts the human sees at a glance.
        var ed: [String: Any] = ["path": m.document.path ?? "", "dirty": m.document.isDirty,
                                 "diagnostics": m.document.diagnostics.count,
                                 "autosave": m.document.autosaveEnabled]
        if let c = m.document.caret { ed["caretLine"] = c.line; ed["caretCol"] = c.col }
        d["editor"] = ed
        // Layout + appearance state, so an agent can CAPTURE-AND-RESTORE faithfully (the QA harness's
        // cleanup used to hardcode `bases: off` and never restore the backdrop — a run left the flagship
        // archipelago disabled and the world in deep space on the host app).
        d["layout"] = ["bases": m.basesMode, "plates": m.platesEnabled, "galaxy": m.galaxyMode]
        d["render"] = m.renderDetail.rawValue   // the bottom-right cathedral (detailed) / house (optimized)
        d["renderDrawn"] = m.drawnRenderDetail.rawValue   // what is drawn now: a stage is always detailed
        d["focus"] = m.focusDescription          // the drill-down: World › island › district (empty: the world)
        if let f = m.boardRenderProxy?.frameStats() {   // the renderer's own account of its last frames
            d["frame"] = ["gpuMs": (f.gpuMs * 10).rounded() / 10, "worstGpuMs": (f.worstGpuMs * 10).rounded() / 10,
                          "drawn": f.drawn, "detailed": f.detailed, "resident": f.resident,
                          "renderScale": Double(f.renderScale), "effects": f.effects]
        }
        d["appearance"] = ["background": m.backgroundStyle.rawValue, "material": m.materialFinish.rawValue,
                           "lighting": m.lightMode.rawValue, "glow": Double(m.glowLevel)]
        // Which instance + build answered this. The liveness probe in a hang investigation calls
        // get_current_view, so the reached instance is always identifiable: a stale/wedged/duplicate
        // instance (the recurring "hang" cause) is now visible as a wrong build/buildStamp or a pid that
        // differs from the one the run started on. See MCPServerIdentity.
        d["server"] = MCPServerIdentity.dict()
        // A walk-through on screen: its step, and how much of what the step is about the camera sees (QA3-05).
        if let flow = codeFlowViewJSON() { d["codeFlow"] = flow }
        // E4: what the board's marks mean now — the key the person sees in the corner, line for line.
        let key = m.boardKeyEntries()
        if !key.isEmpty {
            d["key"] = key.map { e -> [String: Any] in
                var k: [String: Any] = ["mark": e.label, "means": e.means]
                if let t = e.tierWords { k["tier"] = t }   // QA4-03: where this height sits in the stack
                return k
            }
        }
        return json(d)
    }
    func listFiles(_ limit: Int) -> String { json(Array((m.repo?.files ?? []).prefix(max(0, limit)).map { $0.path })) }   // prefix() traps on a negative count
    func listFunctions(_ file: String?) -> String {
        if let file {
            noteReading("file:" + file)
            return json((m.functionsByFile[file] ?? []).map { ["id": $0.id, "name": $0.name, "start": $0.startLine, "end": $0.endLine] })
        }
        return json(m.functionsByFile.mapValues { $0.count })
    }
    func repoSummary() -> String {
        let islands = m.islandCallEdges.keys.sorted()
        var o: [String: Any] = ["files": m.repo?.files.count ?? 0,
                                "functions": m.functionsByFile.values.reduce(0) { $0 + $1.count },
                                "packages": Set(m.importsByFile.values.flatMap { $0.map { $0.module } }).count,
                                "callGraph": !m.callGraphOff ? "built" : (islands.isEmpty ? "off" : "islands"),
                                "callEdges": m.effectiveCallEdges.count]
        if m.callGraphOff {
            o["callGraphNote"] = m.callGraphOffNote
            o["islandsWithCalls"] = islands
        }
        return json(o)
    }
    /// Resolve `path` under `root` and CONFINE it to the repo — reject absolute paths, `..` traversal, and
    /// symlink escapes. MCP tools are driven by a prompt-injectable agent, so without this `read_file`
    /// is an arbitrary-read primitive (`.env`, `~/.ssh/id_*`, `/etc/passwd`) on an unsandboxed build.
    /// `static` (pure — needs no model, just root + path) and internal (not private) so the security
    /// boundary is unit-tested directly.
    static func confinedURL(root: String, path: String) -> URL? { RepoPaths.confined(root: root, path: path) }

    /// Read a loaded-repo file's source (optionally a 1-based inclusive line range). Bounded so a huge
    /// file can't flood the wire.
    func readFile(_ path: String, _ start: Int?, _ end: Int?) -> String {
        noteReading("file:" + path)
        guard let root = m.repo?.root else { return fail("no repo loaded") }
        guard let url = AppActions.confinedURL(root: root, path: path) else { return fail("path escapes the repository: \(path)") }
        // Stat the size BEFORE reading — `Data(contentsOf:)` would otherwise pull a multi-GB file fully
        // into RAM before the cap rejected it (an agent-triggerable OOM).
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max
        guard size < 400_000 else { return fail("could not read \(path) (larger than ~400 KB)") }
        guard let data = try? Data(contentsOf: url), let content = String(data: data, encoding: .utf8) else {
            return fail("could not read \(path) (missing or not UTF-8)")
        }
        if start == nil && end == nil { return content }
        let lines = content.components(separatedBy: "\n")
        let lo = max(1, start ?? 1), hi = min(lines.count, end ?? lines.count)
        guard lo <= hi else { return "" }
        return lines[(lo - 1)..<hi].joined(separator: "\n")
    }

    // MARK: structure graph (read-only — the canonical CodeGraph the agent navigates)
    private func nodeDict(_ n: GraphNode) -> [String: Any] {
        var d: [String: Any] = ["id": n.id, "kind": n.kind.rawValue, "name": n.name, "loc": n.loc]
        if let p = n.parent { d["parent"] = p }
        if let path = n.path { d["path"] = path }
        if let detail = n.detail { d["detail"] = detail }
        return d
    }

    /// A bounded, nested structure tree from `scope` (a NodeID) or the repo roots, to `depth` levels.
    /// Collapsed nodes report `childCount`; the whole result is capped so a huge repo can't flood the wire.
    func getStructure(_ scope: String?, _ depth: Int) -> String {
        let g = m.codeGraph
        let maxNodes = 800
        var emitted = 0, truncated = false
        func build(_ id: String, _ d: Int) -> [String: Any]? {
            guard emitted < maxNodes else { truncated = true; return nil }
            guard let n = g.node(id) else { return nil }
            emitted += 1
            var dict = nodeDict(n)
            let kids = g.children(of: id)
            if !kids.isEmpty { dict["childCount"] = kids.count }
            if d > 0 && !kids.isEmpty {
                var arr: [[String: Any]] = []
                for k in kids { if let c = build(k.id, d - 1) { arr.append(c) } }
                dict["children"] = arr
            }
            return dict
        }
        var roots: [GraphNode]
        if let scope {
            guard let n = g.node(scope) else { return json(["error": "no node \(scope)"]) }
            roots = [n]
        } else { roots = g.roots }
        let out = roots.compactMap { build($0.id, max(0, min(depth, 8))) }
        return json(["nodes": out, "truncated": truncated])
    }

    /// One node + its children (ids) and its in/out dependency edges (capped).
    func getNode(_ id: String) -> String {
        noteReading(id)
        let g = m.codeGraph
        guard let n = g.node(id) else { return json(["error": "no node \(id)"]) }
        var d = nodeDict(n)
        let kids = g.children(of: id)
        d["childCount"] = kids.count
        d["children"] = kids.prefix(60).map { $0.id }
        let outE = g.dependencies(of: id, direction: .out)
        let inE = g.dependencies(of: id, direction: .in)
        d["outCount"] = outE.count; d["inCount"] = inE.count
        d["dependsOn"] = outE.prefix(60).map { ["to": $0.to, "kind": $0.kind.rawValue, "weight": $0.weight] }
        d["dependedOnBy"] = inE.prefix(60).map { ["from": $0.from, "kind": $0.kind.rawValue, "weight": $0.weight] }
        return json(d)
    }

    /// Filtered node search. kind = folder|file|function|module|channel; query = substring on name/path;
    /// under = path prefix; imports = module name (files importing it). Returns up to `limit` + total.
    func findNodes(_ kind: String?, _ query: String?, _ under: String?, _ imports: String?, _ limit: Int) -> String {
        let g = m.codeGraph
        let k = kind.flatMap { NodeKind(rawValue: $0) }
        let (matches, total) = g.find(kind: k, query: query, under: under, importsModule: imports, limit: max(1, min(limit, 500)))
        return json(["total": total, "returned": matches.count, "nodes": matches.map { nodeDict($0) }])
    }

    /// Dependency edges (imports/calls/external — not structural `contains`) touching a node.
    func getDependencies(_ id: String, _ direction: String) -> String {
        noteReading(id)
        let g = m.codeGraph
        guard g.node(id) != nil else { return json(["error": "no node \(id)"]) }
        let dir = EdgeDirection(rawValue: direction) ?? .both
        let edges = g.dependencies(of: id, direction: dir)
        let rows: [[String: Any]] = edges.prefix(500).map { e in
            let neighbor = e.from == id ? e.to : e.from
            var row: [String: Any] = ["node": neighbor, "kind": e.kind.rawValue, "weight": e.weight,
                                      "direction": e.from == id ? "out" : "in"]
            if let nn = g.node(neighbor) { row["name"] = nn.name; if let p = nn.path { row["path"] = p } }
            return row
        }
        return json(["count": edges.count, "edges": rows])
    }

    /// Select any element by canonical NodeID — bridges the graph to the existing selection (so an agent
    /// can `find_nodes` → `select_node` in one vocabulary).
    func selectNode(_ id: String) -> String {
        if let fn = NodeID.functionID(id) { return selectFunction(fn) }
        if let p = NodeID.filePath(id) { return selectFile(p) }
        if id.hasPrefix("pkg:") || id.hasPrefix("ch:") { m.selectedFunction = nil; m.selectedPath = nil; m.selectedFocusID = id; m.selection = [id]; noteReading(id); return "focused \(id)" }
        if id.hasPrefix("dir:") { return "folders aren't directly selectable yet (\(id))" }
        return fail("unknown node id \(id)")
    }

    // MARK: camera (board free-runs → next frame applies the change)
    func orbitDegrees(_ az: Double, _ el: Double) -> String {
        m.boardCamera?.orbitRadians(daz: Float(az * .pi / 180), del: Float(el * .pi / 180)); return "ok"
    }
    func pan(_ dx: Double, _ dy: Double) -> String { m.boardCamera?.pan(dx: Float(dx), dy: Float(dy)); return "ok" }
    func zoom(_ d: Double) -> String { m.boardCamera?.zoom(Float(d)); return "ok" }
    /// `camera_reset`: Center & Fit — what is shown, framed clear of the board's controls, from its home angle (QA4-05).
    func resetCamera() -> String { m.fitWhatIsShown(); return "centered and fitted to what is shown" }
    /// "Show me X in the CodeWorld" as ONE gesture: select it (cyan rim + the Selection tab lists it +
    /// the Slabs panel scrolls to its island), fly the camera to frame it, and PULSE its glyph green.
    /// Accepts a repo-relative file path, a `file:`/`fn:` canonical id, or a raw function id.
    func revealNode(_ id: String) -> String {
        let canonical = (id.hasPrefix("file:") || id.hasPrefix("fn:")) ? id
                      : (id.contains("#") ? NodeID.function(id) : NodeID.file(id))
        // Frame FIRST — it validates the node actually has a glyph on the board right now (selectFile
        // doesn't), so a bad path returns a real error instead of a rim on nothing.
        let framed = cameraFrame(canonical)
        guard !framed.hasPrefix("no board element") else {
            return framed + " — is it hidden (skipped dir, or a function while in Files view)?"
        }
        _ = selectNode(canonical)
        m.boardRenderProxy?.flashNode(canonical)
        noteReading(canonical)
        return "revealing \(m.codeGraph.node(canonical)?.name ?? canonical) — camera flying to it, selected, glyph pulsing green"
    }

    /// Fly back to the pose before the last camera jump (focus/frame/minimap/home) — the B key's MCP form.
    func cameraBack() -> String {
        guard let cam = m.boardCamera else { return fail("no board camera") }
        return cam.goBack(now: CACurrentMediaTime()) ? "flying back to the previous camera spot" : fail("no earlier camera spot recorded")
    }
    /// Bulk file MARKS — the Selection tab's Mark menu as one call: spray and/or colour and/or shape over
    /// many files (or the current selection), one rebuild. Empty-string fields CLEAR that mark.
    func markFiles(_ files: [String], spray: String?, color: String?, shape: String?) -> String {
        let explicit = Set(files.map { NodeID.ensureFile($0) })
        let use = explicit.isEmpty ? m.selectionFileIDs() : explicit
        guard !use.isEmpty else { return fail("no files — pass `files`, or select some first") }
        var did: [String] = []
        if let spray {
            if spray.isEmpty { m.sprayFiles(use, colorIndex: nil); did.append("sprays cleared") }
            else if let idx = sprayIndex(named: spray) { m.sprayFiles(use, colorIndex: idx); did.append("sprayed \(spray)") }
            else { return fail("unknown spray colour “\(spray)” — use red|orange|yellow|green|cyan|pink|white|blue|purple|teal|brown|slate (or empty to clear)") }
        }
        if let color {
            if color.isEmpty { m.setFilesColor(use, nil); did.append("colours cleared") }
            else if let rgb = BoardLayout.parseHexColor(color) { m.setFilesColor(use, rgb); did.append("coloured \(color)") }
            else { return fail("bad color “\(color)” — pass #RRGGBB or empty to clear") }
        }
        if let shape {
            if shape.isEmpty { m.setFilesShape(use, nil); did.append("shapes reset to box") }
            else if let s = ShapeClass.allCases.first(where: { $0.label.lowercased() == shape.lowercased() }) {
                m.setFilesShape(use, s); did.append("shaped \(s.label)")
            } else { return fail("unknown shape “\(shape)” — one of: \(ShapeClass.allCases.map { $0.label }.joined(separator: "|")) (or empty to reset)") }
        }
        guard !did.isEmpty else { return fail("nothing to change — pass spray, color and/or shape") }
        return "\(use.count) file(s): " + did.joined(separator: ", ")
    }
    private func sprayIndex(named: String) -> Int? { sprayNames.firstIndex(of: named.lowercased()) }   // SSOT beside sprayRGB
    func reanalyze() -> String { m.reanalyze(); return "re-analyzing the repo from source (ignoring the cached snapshot)" }
    func setProjection(_ ortho: Bool? = nil, preset: String? = nil) -> String {
        if let raw = preset, !raw.isEmpty {
            guard let p = AppModel.CameraProjectionPreset.parse(raw) else {
                return fail("unknown projection preset “\(raw)” — use top, isometric, perspective, or front")
            }
            m.applyCameraProjection(p)
            return "camera projection set to \(p.displayName) (\(p.isOrthographic ? "orthographic" : "perspective"))"
        }
        let useOrtho = ortho ?? true
        m.setCameraOrthographic(useOrtho)
        return useOrtho ? "orthographic projection" : "perspective projection"
    }
    func cameraFrame(_ id: String) -> String {
        // Accept BOTH the legacy raw keys (file path / function id) the picker indexes AND the canonical
        // NodeIDs (`file:…` / `fn:…`) every read tool returns — find_nodes → camera_frame must chain.
        let raw = NodeID.filePath(id) ?? NodeID.functionID(id) ?? id   // strip file:/fn: to the legacy picker key, else raw
        guard let box = m.boardRenderProxy?.focusBox(forID: id) ?? m.boardRenderProxy?.focusBox(forID: raw)
        else { return fail("no board element with id \(id)") }
        let now = CACurrentMediaTime()
        // FIT the element, don't just center it: at the whole-repo load distance a "framed" file was a
        // handful of pixels — the agent's next capture showed nothing usable. Fitted at the current view angle
        // to Camera.elementFill of the view (QA-07: not the whole window); the frame stays an eased flight.
        if let cam = m.boardCamera {
            let vs = m.boardView?.bounds.size
            let aspect: Float = (vs.map { $0.height > 1 ? Float($0.width / $0.height) : 1.45 }) ?? 1.45
            let pose = cam.elementFramePose(boxMin: box.mn, boxMax: box.mx, aspect: aspect)
            cam.flyTo(target: pose.target, distance: pose.distance, duration: 0.5, now: now)
        }
        return "framed \(id) — flying to fit it in view"
    }

    // MARK: selection / navigation
    func selectFunction(_ id: String) -> String {
        // Accepts the canonical node id (`fn:<id>`, as find_nodes / get_node give it) as well as the bare id.
        let id = id.hasPrefix("fn:") ? String(id.dropFirst(3)) : id
        for fns in m.functionsByFile.values where !fns.isEmpty {
            if let f = fns.first(where: { $0.id == id }) {
                m.selectedFunction = f; m.selectedPath = f.filePath; m.selectedFocusID = f.id; m.rightTab = .code
                m.selection = ["fn:\(f.id)"]
                noteReading("fn:\(f.id)")
                return "selected \(f.name)"
            }
        }
        return fail("no function with id \(id)")
    }
    func selectFile(_ path: String) -> String { m.selectFile(path); noteReading("file:\(path)"); return "selected \(path)" }   // same fan-out as a Files-tree click
    func clearSelection() -> String { m.clearSelection(); return "cleared" }   // same method the Selection panel's Clear button uses
    /// Select many elements at once by canonical NodeID (multi-glow) — the agent's marquee.
    func selectNodes(_ ids: [String]) -> String { m.selection = Set(ids); return "selected \(ids.count) node(s)" }
    func openFile(_ path: String, line: Int? = nil, match: String? = nil) -> String {
        if let line {   // land like a search hit / definition jump — scroll + select once the buffer is in
            m.revealInCode(path: path, line: line, match: match)
            return "opened \(path) at line \(line)\(match.map { ", selecting “\($0)”" } ?? "")"
        }
        m.selectFile(path)   // the SAME fan-out select_file and the line branch get (board glow included)
        m.rightTab = .code
        return "opened \(path)"
    }
    func setViewMode(_ mode: String) -> String {
        if (mode == "function") != (m.viewMode == .function) { m.toggleViewMode() }
        return "viewMode=\(m.viewMode == .function ? "function" : "file")"
    }
    func setTab(_ tab: String) -> String {
        if let t = AppModel.RightTab(rawValue: tab) { m.rightTab = t; return "tab=\(tab)" }
        return fail("unknown tab \(tab)")
    }
    func showInfo(_ text: String) -> String { m.mcpInfo = text; return "shown" }
    func hideInfo() -> String { m.mcpInfo = nil; return "hidden" }
    /// Declutter: show/hide a link kind (imports|calls|external|base) or all of them (kind: "all").
    func setLinkVisibility(_ kind: String, _ visible: Bool) -> String {
        if kind == "all" { m.showLinks = visible; return "links \(visible ? "on" : "off")" }
        guard let k = LinkKind(rawValue: kind) else { return fail("unknown link kind \(kind) (imports|calls|external|base|all)") }
        m.setLinkKind(k, visible: visible)
        return "\(kind) links \(visible ? "shown" : "hidden")"
    }
    /// Show/hide a spatial tier (sky | surface | underground). Hidden tiers aren't drawn or selectable.
    func setTierVisibility(_ tier: String, _ visible: Bool) -> String {
        guard let t = Tier(rawValue: tier) else { return fail("unknown tier \(tier) (sky|surface|underground)") }
        m.setTierVisible(t, visible)
        return "\(tier) \(visible ? "shown" : "hidden")"
    }
    /// Toggle 3D angled view (on) vs top-down flat view (off).
    func set3D(_ on: Bool) -> String { m.setThreeD(on); return on ? "3D view" : "top-down view" }
    func setWatch(_ on: Bool) -> String {
        m.setWatchEnabled(on)
        return on ? "watching the repo for changes (running: \(m.watchRunning))" : "stopped watching the repo"
    }
    /// The bottom-right cathedral / house (Settings ▸ General ▸ Render).
    func setRenderDetail(_ raw: String) -> String {
        guard let d = RenderDetail.parse(raw) else { return fail("mode must be detailed or optimized (got “\(raw)”)") }
        return renderDetailOutcome(m.setRenderDetail(d))
    }
    /// The older switch: on = optimized, off = detailed.
    func setFolderMap(_ on: Bool) -> String { renderDetailOutcome(m.setRenderDetail(on ? .optimized : .detailed)) }
    /// Refused on a stage (the pair is fixed there): a failure the assistant reads as one, with the way out in it.
    private func renderDetailOutcome(_ note: String) -> String {
        m.renderDetailFixedByStage ? fail(note.replacingOccurrences(of: "Step out (Esc)", with: "step_out")) : note
    }
    func setPeople(_ on: Bool) -> String {
        m.setShowPeople(on)
        return on ? "little developers will visit changed files" : "little developers off"
    }
    func setPlates(_ on: Bool) -> String {
        m.setPlatesEnabled(on)
        return on ? "spatial plates on — files separated into per-module plates" : "plates off — single board"
    }
    func setGalaxy(_ on: Bool) -> String {
        m.setGalaxyMode(on)
        return on ? "volatility galaxy on — modules on concentric rings (pure/stable core inner, I/O edge outer)"
                  : "galaxy off"
    }
    func setBasesMode(_ on: Bool) -> String {
        m.setBasesMode(on)
        guard on else { return "bases / archipelago layout off — back to the single board" }
        return "bases / archipelago layout on — \(m.basePartition.bases.count) isolated octagon island(s) "
             + "(\(m.basePartition.links.count) inter-base link(s)); use cluster_into_bases to also tag them as groups"
    }
    func setNoiseDisplay(_ mode: String) -> String {
        guard let m2 = NoiseDisplay(rawValue: mode) else { return fail("unknown mode: \(mode) — use shrunk | real | hidden") }
        m.setNoiseDisplay(m2)
        let n = m.repo?.files.filter { FileSignal.isLowSignal(path: $0.path, loc: $0.loc) }.count ?? 0
        switch m2 {
        case .shrunk: return "low-signal files (\(n): lockfiles / generated / minified / large CSS·JSON·assets) shrunk on the board"
        case .real:   return "showing real LOC-based size for all files"
        case .hidden: return "hiding \(n) low-signal file\(n == 1 ? "" : "s") from the board"
        }
    }
    func setBackground(_ s: String) -> String {
        guard let style = BackgroundStyle(rawValue: s) else { return fail("unknown background: \(s) — use studio | light | dark | neutral") }
        m.setBackgroundStyle(style)
        return "background = \(style.rawValue) (\(style.label))"
    }
    func setMaterial(_ s: String) -> String {
        guard let finish = MaterialFinish(rawValue: s) else { return fail("unknown finish: \(s) — use matte | satin | glossy") }
        m.setMaterialFinish(finish)
        return "material finish = \(finish.rawValue)"
    }
    func setLighting(_ s: String) -> String {
        guard let mode = LightMode(rawValue: s) else { return fail("unknown lighting: \(s) — use headlight | studio | flat") }
        m.setLightMode(mode)
        return "lighting = \(mode.rawValue) (\(mode.label))"
    }
    func setLightParam(_ name: String, _ v: Double) -> String {
        let f = Float(v)
        switch name {
        case "key":      m.setKeyIntensity(f);  return "key brightness = \(f)"
        case "ambient":  m.setAmbientLevel(f);  return "ambient level = \(f)"
        case "glow":     m.setGlowLevel(f);     return "glow level = \(f) (0 = no bloom)"
        case "azimuth":  m.setKeyAzimuth(f);    return "studio key azimuth = \(f)°"
        case "elevation":m.setKeyElevation(f);  return "studio key elevation = \(f)°"
        case "label":    m.setLabelScale(f);    return "library label size = \(f)×"
        default: return fail("unknown light param: \(name) — use key | ambient | glow | azimuth | elevation | label")
        }
    }
    func setPlateShape(_ s: String, module: String? = nil, all: Bool = false) -> String {
        guard let shape = PlateShape(rawValue: s) else { return fail("unknown shape: \(s) — use rect | circle | octagon") }
        if all, module?.isEmpty != false {   // "All plates → this shape": set the default AND drop per-plate overrides
            m.setAllPlateShapes(shape)
            return "ALL plates → \(shape.rawValue) (per-plate overrides cleared)"
        }
        let mod = (module?.isEmpty == false) ? module : nil
        m.setPlateShape(shape, for: mod)   // module → just that plate; nil → the default for un-overridden plates
        if let mod { noteReading("dir:" + mod); return "plate '\(mod)' base shape = \(shape.rawValue)" }
        return "default plate base shape = \(shape.rawValue)"
    }
    /// Restore all scene-light values (key/ambient/glow/azimuth/elevation/label) to their defaults.
    func resetLights() -> String { m.resetLights(); return "lights reset to defaults" }
    // Board input MODES (the Move / Rotate / Edit toggle buttons): they change how a HUMAN board drag/click is
    // interpreted. Agents act directly (move_plate / rotate_plate / set_instance_override) so these don't gate
    // agent actions — exposed for completeness + to set up the board for a human.
    func setMoveMode(_ on: Bool) -> String { m.moveMode = on; return on ? "move mode on — board drag relocates the active plate/group" : "move mode off" }
    func setRotateMode(_ on: Bool) -> String { m.rotateMode = on; return on ? "rotate mode on — board drag spins the active plate" : "rotate mode off" }
    func setEditMode(_ on: Bool) -> String { m.shapeEditMode = on; return on ? "shape-edit mode on — a board click opens the picked shape's style editor" : "shape-edit mode off" }
    /// Remove ONE element from the current selection (the Selection panel's per-row ✕).
    func deselectNode(_ id: String) -> String { m.selection.remove(id); return "deselected \(id) (\(m.selection.count) remain)" }
    /// Toggle a category's COLOUR override on/off (the Legend 'Color' switch) without touching its shape/material.
    func setCategoryColor(_ cat: String, _ on: Bool) -> String {
        guard let category = PrimitiveCategory(rawValue: cat) else { return fail("unknown category \(cat) — use function | file | module | package") }
        m.setCategoryColorEnabled(category, on)
        return on ? "\(cat) shows its category colour" : "\(cat) colour off — inherits the default hue"
    }
    /// Nudge a plate (top-level module) in 3D, layered on the auto plate/galaxy layout. dy lifts it.
    func movePlate(_ module: String, _ dx: Double, _ dz: Double, _ dy: Double) -> String {
        guard !module.isEmpty else { return fail("module is required: an island id (slab:…, base:…) or, outside island mode, a top-level directory") }
        // Says where the island is now — or that nothing moved and why — never a move it didn't make (QA2-07).
        guard let at = m.movePlate(module, dx: Float(dx), dy: Float(dy), dz: Float(dz)) else {
            return fail("nothing moved — “\(module)” is no island on this board (\(m.basesMode ? "list_slabs / list_bases" : "list_files: a top-level directory"))")
        }
        noteReading("dir:" + module)
        let place = module.isSlabKey
            ? String(format: "now at x %.1f, y %.1f, z %.1f", at.x, at.y, at.z)
            : String(format: "now nudged x %.1f, y %.1f, z %.1f from its place", at.x, at.y, at.z)
        let hits = m.placedCollisions().filter { $0.a == module || $0.b == module }
        let warn = hits.isEmpty ? "" : " — overlaps: " + hits.map(m.collisionText).joined(separator: "; ")
            + " (allowed: placed islands stay where they are put)"
        return "moved \(m.islandDisplayName(module)) — \(place)\(warn)"
    }
    func resetPlates() -> String { m.resetPlateOffsets(); return "plate moves + spins cleared — back to the auto layout" }
    /// Tumble a plate by yaw / pitch / roll degrees (world axes: yaw about vertical, pitch about X, roll
    /// about Z), composed onto its current rotation and layered on the auto layout. Persisted; reset_plates
    /// clears. `degrees` alone = the classic vertical-axis spin.
    func rotatePlate(_ module: String, _ degrees: Double, pitch: Double = 0, roll: Double = 0) -> String {
        guard m.platesEnabled || m.galaxyMode else { return fail("no plate layout — turn on set_plates or set_galaxy first") }
        guard !module.isEmpty else { return fail("module is required (a top-level directory — see list_files)") }
        let d2r = Float.pi / 180
        let q = simd_quatf(angle: Float(roll) * d2r, axis: SIMD3<Float>(0, 0, 1))
              * simd_quatf(angle: Float(pitch) * d2r, axis: SIMD3<Float>(1, 0, 0))
              * simd_quatf(angle: Float(degrees) * d2r, axis: SIMD3<Float>(0, 1, 0))
        m.rotatePlate(module, byQuat: simd_normalize(q))
        noteReading("dir:" + module)
        let extra = (pitch != 0 || roll != 0) ? " (pitch \(pitch)°, roll \(roll)°)" : ""
        return "rotated plate '\(module)' by \(degrees)°\(extra)"
    }
    /// Select/focus a plate: it pops, the others dim, and the camera re-centres its orbit on it. Empty
    /// module deselects (restores all, recentres on the whole scene). Needs a plate/galaxy layout active.
    func focusPlate(_ module: String) -> String {
        guard m.platesEnabled || m.galaxyMode else { return fail("no plate layout — turn on set_plates or set_galaxy first") }
        if module.isEmpty { m.focusPlate(nil); return "plate selection cleared — all plates restored" }
        m.focusPlate(module)   // explicit focus → also re-centres the camera (a plain board click does not)
        noteReading("dir:" + module)
        return "focused plate '\(module)' — others dimmed, camera centred on it"
    }
    /// "An agent is reading X" → send a devnion to walk over and inspect that box (canonical NodeID).
    func noteReading(_ id: String) { m.boardRenderProxy?.walkerVisit(forID: id) }

    // MARK: notes — note-comments on code nodes (persisted in the project's MetaRepo, never touching source)

    func addNote(_ target: String, _ body: String, _ author: String?) -> String {
        let t = target.trimmingCharacters(in: .whitespaces)
        let b = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !b.isEmpty else { return fail("target (canonical NodeID) and body are required") }
        noteReading(t)   // an agent annotating a node is attention there → a devnion walks over to inspect
        return "added \(m.addNote(target: t, body: b, author: author ?? "agent").id) on \(t)"
    }
    func listNotes(_ target: String?) -> String {
        let items: [Note] = (target?.isEmpty == false) ? m.notes(for: target!) : m.notes.notes
        return json(items.map { ["id": $0.id, "target": $0.target, "body": $0.body, "author": $0.author] })
    }
    func updateNote(_ id: String, _ body: String) -> String {
        let b = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty else { return fail("body is required") }
        return m.updateNote(id, body: b) ? "updated \(id)" : fail("no such note: \(id)")
    }
    func deleteNote(_ id: String) -> String {
        m.deleteNote(id) ? "deleted \(id)" : fail("no such note: \(id)")
    }

    // MARK: diagnostics (analysis overlays)

    /// Dependency cycles in the open repo — call-graph SCCs at file + function level. JSON with each cyclic
    /// group (sorted, for determinism) + counts; empty lists for an acyclic repo.
    func findCycles() -> String {
        // Plain text, not `{"fileCycleCount": 0}`: past the gate there is no graph to be acyclic, and a zero
        // count is exactly what an agent would read as "this repo has no dependency cycles".
        // Past the gate, cycles exist only within the entered islands' own graphs — and the reply says so.
        guard !m.callGraphOff || !m.islandCallEdges.isEmpty else { return m.callGraphOffNote }
        let edges = m.effectiveCallEdges
        let fileCycles = CycleDetection.fileCycles(callEdges: edges)
            .map { $0.sorted() }.sorted { ($0.first ?? "") < ($1.first ?? "") }
        let fnCycles = CycleDetection.functionCycles(callEdges: edges)
            .map { $0.sorted() }.sorted { ($0.first ?? "") < ($1.first ?? "") }
        var scope: [String: Any] = [:]
        if m.callGraphOff {
            scope["scope"] = m.islandCallEdges.keys.sorted()
            scope["note"] = "within the entered islands only — the whole-repo call graph is off"
        }
        return json(scope.merging([
            "fileCycles": fileCycles,
            "functionCycles": fnCycles,
            "fileCycleCount": fileCycles.count,
            "functionCycleCount": fnCycles.count,
        ]) { scoped, _ in scoped })
    }

    /// Toggle the magenta dependency-cycle overlay on the 3D board.
    func setHighlightCycles(_ on: Bool) -> String {
        m.setHighlightCycles(on)
        if on && m.callGraphOff && m.islandCallEdges.isEmpty {
            return "cycle highlight on, but it can outline nothing — " + m.callGraphOffNote
        }
        let n = m.cycleFiles.count
        return on ? "highlighting \(n) file\(n == 1 ? "" : "s") in dependency cycles" : "cycle highlight off"
    }

    // MARK: shape grammar (construct classification)

    /// Recover a function's architectural role: its construct + confidence + the shape it maps to.
    func classifyNode(_ id: String) -> String {
        let raw = NodeID.functionID(id) ?? id
        let all = m.classifications   // cached per analysis (see AppModel.classifications) — not recomputed per call
        guard let c = all[raw] else { return json(["error": "no such function: \(id)"]) }
        return json(["node": NodeID.function(raw), "construct": c.construct.rawValue,
                     "shape": c.construct.shape.label, "confidence": c.confidence])
    }

    /// Pin a function to a construct, locking its shape (overrides the auto-classification). Reuses the
    /// legend's per-instance override, so it persists with the project like any other shape pin.
    func setConstruct(_ id: String, _ construct: String) -> String {
        let raw = NodeID.functionID(id) ?? id
        guard let c = Construct(rawValue: construct) else {
            return fail("unknown construct: \(construct) — try one of: \(Construct.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        var style = m.legend.instanceOverrides[raw] ?? PrimitiveStyle()
        style.shape = c.shape
        m.setInstanceOverride(raw, style)
        noteReading("fn:" + raw)
        return "pinned fn:\(raw) as \(c.rawValue) (\(c.shape.label))"
    }

    /// The detected paradigm of each top-level module (the grammar's hue channel).
    func listParadigms() -> String {
        let all = m.classifications   // cached per analysis (see AppModel.classifications) — not recomputed per call
        let para = ParadigmClassifier.classifyModules(functionsByFile: m.functionsByFile,
                                                      importsByFile: m.importsByFile, classifications: all)
        return json(para.sorted { $0.key < $1.key }.map { ["module": $0.key, "paradigm": $0.value.rawValue] })
    }

    /// Toggle the paradigm-hue tint (functions colored by their module's paradigm instead of kind).
    func setParadigmHue(_ on: Bool) -> String {
        m.setParadigmHue(on)
        return on ? "paradigm hue on — functions tinted by their module's paradigm" : "paradigm hue off — kind colors"
    }

    // MARK: projects (the per-repo MetaRepo)

    /// Every MetaRepo project (one per repo ever opened), most-recently-opened first.
    func listProjects() -> String {
        json(m.projectStore.projects.sorted { $0.lastOpenedAt > $1.lastOpenedAt }.map {
            ["id": $0.id, "name": $0.name, "repoRoot": $0.repoRoot, "current": $0.id == m.projectStore.current?.id]
        })
    }
    /// The current project (the open repo's MetaRepo).
    func currentProject() -> String {
        guard let p = m.projectStore.current else { return json(["open": false]) }
        return json(["open": true, "id": p.id, "name": p.name, "repoRoot": p.repoRoot])
    }
    /// Switch to a project by id (loads its repo).
    func openProject(_ id: String) -> String {
        guard let p = m.projectStore.projects.first(where: { $0.id == id }) else {
            return fail("no such project: \(id) (use list_projects for ids)")
        }
        if m.document.isDirty { _ = m.document.save() }   // switching repos must not silently orphan unsaved editor edits
        m.load(root: p.repoRoot, interactive: false)
        return "opening project \(p.name) — \(p.repoRoot)"
    }

    // MARK: history (commit timeline)
    private func commit(for sha: String) -> Commit? {
        m.commits.first { $0.sha == sha || $0.shortSHA == sha || $0.sha.hasPrefix(sha) }
    }
    func listCommits(_ limit: Int) -> String {
        json(GitTimeline.commits(root: m.repo?.root ?? "", limit: limit).map {
            ["sha": $0.shortSHA, "date": $0.date, "author": $0.author, "subject": $0.subject]
        })
    }
    func getCommit(_ sha: String) -> String {
        guard let root = m.repo?.root else { return fail("no repo open") }
        // Gate on a VALIDATED commit and pass its 40-hex sha (from git log) to affectedFiles — the raw
        // agent string went straight into `diff-tree … <sha>` as a positional arg (argument injection:
        // a `--output=`-style value could write/truncate a file).
        guard let c = commit(for: sha) else { return fail("unknown commit \(sha)") }
        return json(["sha": c.shortSHA, "subject": c.subject, "author": c.author,
                     "date": c.date, "affectedFiles": GitTimeline.affectedFiles(root: root, sha: c.sha)])
    }
    func highlightCommit(_ sha: String) -> String {
        guard let c = commit(for: sha) else { return fail("unknown commit \(sha)") }
        m.rightTab = .history; m.selectCommit(c)
        return "highlighting \(c.shortSHA): \(c.subject)"
    }
    func clearCommitHighlight() -> String { m.clearCommitSelection(); return "cleared commit highlight" }
    func viewRepoAt(_ sha: String) -> String {
        guard let c = commit(for: sha) else { return fail("unknown commit \(sha)") }
        m.viewRepoAtCommit(c)
        return "reconstructing the board at \(c.shortSHA)"
    }
    func returnToLive() -> String { m.returnToLive(); return "returned to the live working tree" }
    func loadRepo(_ path: String) -> String {
        let p = (path as NSString).expandingTildeInPath
        guard !p.isEmpty else { return fail("no path") }
        let root = RepoLoader.gitToplevel(of: p) ?? p
        if m.document.isDirty { _ = m.document.save() }   // don't drop unsaved editor edits when switching repos
        m.load(root: root, interactive: false)
        return "loading \(root)"
    }
    /// Fit the camera to the current selection (or ease home when empty) — the F key / toolbar scope button.
    func frameSelection() -> String { m.frameSelectionOrHome(); return m.selection.isEmpty ? "framed home" : "framed \(m.selection.count) selected element(s)" }
    /// Close the repository back to the empty state (File ▸ Close Repository), saving any dirty buffer first.
    func closeRepository() -> String { m.closeRepositoryForAgent() }
    /// Show/hide the right-hand inspector panel (the toolbar's inspector toggle).
    func setInspectorVisible(_ on: Bool) -> String { m.inspectorVisible = on; return "inspector \(on ? "shown" : "hidden")" }
    /// Islands-only-bundles declutter (View ▸ Overlays ▸ "Islands: Bundles Only"). NOTE: while ON in
    /// archipelago mode this force-hides individual call-arcs, overriding set_link_visibility(calls).
    func setBundlesOnly(_ on: Bool) -> String { m.setDeclutterBaseLinks(on); return "island links: \(on ? "bundles only" : "individual arcs shown")" }
    /// The editor's diagnostics for the currently-open file (the gutter squiggles / status badge).
    func listDiagnostics() -> String {
        json(m.document.diagnostics.map { ["line": $0.line, "severity": $0.severity == .error ? "error" : "warning", "message": $0.message] })
    }
    /// Scroll the editor to its first diagnostic — the status badge's "click to jump".
    func revealDiagnostic() -> String {
        guard !m.document.diagnostics.isEmpty else { return "no diagnostics in the open file" }
        m.document.revealFirstDiagnostic(); return "revealed the first diagnostic"
    }

    // MARK: definitions / callers / rename / structured line edits (the editor's brain, agent form)

    /// The ⌃⌘J data as a query (agents navigate explicitly with open_file {line} when they want to).
    func findDefinitions(_ name: String) -> String {
        let defs = m.definitions(named: name)
        guard !defs.isEmpty else { return "no definition of \(name) in the analyzed repo" }
        return json(["name": name,
                     "definitions": defs.map { ["path": $0.filePath, "line": $0.startLine,
                                                "endLine": $0.endLine, "id": $0.id] }])
    }

    /// The ⌃⌘K data as a query — the SAME call-graph walk the editor uses (AppModel.callers).
    func findCallersOf(_ name: String, from path: String?) -> String {
        guard let r = m.callers(of: name, from: path) else {
            return fail("no definition of \(name) in the analyzed repo — see find_definitions")
        }
        let gate = m.callersQueryScope(forFile: r.target.filePath)   // per island past the gate — see AppModel.findCallers
        if let refusal = gate.refusal { return refusal }
        guard !r.callers.isEmpty else { return "no callers of \(name)\(gate.scope.map { " within \($0)" } ?? "") in the call graph" }
        var o: [String: Any] = ["name": name, "target": ["path": r.target.filePath, "line": r.target.startLine],
                                "callers": r.callers.map { ["name": $0.name, "path": $0.filePath, "line": $0.startLine, "id": $0.id] }]
        if let scope = gate.scope { o["scope"] = scope }
        return json(o)
    }

    /// Close an opened folder (and any folder opened inside it) back into one island.
    func closeFolder(_ dirOrIsland: String) -> String {
        let dir = dirOrIsland.hasPrefix("base:") ? String(dirOrIsland.dropFirst("base:".count)) : dirOrIsland
        guard m.openedFolders.contains(dir) else {
            return "\(dir) is not an opened folder — opened: \(m.openedFolders.sorted().joined(separator: ", "))"
        }
        m.closeFolder(dir)
        return "closing \(dir) back into one island"
    }

    /// Tier 2, agent form: enter an island of a repo whose whole-repo call graph is off — expand it and build its
    /// own call graph (off the main actor; poll find_callers / get_repo_summary).
    func enterIsland(_ id: String) -> String {
        guard m.repo != nil else { return fail("no repo loaded") }
        guard m.callGraphOff else { return fail("the whole-repo call graph is built — every island already has call links") }
        guard m.onBoardIslandKeys.contains(id) else { return fail("no such island: \(id) — see list_bases") }
        if case .tooLarge = m.callScope(forIsland: id), let dir = m.openableFolder(ofIsland: id) {
            m.openFolder(dir)   // too large to enter → open it into its sub-folder islands
            return "\(m.islandName(id)) is past the \(m.callGraphFileLimit.formatted())-file call-graph limit — opening it into "
                + "islands of its sub-folders (off the main thread); list_bases then shows them, and enter_island one of those"
        }
        if m.autoAggregating { m.setBaseCollapsed(id, false) } else { m.enterIsland(id) }   // expanding enters it too
        if m.islandsBeingRead.contains(id) {   // a federation reads an island's files when it is entered
            return "reading \(m.islandName(id))'s files (off the main thread) — its functions, then its call links, follow; "
                + "list_islands(ids: [\"\(id)\"], detail: true) reports them"
        }
        switch m.callScope(forIsland: id) {
        case .island: return "\(m.islandName(id)): \(m.islandCallEdges[id]?.count ?? 0) call links (its own functions only)"
        case .building: return "building the call graph of \(m.islandName(id)) — find_callers answers within it once done"
        case .tooLarge(_, let files):
            return "\(m.islandName(id)) is itself past the \(m.callGraphFileLimit.formatted())-file call-graph limit (\(files.formatted()) files) — no call links"
        case .notEntered, .wholeRepo: return "\(m.islandName(id)): nothing to build (no functions found in it yet)"
        }
    }

    /// ⇧F6, agent form (edit-gated). apply=false PREVIEWS — the plan comes back as JSON and the app
    /// shows the same Search-tab preview a human sees (either side may then apply). With path+line,
    /// a Python local/param renames scope-safely inside its function only (bindings slice #1).
    func renameSymbol(_ name: String, to: String, apply: Bool,
                      path: String? = nil, line: Int? = nil) -> String {
        let context: (path: String, line: Int)? = {
            guard let path, let line else { return nil }
            return (path, line)
        }()
        // Half a context is silently no context — warn instead of quietly widening the rename.
        let contextWarning = (path == nil) != (line == nil)
            ? "note: scope-safe context needs BOTH path and line — the half you sent was ignored. " : ""
        // dryRun is the inverse of apply: an agent's preview must NEVER write — not even the
        // scope-safe or same-file fast paths a ⇧F6 user gets applied immediately.
        let result = m.renameSymbol(name, to: to, force: apply, context: context, dryRun: !apply)
        if ToolOutcome.isFailure(ToolOutcome.classify(result)) { return fail(contextWarning + result) }
        let note = contextWarning + result
        if !apply, let plan = m.pendingRename {
            return json(["status": "preview", "note": note, "total": plan.totalOccurrences,
                         "files": plan.files.map { ["path": $0.path, "occurrences": $0.occurrences.count] },
                         "next": "rename_symbol again with apply=true, or Apply in the app's Search tab"])
        }
        return note
    }

    /// The Edit menu's structured line operations (edit-gated) — the SAME IndentEngine the keys use,
    /// on the open buffer when `path` is the open file (dirty-safe), else on disk.
    func editLines(_ path: String, _ op: String, _ start: Int, _ endIn: Int?) -> String {
        guard m.repo?.root != nil else { return fail("no repo loaded") }
        guard start >= 1 else { return fail("start must be ≥ 1") }
        let end = endIn ?? start
        guard end >= start else { return fail("start/end must be 1-based with end ≥ start") }
        guard let text = m.refactorText(of: path) else { return fail("cannot read \(path)") }
        // rangeOfLines clamps past-EOF (right for Go-to-Line, WRONG for a mutation): refuse instead
        // of silently hitting the last line with a destructive op.
        let lineCount = IndentEngine.lineCol(text: text, caret: (text as NSString).length).line
        guard start <= lineCount else { return fail("start \(start) is past the end of the file (\(lineCount) line(s))") }
        let isOpen = m.document.path == path && !m.document.isPlaceholder
        guard let sel = IndentEngine.rangeOfLines(start...min(end, lineCount), in: text) else { return fail("the file is empty") }
        let lang = Language.detect(path: path)
        let edit: IndentEngine.Edit?
        switch op {
        case "toggle_comment": edit = IndentEngine.toggleComment(text: text, selection: sel, language: lang)
        case "indent":         edit = IndentEngine.shift(text: text, selection: sel, outdent: false)
        case "outdent":        edit = IndentEngine.shift(text: text, selection: sel, outdent: true)
        case "move_up":        edit = IndentEngine.moveLines(text: text, selection: sel, up: true)
        case "move_down":      edit = IndentEngine.moveLines(text: text, selection: sel, up: false)
        case "duplicate":      edit = IndentEngine.duplicateLines(text: text, selection: sel)
        case "delete":         edit = IndentEngine.deleteLines(text: text, selection: sel)
        default: return fail("unknown op \(op) — toggle_comment | indent | outdent | move_up | move_down | duplicate | delete")
        }
        guard let e = edit else {
            return fail("nothing to do — \(op) isn't applicable there (no line comments for this language, or at the buffer edge)")
        }
        let ns = NSMutableString(string: text)
        ns.replaceCharacters(in: e.range, with: e.replacement)
        let newText = ns as String
        guard m.refactorWrite(path, newText) else { return fail("write failed: \(path)") }
        return "applied \(op) to lines \(start)–\(end) of \(path)\(isOpen ? " (open buffer)" : "")"
    }

    /// Move a function's block to another file (edit-gated). apply=false previews by running the
    /// REAL plan through the model's own guard seam — a move that would fail says so now, not on apply.
    func moveFunction(_ name: String, from: String?, to: String, afterLine: Int?, apply: Bool) -> String {
        guard !name.isEmpty else { return fail("missing function name — pass `function` (or its alias `name`)") }
        guard !apply else { return ToolOutcome.classify(m.moveFunction(named: name, from: from, to: to, afterLine: afterLine)) }
        switch m.moveFunctionPlan(named: name, from: from, to: to, afterLine: afterLine) {
        case .failure(let why): return fail("move would fail: \(why.message)")
        case .success(let (fn, plan)):
            return json(["status": "preview",
                         "function": plan.functionName, "sourcePath": fn.filePath,
                         "startLine": fn.startLine, "endLine": fn.endLine,
                         "targetPath": plan.targetPath, "targetInsertLine": plan.targetInsertLine,
                         "note": "textual move — imports/references are yours to reconcile; the analyzer re-runs after",
                         "next": "call again with apply=true"])
        }
    }

    /// ⌥⌘M, agent form (edit-gated): extract lines into a new function; the preview rides the SAME
    /// model guard seam as apply, so the two can never disagree.
    func extractFunction(_ path: String, _ start: Int, _ end: Int, name: String, apply: Bool) -> String {
        guard !name.isEmpty else { return fail("missing new-function name — pass `name` (or its alias `new_name`)") }
        guard start >= 1, end >= start else { return fail("start/end must be 1-based with end ≥ start") }
        if apply { return ToolOutcome.classify(m.extractFunction(path: path, lines: start...end, newName: name)) }
        switch m.extractFunctionPlan(path: path, lines: start...end, newName: name) {
        case .failure(let why): return fail("extract would fail: \(why.message)")
        case .success(let (fn, plan)):
            return json(["status": "preview", "enclosingFunction": fn.name, "newFunction": plan.newName,
                         "params": plan.params, "returns": plan.returns,
                         "newDefLine": plan.newDefLine, "next": "call again with apply=true"])
        }
    }

    /// The File ▸ Auto-Save toggle, agent form.
    func setAutosave(_ on: Bool) -> String {
        m.autosaveCodeEdits = on
        return "auto-save code edits \(on ? "ON — idle raw writes" : "OFF — ⌘S/save_file only")"
    }

    // MARK: project-wide text search

    /// Literal text search across the open repo — the agent's grep with the app's own caps (2 MB /
    /// binary skip / one hit per line). Synchronous; `limit` is clamped small enough to stay snappy
    /// even on a large repo.
    func searchText(_ query: String, caseSensitive: Bool, limit: Int?) -> String {
        guard let repo = m.repo else { return fail("no repo open") }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return fail("query too short — pass at least 2 characters") }
        let cap = max(1, min(limit ?? 100, 500))
        let result = ProjectSearch.run(root: repo.root, paths: repo.files.map(\.path),
                                       query: q, caseSensitive: caseSensitive, maxHits: cap,
                                       maxScanBytes: 16_000_000)   // bound the main-actor scan so a no-match query can't stall the bridge
        return json([
            "query": q,
            "totalHits": result.totalHits,
            "truncated": result.truncated,
            "files": result.files.map { f in
                ["path": f.path,
                 "hits": f.hits.map { ["line": $0.line, "column": $0.column, "text": $0.lineText] }]
            },
        ])
    }

    // MARK: capture (rich result: a PNG image block + a text note)
    func captureScene(_ width: Int?, _ height: Int?, _ path: String?) -> (content: [[String: Any]], isError: Bool) {
        // Omitted dimensions FOLLOW THE LIVE VIEWPORT's aspect: the home/fit framing is computed for the
        // window the user actually has, so a fixed 1600×1100 default showed a different (wider/narrower)
        // frustum than the app — an agent judging composition from captures was judging a view no user
        // sees. Width defaults to 1600; a single given dimension pins that side and derives the other.
        let vs = m.boardView?.bounds.size
        let viewAspect: Double = (vs.map { $0.height > 1 ? Double($0.width / $0.height) : 1600.0 / 1100.0 }) ?? (1600.0 / 1100.0)
        var width = width ?? 0, height = height ?? 0
        if width <= 0 && height <= 0 { width = 1600 }
        if width <= 0 { width = Int((Double(height) * viewAspect).rounded()) }
        if height <= 0 { height = Int((Double(width) / viewAspect).rounded()) }
        // Clamp to the documented 16–4096 bound BEFORE rendering — not just in the note. Rendering at the raw
        // size let a negative dimension reach Metal and an oversized one (e.g. 9000×9000) produce a PNG larger
        // than the transport's frame limit, which drops the frame mid-stream and kills the agent's connection.
        let w = max(16, min(width, 4096)), h = max(16, min(height, 4096))
        guard let png = m.boardRenderProxy?.snapshotPNG(width: w, height: h) else {
            return ([["type": "text", "text": "No board to capture — open a repository first."]], true)
        }
        // Even a clamped capture of a dense board can exceed the inline-frame budget (base64 inflates ~4/3).
        // An over-budget frame is dropped mid-stream and severs the connection, so we DON'T return it inline;
        // we still honor a `path` save (disk has no such limit) and explain why the image was omitted.
        let base64Count = ((png.count + 2) / 3) * 4
        let tooLargeInline = base64Count + 4_096 > FrameCodec.maxFrameBytes
        var note = "Captured the board at \(w)×\(h) px (\(png.count) bytes)."
        if let path, !path.isEmpty {
            // Saving to disk is a WRITE driven by a prompt-injectable agent, so confine it to the open
            // repo (the same boundary as apply_edit) — otherwise capture_scene is an arbitrary-write
            // primitive (e.g. clobbering ~/.zshrc). The PNG is still returned inline regardless.
            // capture_scene is a READ tool (an imageTool — no session permission beyond the session itself), so a
            // read-only agent could reach this write. Requiring a .png target means it can only ever create/
            // overwrite image files — it can't clobber source or dotfiles with PNG bytes (defense in depth
            // over the repo-confinement, which alone still allowed overwriting any file INSIDE the repo).
            if let root = m.repo?.root, path.lowercased().hasSuffix(".png"),
               AppActions.confinedURL(root: root, path: path) != nil {
                do { let url = try RepoPaths.write(png, to: path, root: root); note += " Saved to \(url.path)." }
                catch { note += " Could not save to \(path): \(error.localizedDescription)." }
            } else {
                note += " (Not saved: the path must be a .png file inside the open repository.)"
            }
        }
        if tooLargeInline {
            note += " Too large to return inline (limit ~\(FrameCodec.maxFrameBytes / (1024*1024)) MB) — "
                  + (path?.isEmpty == false ? "see the saved file." : "request a smaller width/height, or pass `path` to save to disk.")
            return ([["type": "text", "text": note]], path?.isEmpty != false)   // error only if it was delivered no way
        }
        let image: [String: Any] = ["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"]
        return ([image, ["type": "text", "text": note]], false)
    }

    // MARK: legend / shape

    /// A bundle of the (all-optional) material fields the style tools accept — one struct so callers
    /// NAME the three consecutive `Double?`s (roughness/metalness/height) instead of passing them
    /// positionally, where a reorder would silently swap them. An omitted field leaves that attribute.
    struct StylePatch {
        var shape: String? = nil
        var colorHex: String? = nil
        var rough: Double? = nil
        var metal: Double? = nil
        var height: Double? = nil
    }

    func promoteDir(_ dir: String, _ on: Bool) -> String { m.setDirectoryPromoted(dir, on); return "ok" }
    func setCategoryStyle(_ cat: String, _ patch: StylePatch) -> String {
        guard let category = PrimitiveCategory(rawValue: cat) else { return fail("unknown category \(cat)") }
        var s = m.legend.categories[category] ?? PrimitiveStyle()
        applyStyle(&s, patch)
        m.setCategoryStyle(category, s)
        return "ok"
    }
    /// Drop a category's style override so it inherits the built-in look again (the per-category "disable" the
    /// Legend panel offers; reset_legend clears EVERY category at once).
    func clearCategoryStyle(_ cat: String) -> String {
        guard let category = PrimitiveCategory(rawValue: cat) else { return fail("unknown category \(cat) — use function | file | module | package") }
        m.clearCategoryStyle(category)
        return "cleared \(cat) category style — inherits the default"
    }
    func setInstanceOverride(_ id: String, _ patch: StylePatch) -> String {
        guard !id.isEmpty else { return "no id" }
        var s = m.legend.instanceOverrides[id] ?? PrimitiveStyle()
        applyStyle(&s, patch)
        m.setInstanceOverride(id, s)
        return "ok"
    }
    func clearOverride(_ id: String) -> String { m.clearInstanceOverride(id); return "ok" }
    func resetLegend() -> String { m.resetLegend(); return "ok" }
    /// Restyle a function TYPE — a kind (pure/impure/…) or a construct role (handler/reducer/…). `factory`
    /// and `component` are both; an optional `kind:` / `construct:` prefix disambiguates.
    func setFunctionTypeStyle(_ type: String, _ patch: StylePatch) -> String {
        let parts = type.split(separator: ":", maxSplits: 1).map(String.init)
        let scope = parts.count == 2 ? parts[0].lowercased() : ""
        let name = parts.count == 2 ? parts[1] : (parts.first ?? "")
        if scope != "construct", let kind = FunctionKind(rawValue: name) {
            var s = m.legend.functionKindStyles[kind] ?? PrimitiveStyle()
            applyStyle(&s, patch)
            m.setFunctionKindStyle(kind, s)
            return "ok — styled function kind '\(name)'"
        }
        if scope != "kind", let con = Construct(rawValue: name), con != .plain {
            var s = m.legend.constructStyles[con] ?? PrimitiveStyle()
            applyStyle(&s, patch)
            m.setConstructStyle(con, s)
            return "ok — styled construct role '\(name)'"
        }
        let kinds = FunctionKind.allCases.map { $0.rawValue }.joined(separator: "|")
        let cons = Construct.allCases.filter { $0 != .plain }.map { $0.rawValue }.joined(separator: "|")
        return fail("unknown function type '\(type)'. kinds: \(kinds); constructs: \(cons). Prefix kind:/construct: to disambiguate factory & component.")
    }

    // MARK: groups (the editable overlay — explicit + rule-based; never touches the filesystem)
    func createGroup(_ name: String, _ members: [String], _ kind: String?, _ query: String?, _ under: [String]?, _ imports: String?, _ color: String?) -> String {
        if let p = folderProblems(under) { return fail("nothing made — " + p) }
        return "created \(m.createGroup(name: name.isEmpty ? "Group" : name, members: Set(members), rule: ruleFrom(kind, query, under, imports), colorHex: color))"
    }
    func createGroupFromSelection(_ name: String, _ color: String?) -> String {
        guard !m.selection.isEmpty else { return fail("selection is empty — nothing to group") }
        return "created \(m.createGroupFromSelection(name: name.isEmpty ? "Group" : name, colorHex: color))"
    }
    func deleteGroup(_ id: String) -> String { m.deleteGroup(id); return "deleted \(id)" }
    func renameGroup(_ id: String, _ name: String) -> String { m.renameGroup(id, name); return "ok" }
    func addToGroup(_ id: String, _ ids: [String]) -> String { m.addToGroup(id, Set(ids)); return "ok" }
    func removeFromGroup(_ id: String, _ ids: [String]) -> String { m.removeFromGroup(id, Set(ids)); return "ok" }
    func listGroups() -> String {
        json(m.overlay.groups.map { g -> [String: Any] in
            var d: [String: Any] = ["id": g.id, "name": g.name, "explicitMembers": g.members.count,
                                    "effectiveMembers": m.groupMembers(g.id).count, "collapsed": g.collapsed]
            if let c = g.colorHex { d["color"] = c }
            if let r = g.rule, !r.isEmpty { d["rule"] = ruleDict(r) }
            return d
        })
    }
    func selectGroup(_ id: String) -> String {
        let members = m.groupMembers(id)
        guard !members.isEmpty else { return fail("group \(id) has no resolvable members") }
        m.selection = members
        return "selected \(members.count) member(s) of \(id)"
    }
    /// Rearrange a group on the board (absolute XZ offset, world units) — relocates its files WITHOUT
    /// moving them on disk. (0,0) = home.
    func moveGroup(_ id: String, _ dx: Double, _ dz: Double) -> String {
        m.setGroupOffset(id, dx: Float(dx), dz: Float(dz))
        return "moved \(id) → offset (\(dx), \(dz))"
    }

    // MARK: user slabs — place files on their own island by filter rule and/or by hand
    /// Create a slab: matching files (by rule and/or hand-assigned) move onto its own octagon island,
    /// overriding the auto-base clustering for those files. Auto-enables the archipelago layout.
    func createSlab(_ name: String, _ kind: String?, _ query: String?, _ under: [String]?, _ imports: String?, _ color: String?, _ shape: String?) -> String {
        // Checked first (crash early): a bad shape or colour used to be dropped and the slab made anyway.
        if let shape, PlateShape(rawValue: shape) == nil {
            return fail("nothing made — shape is “\(shape)”: use \(PlateShape.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        if let color, !color.isEmpty, !CodeFlowSpec.isHex(color) { return fail("nothing made — color is “\(color)”: use #RRGGBB") }
        if let p = folderProblems(under) { return fail("nothing made — " + p) }
        let id = m.createSlab(name: name.isEmpty ? "Slab" : name, rule: ruleFrom(kind, query, under, imports), colorHex: color)
        if let shape, let ps = PlateShape(rawValue: shape) { m.setPlateShape(ps, for: id) }
        let n = m.effectivePartition.slabFileCount[id] ?? 0
        return "created slab \(id) — claims \(n) file(s); archipelago layout on. Use move_plate/set_plate_shape with this id to position/reshape it."
    }
    func listSlabs() -> String {
        let counts = m.basesMode ? m.effectivePartition.slabFileCount : [:]
        return json(m.slabsOrdered.map { s -> [String: Any] in
            var d: [String: Any] = ["id": s.id, "name": s.name, "order": s.order, "enabled": s.enabled,
                                    "files": counts[s.id] ?? 0, "manualMembers": s.members.count]
            if let c = s.colorHex { d["color"] = c }
            if let r = s.rule, !r.isEmpty { d["rule"] = ruleDict(r) }
            return d
        })
    }
    func updateSlab(_ id: String, _ name: String?, _ kind: String?, _ query: String?, _ under: [String]?, _ imports: String?, _ color: String?) -> String {
        guard m.overlay.slabs.contains(where: { $0.id == id }) else { return fail("unknown slab \(id) — see list_slabs") }
        if let p = folderProblems(under) { return fail("nothing changed — " + p) }
        if let name, !name.isEmpty { m.renameSlab(id, name) }
        if kind != nil || query != nil || under != nil || imports != nil { m.setSlabRule(id, ruleFrom(kind, query, under, imports)) }
        if let color { m.setSlabColor(id, color.isEmpty ? nil : color) }
        return "updated \(id)"
    }
    func setSlabColor(_ id: String, _ hex: String) -> String { m.setSlabColor(id, hex.isEmpty ? nil : hex); return "slab \(id) color = \(hex.isEmpty ? "default" : hex)" }
    func setSlabOrder(_ id: String, _ order: Int) -> String { m.setSlabOrder(id, order); return "slab \(id) priority = \(order)" }
    func setSlabGeometry(_ id: String, _ x: Double?, _ z: Double?, _ radius: Double?) -> String {
        guard m.overlay.slabs.contains(where: { $0.id == id }) else { return fail("nothing changed — no slab \(id) (list_slabs)") }
        let cur = m.slabZonesForBuild[id]?.center ?? .zero
        // Sanitize agent numbers: drop NaN/inf and clamp to sane board bounds — otherwise Float(inf)
        // NaNs the layout and Int(hugeDouble.rounded()) traps building the confirmation string.
        func san(_ d: Double?, _ fallback: Double, _ lo: Double, _ hi: Double) -> Double {
            guard let d, d.isFinite else { return fallback }
            return min(max(d, lo), hi)
        }
        let nx = san(x, Double(cur.x), -100_000, 100_000)
        let nz = san(z, Double(cur.y), -100_000, 100_000)
        if x != nil || z != nil { m.setSlabCenter(id, x: Float(nx), z: Float(nz)) }
        var rMsg = "unchanged"
        if radius != nil {
            let r = san(radius, 1, 0, 100_000); m.setSlabRadius(id, Float(r)); rMsg = String(Int(r.rounded()))
        }
        return "slab \(id): centre=(\(Int(nx.rounded())),\(Int(nz.rounded()))) radius=\(rMsg)"
    }
    func deleteSlab(_ id: String) -> String {
        guard m.overlay.slabs.contains(where: { $0.id == id }) else { return fail("nothing deleted — no slab \(id) (list_slabs)") }
        m.deleteSlab(id); return "deleted \(id) — its files return to their auto-bases"
    }
    func assignToSlab(_ id: String, _ files: [String]) -> String {
        guard m.overlay.slabs.contains(where: { $0.id == id }) else { return fail("unknown slab \(id) — see list_slabs") }
        m.assignToSlab(id, Set(files.map { NodeID.ensureFile($0) }))
        return "moved \(files.count) file(s) onto \(id)"
    }
    func unassignFromSlab(_ id: String, _ files: [String]) -> String {
        m.unassignFromSlab(id, Set(files.map { NodeID.ensureFile($0) }))
        return "removed \(files.count) file(s) from \(id) (returned to the next slab / auto-base)"
    }
    /// Move files onto ANY island — a base (base:…) or a slab (slab:…). The MCP form of dragging a selection
    /// onto a plate: a base target records a per-file pin, a slab target a manual member. Omit `files` → the
    /// current selection. A file lands on exactly one island.
    /// Undo island overrides (the MCP form of the GUI "Send to auto-base"): clear base pins + drop the
    /// files off their slabs (excluded, so a slab rule can't instantly re-claim them).
    func sendToAutoBase(_ files: [String]) -> String {
        let explicit = Set(files.map { NodeID.ensureFile($0) })
        let use = explicit.isEmpty ? m.selectionFileIDs() : explicit
        guard !use.isEmpty else { return fail("no files — pass `files`, or select some first") }
        let n = m.sendToAutoBase(use)
        return n > 0 ? "sent \(n) file(s) back to auto-base" : fail("no island overrides on those files")
    }

    /// Resolve an island reference an agent might reasonably pass: an EXACT id (slab:UUID / base:path),
    /// or a unique NAME — bare ("engine", "docs") or prefix-shaped ("slab:engine"). Returns the canonical
    /// key, or a human error naming the failure. Shared by move_to_island / focus_base / set_island_style
    /// so every island tool speaks the same dialect. (Regression: move_to_island took ANY string — a
    /// phantom "slab:engine" reported "moved 26 file(s)" while assignToSlab matched no slab and instead
    /// STRIPPED those files from every real slab. A typo silently destroyed authored membership.)
    enum IslandResolution { case key(String), error(String) }
    func resolveIslandKey(_ q: String) -> IslandResolution {
        switch m.resolveIsland(q) {   // the one lookup (QA3-01): islands on the board first, then slabs set aside
        case .key(let k): return .key(k)
        case .unknown: return .error(fail("unknown island \(q) — see list_islands"))
        case .ambiguous(let ids):
            let name = q.hasPrefix("slab:") || q.hasPrefix("base:") ? String(q.dropFirst(5)) : q
            return .error(fail("island name “\(name)” is ambiguous (\(ids.joined(separator: ", "))) — pass the id"))
        }
    }

    func moveToIsland(_ island: String, _ files: [String]) -> String {
        guard !island.isEmpty else { return fail("missing island") }
        let key: String
        switch resolveIslandKey(island) {
        case .key(let k): key = k
        case .error(let why): return why
        }
        let explicit = Set(files.map { NodeID.ensureFile($0) })
        let use = explicit.isEmpty ? m.selectionFileIDs() : explicit
        guard !use.isEmpty else { return fail("no files — pass `files`, or select some first") }
        m.moveFilesToIsland(key, use)
        return "moved \(use.count) file(s) onto \(m.islandDisplayName(key)) (\(key))"
    }
    /// Style ANY island (a default base OR a user slab): tint, display NAME (sprayed big on the floor),
    /// and/or a CAPTION (the smaller line under the name). Empty string clears each back to automatic.
    func setIslandStyle(_ ref: String, color: String?, name: String?, caption: String?) -> String {
        let id: String
        switch resolveIslandKey(ref) {   // id or unique name — same dialect as move_to_island / focus_base
        case .key(let k): id = k
        case .error(let why): return why
        }
        var did: [String] = []
        if let color { m.setIslandColor(id, color); did.append(color.isEmpty ? "color cleared" : "color \(color)") }
        if let name { m.setIslandName(id, name); did.append(name.isEmpty ? "name restored" : "renamed “\(name)”") }
        if let caption { m.setIslandCaption(id, caption); did.append(caption.isEmpty ? "caption cleared" : "caption “\(caption)”") }
        guard !did.isEmpty else { return fail("nothing to change — pass color, name and/or caption") }
        noteReading(id)
        return "\(m.islandDisplayName(id)): " + did.joined(separator: ", ")
    }

    /// Where the authored layout lives: toggle the committable in-repo copy (`.verbinal-code/overlay.json`)
    /// on/off, or report the current location when `on` is omitted.
    func layoutStorage(_ on: Bool?) -> String {
        guard m.repo != nil else { return fail("no repo open") }
        if let on { m.setRepoStorage(on) }
        return m.repoStorageEnabled
            ? "layout stored IN THE REPO at \(RepoOverlayStore.relPath) (commit it to share; a pulled change applies live) + mirrored in the app"
            : "layout stored privately in the app only — layout_storage(on: true) writes \(RepoOverlayStore.relPath)"
    }

    /// Arrange all groups as concentric onion rings (group order = inner→outer).
    func applyOnionLayout(_ spacing: Double?) -> String {
        m.applyOnionLayout(spacing: Float(spacing ?? 6))
        return "arranged \(m.overlay.groups.count) group(s) as concentric onion rings"
    }
    func resetLayout() -> String { m.resetLayout(); return "layout reset to treemap" }
    /// Spread a group's members apart about its centre (absolute factor: 0 = packed, ~1 = double the
    /// spread). Declutters a dense cluster without moving files on disk.
    func scatterGroup(_ id: String, _ amount: Double) -> String {
        m.setGroupScatter(id, Float(amount))
        return "scattered \(id) → spread factor \(m.groupScatter(id))"
    }

    // MARK: bases (deterministic clustering → isolated octagon islands)
    /// List the repo's auto-computed isolated bases + the bundled links between them (read-only). Each base
    /// is a cohesive directory cluster; `hub: true` marks a God-module others depend on (placed central).
    func listBases() -> String {
        let p = m.basePartition
        let bases = p.bases.map { b -> [String: Any] in
            var d: [String: Any] = ["id": b.id, "name": b.name, "files": b.files.count, "loc": b.loc,
                                    "hub": b.isHub, "origin": b.origin.label]
            if let r = b.rootPath { d["under"] = r }
            return d
        }
        let links = p.links.map { ["from": $0.from, "to": $0.to, "weight": $0.weight] }
        return json(["count": p.bases.count, "bases": bases, "links": links])
    }
    /// Materialize the auto-computed bases as overlay groups (one per base, explicit file members) so they
    /// render + persist + are manageable via the group tools. Idempotent: drops the groups from a prior run
    /// (named "Base: …") first. Never moves files on disk.
    func clusterIntoBases() -> String {
        let p = m.basePartition
        guard !p.bases.isEmpty else { return fail("no repo / no files to cluster") }
        for id in m.overlay.groups.filter({ $0.name.hasPrefix("Base: ") }).map({ $0.id }) { m.deleteGroup(id) }
        for b in p.bases {
            let name = "Base: " + b.name + (b.isHub ? " (hub)" : "")
            _ = m.createGroup(name: name, members: Set(b.files.map { NodeID.file($0) }), rule: nil, colorHex: nil)
        }
        let hubs = p.bases.filter { $0.isHub }.map { $0.name }
        return "clustered into \(p.bases.count) base(s)\(hubs.isEmpty ? "" : "; hub: \(hubs.joined(separator: ", "))"); "
             + "\(p.links.count) inter-base link(s)"
    }
    /// LOD: collapse one base to its bare octagon slab (member glyphs hidden) or expand it. `base` = a base id.
    func setBaseCollapsed(_ base: String, _ collapsed: Bool) -> String {
        guard !base.isEmpty else { return fail("missing base id (see list_bases)") }
        m.setBaseCollapsed(base, collapsed)
        return "\(base) \(collapsed ? "collapsed → bare slab" : "expanded")"
    }
    /// LOD: collapse every base to a bare slab (bird's-eye) or expand them all.
    func collapseAllBases(_ on: Bool) -> String {
        m.collapseAllBases(on)
        return on ? "collapsed all \(m.collapsedBases.count) base(s) to bare slabs" : "expanded all bases"
    }
    /// Skip / un-skip a directory: drop its files from the board, graph, and bases (so non-code dirs don't
    /// become islands). Works on both layers — an explicit skip and the built-in default skip-list (un-skipping
    /// a default-hidden dir records a per-repo override). The raw Files tree is unaffected.
    func setDirExcluded(_ dir: String, _ excluded: Bool) -> String {
        guard !dir.isEmpty else { return fail("missing dir") }
        m.setDirExcluded(dir, excluded)
        let n = m.skippableDirs().filter { $0.excluded }.count
        return excluded ? "skipping \(dir) — hidden from board + bases (\(n) dir(s) skipped)"
                        : "showing \(dir) — restored to the board + bases (\(n) dir(s) skipped)"
    }
    /// The effective skip state: every currently-hidden top-level dir (user OR default), plus the two override
    /// layers so an agent can tell WHY a dir is hidden and how to reverse it.
    func listSkipped() -> String {
        json(["skipped": m.skippableDirs().filter { $0.excluded }.map { $0.dir }.sorted(),
              "userSkipped": m.overlay.excludedDirs.sorted(),
              "shownDefaults": m.overlay.includedDirs.sorted()])
    }
    /// Focus a base island (the Bases-panel tap): pop it, frame the camera on it, and select its files.
    /// `id` is a base id from list_bases. Only meaningful in the bases/archipelago layout.
    /// `step_out`: Esc's MCP form — out of a district to its island, a dissected island back together, out of an island
    /// to the world.
    func stepOut() -> String { m.stepOut() }

    /// `list_districts`: an island's districts (or a district's own), biggest first — what the dissected island's pieces
    /// and neighbourhoods are.
    func listDistricts(_ ref: String, path: String?) -> String {
        let id: String
        switch resolveIslandKey(ref) {
        case .key(let k): id = k
        case .error(let why): return why
        }
        let all = m.districts(island: id, path: path?.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        guard !all.isEmpty else { return fail("no files on \(id)\(path.map { " under \($0)" } ?? "") — see list_islands") }
        // Folders only — the files lying loose in it and the leftover small folders are counted, not offered as places.
        let pseudo = { (p: String) in p.hasSuffix("·files") || p.hasSuffix("·rest") }
        let rows: [[String: Any]] = all.filter { !pseudo($0.path) }.map { ["path": $0.path, "name": $0.name, "files": $0.files, "loc": $0.loc] }
        var out: [String: Any] = ["island": id, "path": path ?? "", "districts": rows]
        if let loose = all.first(where: { $0.path.hasSuffix("·files") }) { out["loose_files"] = loose.files }
        if let rest = all.first(where: { $0.path.hasSuffix("·rest") }) { out["in_small_folders"] = rest.files }
        if rows.isEmpty { out["note"] = "no folders inside — its files are all in it" }
        return json(out)
    }

    /// `focus_district`: a click on a district of the dissected island (its island is dissected first if need be);
    /// `dissect` takes it apart into its own folders, as a double-click does.
    func focusDistrict(_ path: String, island ref: String?, dissect: Bool, explode: Bool? = nil) -> String {
        let path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let island: String
        if let ref {
            switch resolveIslandKey(ref) {
            case .key(let k): island = k
            case .error(let why): return why
            }
        } else if let k = m.baseKeyByFile.first(where: { $0.key.hasPrefix(path + "/") })?.value {
            island = m.dissectedIsland.flatMap { d in m.baseKeyByFile.contains { $0.key.hasPrefix(path + "/") && $0.value == d } ? d : nil } ?? k
        } else {
            return fail("no files under \(path) — see list_districts")
        }
        guard m.districtSummary(island: island, path: path).files > 0 else { return fail("no files under \(path) on \(island) — see list_districts") }
        return dissect || explode != nil ? m.dissectDistrict(island: island, path: path, explode: explode)
            : m.focusDistrict(island: island, path: path)
    }

    /// `dissect_island`: the island double-click — it becomes the stage (the rest recedes, it opens in place, a
    /// federation reads it); `explode` takes it apart into its districts, or puts them back.
    func dissectIsland(_ ref: String, explode: Bool?) -> String {
        let id: String
        switch resolveIslandKey(ref) {
        case .key(let k): id = k
        case .error(let why): return why
        }
        guard m.basePartition.bases.contains(where: { $0.id == id }) || m.overlay.slabs.contains(where: { $0.id == id })
        else { return fail("unknown island \(id) — see list_islands") }
        return m.dissectIsland(id, explode: explode)
    }

    func focusBase(_ ref: String, selectFiles: Bool = false) -> String {
        // Accept ANY island reference — an auto BASE or a user SLAB, by id or unique name (the shared
        // resolver) — mirroring the GUI's island click (selectPicked .base handles both). A base's files
        // come from the clustering; a slab's from the EFFECTIVE partition.
        let id: String
        switch resolveIslandKey(ref) {
        case .key(let k): id = k
        case .error(let why): return why
        }
        let files: [String], name: String
        if let base = m.basePartition.bases.first(where: { $0.id == id }) {
            files = base.files; name = base.name
        } else if let slab = m.overlay.slabs.first(where: { $0.id == id }) {
            files = m.effectivePartition.keyByFile.compactMap { $0.value == id ? $0.key : nil }
            name = slab.name
        } else {
            return fail("unknown island \(id) — see list_bases / list_slabs")
        }
        m.focusIsland(id)   // the island click: fit (the agent's next capture shows it FILLING the shot), the breadcrumb
        if selectFiles {
            m.selection = Set(files.map { NodeID.file($0) })
            return "focused \(name) — flying to frame the island (allow ~1s), \(files.count) file(s) selected"
        }
        return "focused \(name) (\(files.count.formatted()) files) — flying to frame the island (allow ~1s); "
            + "files: true selects its files, step_out goes back"
    }

    private func ruleFrom(_ kind: String?, _ query: String?, _ under: [String]?, _ imports: String?) -> GroupRule? {
        let r = GroupRule(kind: kind.flatMap { NodeKind(rawValue: $0) }, query: query, folders: under ?? [], importsModule: imports)
        return r.isEmpty ? nil : r
    }
    /// Every folder given that holds no file, said once with the nearest that does (nil: all are fine).
    func folderProblems(_ folders: [String]?) -> String? {
        let bad = (folders ?? []).compactMap { m.folderProblem($0) }
        return bad.isEmpty ? nil : bad.joined(separator: "; ")
    }
    private func ruleDict(_ r: GroupRule) -> [String: Any] {
        var d: [String: Any] = [:]
        if let k = r.kind { d["kind"] = k.rawValue }
        if let q = r.query { d["query"] = q }
        if !r.folders.isEmpty { d["under"] = r.folders.count == 1 ? r.folders[0] as Any : r.folders as Any }
        if let i = r.importsModule { d["imports"] = i }
        return d
    }

    /// Patch the provided fields onto a (category or instance) style; omitted/unparseable fields inherit.
    private func applyStyle(_ s: inout PrimitiveStyle, _ p: StylePatch) {
        if let shape = p.shape, let sc = shapeFromName(shape) { s.shape = sc }
        if let colorHex = p.colorHex, let c = colorFromHex(colorHex) { s.color = c }
        if let rough = p.rough { s.roughness = Float(rough) }
        if let metal = p.metal { s.metalness = Float(metal) }
        if let height = p.height { s.heightScale = Float(height) }
    }

    // MARK: spray (graffiti tags on file boxes)
    func setSpray(_ path: String, _ text: String, _ color: Int?) -> String {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { m.setSpray(path, nil); return "cleared spray on \(path)" }
        let ci = max(0, min(color ?? (sprayRGB.count - 1), sprayRGB.count - 1))
        m.setSpray(path, SprayTag(text: String(t.prefix(3)), colorIndex: ci))
        return "sprayed \(path)"
    }
    func clearSpray(_ path: String) -> String { m.setSpray(path, nil); return "cleared spray on \(path)" }

    // MARK: code edit (always listed; a change of the kind “Edit code” — the person allows it or it waits in Pending)
    func applyEdit(_ path: String, _ content: String) -> String {
        guard let root = m.repo?.root else { return fail("no repo loaded") }
        do { try RepoPaths.write(Data(content.utf8), to: path, root: root) }
        catch let e as RepoPaths.WriteError { return fail(e.localizedDescription) }
        catch { return fail("write failed: \(error.localizedDescription)") }
        if m.document.path == path {
            // Don't silently clobber the user's unsaved keystrokes with an agent's disk write.
            if m.document.isDirty {
                return "wrote \(content.utf8.count) bytes to \(path), but the editor has UNSAVED changes there — reload manually to see them (not auto-reloaded to protect your edits)"
            }
            m.document.reloadFromDisk()
        }
        return "wrote \(content.utf8.count) bytes to \(path)"
    }
    func saveFile() -> String {
        switch m.document.save() {   // prose, not raw enum cases — agents need the "what now"
        case .saved:            return "saved"
        case .noChange:         return "nothing to save (no changes, or the buffer is a placeholder)"
        case .noFile:           return fail("no file is open in the editor")
        case .externalConflict: return fail("not saved — the file changed on disk since it was loaded; re-open it first")
        case .failed(let why):  return fail("save failed: \(why)")
        }
    }

    // MARK: parsing helpers
    private func shapeFromName(_ name: String) -> ShapeClass? {
        switch name.lowercased() {
        case "box", "prism":           return .prism
        case "panel":                  return .panel
        case "capped", "cappedprism":  return .cappedPrism
        case "cylinder":               return .cylinder
        case "frustum":                return .frustum
        case "capsule":                return .capsule
        case "sphere":                 return .sphere
        case "octahedron":             return .octahedron
        case "icosahedron", "crystal": return .icosahedron
        case "cone":                   return .cone
        case "pyramid":                return .pyramid
        case "torus", "ring":          return .torus
        case "strata":                 return .strata
        case "spiked", "spikedsphere": return .spikedSphere
        case "shard":                  return .shard
        case "octagon":                return .octagon
        default:                       return nil
        }
    }
    private func colorFromHex(_ hex: String) -> SIMD3<Float>? {
        var s = hex.trimmingCharacters(in: .whitespaces); if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return SIMD3(Float((v >> 16) & 0xFF) / 255, Float((v >> 8) & 0xFF) / 255, Float(v & 0xFF) / 255)
    }
}

extension AppActions {
    /// `set_file_limit`: the banner's Show all (lift the cap and reload) or its way back (cap and reload).
    func setFileLimit(_ a: [String: Any]) -> String {
        guard let root = m.repo?.root else { return fail("no repo loaded") }
        if (a["all"] as? Bool) == true {
            m.showAllFiles()
            return "loading every file of \((root as NSString).lastPathComponent) (\(m.repoTotalFiles.formatted()) in all) — list_activity follows the load"
        }
        if let n = (a["limit"] as? Int) ?? (a["limit"] as? Double).map({ Int($0) }), n > 0 {
            m.limitFiles(to: n)
            return "loading the first \(n.formatted()) files of \((root as NSString).lastPathComponent)"
        }
        return fail("give all: true, or limit: a number of files")
    }
}
