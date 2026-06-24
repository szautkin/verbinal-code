import Foundation
import simd

/// Thin main-actor facade the MCP tools call — the single seam between the wire protocol and the app's
/// state (AppModel / Camera / Renderer / EditorDocument). Also the unit-test surface for the tools.
@MainActor
enum AppActions {
    static var m: AppModel { .shared }

    static func json(_ obj: Any) -> String {
        guard JSONSerialization.isValidJSONObject(obj),
              let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8) else { return "\(obj)" }
        return s
    }

    // MARK: query
    static func describeApp() -> String {
        """
        Verbinal Code — a native macOS app. Its 3D repository view is called CodeWorld: a live map that \
        renders files, functions, and packages as shaped, colored 3D glyphs, where SHAPE = a function's \
        recovered architectural role and HUE = its module's paradigm; a right panel has Files, Code, \
        Legend, Selection, and History tabs. Each opened repo is a persistent MetaRepo "project".

        Tool categories:
        • Projects — list_projects, get_current_project, open_project. One MetaRepo project per repo ever opened (persists notes / layout / overrides across reopen).
        • Query — describe_app, get_current_view, get_repo_summary, list_files, list_functions, read_file.
        • Structure — get_structure, get_node, find_nodes, get_dependencies, select_node. The canonical code graph (folders, files, functions, imported modules, channels) with stable NodeIDs: dir:/file:/fn:/pkg:/ch:.
        • Shape grammar — classify_node (a function's recovered construct + confidence), set_construct (pin its shape), list_paradigms (per-module paradigm), set_paradigm_hue (tint by paradigm).
        • Layout — set_plates (separate modules onto spatial plates — the ground/foundation per module), set_galaxy (Volatility Galaxy — plates float on a spiral at staggered heights), set_plate_shape (rect | circle | octagon), move_plate (nudge a plate in 3D: dx/dz on the ground, dy lifts it) / rotate_plate (tumble it on any axis — yaw/pitch/roll) / reset_plates, focus_plate (select a plate — it pops, others dim, camera centres on it), apply_onion_layout, scatter_group, move_group, reset_layout.
        • Diagnostics — find_cycles (dependency cycles, file + function level), highlight_cycles (outline them on the map).
        • Notes — add_note, list_notes, update_note, delete_note. Persistent note-comments attached to code nodes (live in the project's MetaRepo; never edit source).
        • Camera — camera_orbit (degrees), camera_pan, camera_zoom (percent), camera_reset, camera_set_projection, camera_frame.
        • Navigation — select_function, select_file, clear_selection, open_file, set_view_mode, set_panel_tab, show_info, hide_info, load_repo, set_watch, set_people.
        • History — list_commits, get_commit, highlight_commit (outline a commit's changed files on the map), clear_commit_highlight, view_repo_at_commit (time-travel), return_to_live.
        • Capture — capture_scene (returns a PNG image of CodeWorld).
        • Legend/shape — promote_directory, set_category_style, set_instance_override, clear_override, reset_legend.
        • Groups — create_group / create_group_from_selection, list_groups, select_group, add_to_group / remove_from_group, rename_group, delete_group. Saved logical groupings (explicit + rule-based) that never move files on disk.
        • Spray — set_spray, clear_spray (graffiti tags on file boxes).
        • Code edit (present only with VERBINAL_MCP_ALLOW_EDIT) — apply_edit, save_file.

        Camera, scene, and layout changes apply on the next rendered frame.
        """
    }
    static func currentView() -> String {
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
            d["camera"] = ["azimuthDeg": azDeg, "elevationDeg": elDeg, "distance": dist, "orthographic": c.isOrthographic]
        }
        return json(d)
    }
    static func listFiles(_ limit: Int) -> String { json(Array((m.repo?.files ?? []).prefix(limit).map { $0.path })) }
    static func listFunctions(_ file: String?) -> String {
        if let file {
            noteReading("file:" + file)
            return json((m.functionsByFile[file] ?? []).map { ["id": $0.id, "name": $0.name, "start": $0.startLine, "end": $0.endLine] })
        }
        return json(m.functionsByFile.mapValues { $0.count })
    }
    static func repoSummary() -> String {
        json(["files": m.repo?.files.count ?? 0,
              "functions": m.functionsByFile.values.reduce(0) { $0 + $1.count },
              "packages": Set(m.importsByFile.values.flatMap { $0.map { $0.module } }).count])
    }
    /// Resolve `path` under `root` and CONFINE it to the repo — reject absolute paths, `..` traversal, and
    /// symlink escapes. MCP tools are driven by a prompt-injectable agent, so without this `read_file`
    /// is an arbitrary-read primitive (`.env`, `~/.ssh/id_*`, `/etc/passwd`) on an unsandboxed build.
    /// Internal (not private) so the security boundary can be unit-tested directly.
    static func confinedURL(root: String, path: String) -> URL? {
        if path.hasPrefix("/") || path.split(separator: "/").contains("..") { return nil }
        let rootURL = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath()
        let target = rootURL.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
        let rootSlash = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        return (target.path == rootURL.path || target.path.hasPrefix(rootSlash)) ? target : nil
    }

    /// Read a loaded-repo file's source (optionally a 1-based inclusive line range). Bounded so a huge
    /// file can't flood the wire.
    static func readFile(_ path: String, _ start: Int?, _ end: Int?) -> String {
        noteReading("file:" + path)
        guard let root = m.repo?.root else { return "no repo loaded" }
        guard let url = confinedURL(root: root, path: path) else { return "path escapes the repository: \(path)" }
        guard let data = try? Data(contentsOf: url), data.count < 400_000,
              let content = String(data: data, encoding: .utf8) else {
            return "could not read \(path) (missing, larger than ~400 KB, or not UTF-8)"
        }
        if start == nil && end == nil { return content }
        let lines = content.components(separatedBy: "\n")
        let lo = max(1, start ?? 1), hi = min(lines.count, end ?? lines.count)
        guard lo <= hi else { return "" }
        return lines[(lo - 1)..<hi].joined(separator: "\n")
    }

    // MARK: structure graph (read-only — the canonical CodeGraph the agent navigates)
    private static func nodeDict(_ n: GraphNode) -> [String: Any] {
        var d: [String: Any] = ["id": n.id, "kind": n.kind.rawValue, "name": n.name, "loc": n.loc]
        if let p = n.parent { d["parent"] = p }
        if let path = n.path { d["path"] = path }
        if let detail = n.detail { d["detail"] = detail }
        return d
    }

    /// A bounded, nested structure tree from `scope` (a NodeID) or the repo roots, to `depth` levels.
    /// Collapsed nodes report `childCount`; the whole result is capped so a huge repo can't flood the wire.
    static func getStructure(_ scope: String?, _ depth: Int) -> String {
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
    static func getNode(_ id: String) -> String {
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
    static func findNodes(_ kind: String?, _ query: String?, _ under: String?, _ imports: String?, _ limit: Int) -> String {
        let g = m.codeGraph
        let k = kind.flatMap { NodeKind(rawValue: $0) }
        let (matches, total) = g.find(kind: k, query: query, under: under, importsModule: imports, limit: max(1, min(limit, 500)))
        return json(["total": total, "returned": matches.count, "nodes": matches.map { nodeDict($0) }])
    }

    /// Dependency edges (imports/calls/external — not structural `contains`) touching a node.
    static func getDependencies(_ id: String, _ direction: String) -> String {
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
    static func selectNode(_ id: String) -> String {
        if id.hasPrefix("fn:")  { return selectFunction(String(id.dropFirst(3))) }
        if id.hasPrefix("file:") { return selectFile(String(id.dropFirst(5))) }
        if id.hasPrefix("pkg:") || id.hasPrefix("ch:") { m.selectedFunction = nil; m.selectedPath = nil; m.selectedFocusID = id; m.selection = [id]; noteReading(id); return "focused \(id)" }
        if id.hasPrefix("dir:") { return "folders aren't directly selectable yet (\(id))" }
        return "unknown node id \(id)"
    }

    // MARK: camera (board free-runs → next frame applies the change)
    static func orbitDegrees(_ az: Double, _ el: Double) -> String {
        m.boardCamera?.orbitRadians(daz: Float(az * .pi / 180), del: Float(el * .pi / 180)); return "ok"
    }
    static func pan(_ dx: Double, _ dy: Double) -> String { m.boardCamera?.pan(dx: Float(dx), dy: Float(dy)); return "ok" }
    static func zoom(_ d: Double) -> String { m.boardCamera?.zoom(Float(d)); return "ok" }
    static func resetCamera() -> String { m.boardCamera?.goHome(); return "ok" }
    static func reanalyze() -> String { m.reanalyze(); return "re-analyzing the repo from source (ignoring the cached snapshot)" }
    static func setProjection(_ ortho: Bool) -> String { m.boardCamera?.isOrthographic = ortho; return "ok" }
    static func cameraFrame(_ id: String) -> String {
        guard let p = m.boardRenderProxy?.focusPoint(forID: id) else { return "no board element with id \(id)" }
        m.boardCamera?.target = p
        return "framed \(id)"
    }

    // MARK: selection / navigation
    static func selectFunction(_ id: String) -> String {
        for fns in m.functionsByFile.values where !fns.isEmpty {
            if let f = fns.first(where: { $0.id == id }) {
                m.selectedFunction = f; m.selectedPath = f.filePath; m.selectedFocusID = f.id; m.rightTab = .code
                m.selection = ["fn:\(f.id)"]
                noteReading("fn:\(f.id)")
                return "selected \(f.name)"
            }
        }
        return "no function with id \(id)"
    }
    static func selectFile(_ path: String) -> String { m.selectedPath = path; m.selectedFunction = nil; m.selectedFocusID = path; m.selection = ["file:\(path)"]; noteReading("file:\(path)"); return "selected \(path)" }
    static func clearSelection() -> String { m.selectedFunction = nil; m.selectedPath = nil; m.selectedFocusID = nil; m.selection = []; return "cleared" }
    /// Select many elements at once by canonical NodeID (multi-glow) — the agent's marquee.
    static func selectNodes(_ ids: [String]) -> String { m.selection = Set(ids); return "selected \(ids.count) node(s)" }
    static func openFile(_ path: String) -> String { m.selectedPath = path; m.selectedFunction = nil; m.rightTab = .code; return "opened \(path)" }
    static func setViewMode(_ mode: String) -> String {
        if (mode == "function") != (m.viewMode == .function) { m.toggleViewMode() }
        return "viewMode=\(m.viewMode == .function ? "function" : "file")"
    }
    static func setTab(_ tab: String) -> String {
        if let t = AppModel.RightTab(rawValue: tab) { m.rightTab = t; return "tab=\(tab)" }
        return "unknown tab \(tab)"
    }
    static func showInfo(_ text: String) -> String { m.mcpInfo = text; return "shown" }
    static func hideInfo() -> String { m.mcpInfo = nil; return "hidden" }
    /// Declutter: show/hide a link kind (imports|calls|external) or all of them (kind: "all").
    static func setLinkVisibility(_ kind: String, _ visible: Bool) -> String {
        if kind == "all" { m.showLinks = visible; return "links \(visible ? "on" : "off")" }
        guard let k = LinkKind(rawValue: kind) else { return "unknown link kind \(kind) (imports|calls|external|all)" }
        m.setLinkKind(k, visible: visible)
        return "\(kind) links \(visible ? "shown" : "hidden")"
    }
    /// Show/hide a spatial tier (sky | surface | underground). Hidden tiers aren't drawn or selectable.
    static func setTierVisibility(_ tier: String, _ visible: Bool) -> String {
        guard let t = Tier(rawValue: tier) else { return "unknown tier \(tier) (sky|surface|underground)" }
        m.setTierVisible(t, visible)
        return "\(tier) \(visible ? "shown" : "hidden")"
    }
    /// Toggle 3D angled view (on) vs top-down flat view (off).
    static func set3D(_ on: Bool) -> String { m.setThreeD(on); return on ? "3D view" : "top-down view" }
    static func setWatch(_ on: Bool) -> String {
        m.setWatchEnabled(on)
        return on ? "watching the repo for changes (running: \(m.watchRunning))" : "stopped watching the repo"
    }
    static func setPeople(_ on: Bool) -> String {
        m.setShowPeople(on)
        return on ? "little developers will visit changed files" : "little developers off"
    }
    static func setPlates(_ on: Bool) -> String {
        m.setPlatesEnabled(on)
        return on ? "spatial plates on — files separated into per-module plates" : "plates off — single board"
    }
    static func setGalaxy(_ on: Bool) -> String {
        m.setGalaxyMode(on)
        return on ? "volatility galaxy on — modules on concentric rings (pure/stable core inner, I/O edge outer)"
                  : "galaxy off"
    }
    static func setNoiseDisplay(_ mode: String) -> String {
        guard let m2 = NoiseDisplay(rawValue: mode) else { return "unknown mode: \(mode) — use shrunk | real | hidden" }
        m.setNoiseDisplay(m2)
        let n = m.repo?.files.filter { FileSignal.isLowSignal(path: $0.path, loc: $0.loc) }.count ?? 0
        switch m2 {
        case .shrunk: return "low-signal files (\(n): lockfiles / generated / minified / large CSS·JSON·assets) shrunk on the board"
        case .real:   return "showing real LOC-based size for all files"
        case .hidden: return "hiding \(n) low-signal file\(n == 1 ? "" : "s") from the board"
        }
    }
    static func setBackground(_ s: String) -> String {
        guard let style = BackgroundStyle(rawValue: s) else { return "unknown background: \(s) — use studio | light | dark | neutral" }
        m.setBackgroundStyle(style)
        return "background = \(style.rawValue) (\(style.label))"
    }
    static func setMaterial(_ s: String) -> String {
        guard let finish = MaterialFinish(rawValue: s) else { return "unknown finish: \(s) — use matte | satin | glossy" }
        m.setMaterialFinish(finish)
        return "material finish = \(finish.rawValue)"
    }
    static func setLighting(_ s: String) -> String {
        guard let mode = LightMode(rawValue: s) else { return "unknown lighting: \(s) — use headlight | studio | flat" }
        m.setLightMode(mode)
        return "lighting = \(mode.rawValue) (\(mode.label))"
    }
    static func setLightParam(_ name: String, _ v: Double) -> String {
        let f = Float(v)
        switch name {
        case "key":      m.setKeyIntensity(f);  return "key brightness = \(f)"
        case "ambient":  m.setAmbientLevel(f);  return "ambient level = \(f)"
        case "glow":     m.setGlowLevel(f);     return "glow level = \(f) (0 = no bloom)"
        case "azimuth":  m.setKeyAzimuth(f);    return "studio key azimuth = \(f)°"
        case "elevation":m.setKeyElevation(f);  return "studio key elevation = \(f)°"
        case "label":    m.setLabelScale(f);    return "library label size = \(f)×"
        default: return "unknown light param: \(name) — use key | ambient | glow | azimuth | elevation | label"
        }
    }
    static func setPlateShape(_ s: String, module: String? = nil) -> String {
        guard let shape = PlateShape(rawValue: s) else { return "unknown shape: \(s) — use rect | circle | octagon" }
        let mod = (module?.isEmpty == false) ? module : nil
        m.setPlateShape(shape, for: mod)   // module → just that plate; nil → the default for all un-overridden plates
        if let mod { noteReading("dir:" + mod); return "plate '\(mod)' base shape = \(shape.rawValue)" }
        return "default plate base shape = \(shape.rawValue)"
    }
    /// Nudge a plate (top-level module) in 3D, layered on the auto plate/galaxy layout. dy lifts it.
    static func movePlate(_ module: String, _ dx: Double, _ dz: Double, _ dy: Double) -> String {
        guard !module.isEmpty else { return "module is required (a top-level directory — see list_files)" }
        m.movePlate(module, dx: Float(dx), dy: Float(dy), dz: Float(dz))
        noteReading("dir:" + module)
        return "moved plate '\(module)' by (dx \(dx), dz \(dz), dy \(dy))"
    }
    static func resetPlates() -> String { m.resetPlateOffsets(); return "plate moves + spins cleared — back to the auto layout" }
    /// Tumble a plate by yaw / pitch / roll degrees (world axes: yaw about vertical, pitch about X, roll
    /// about Z), composed onto its current rotation and layered on the auto layout. Persisted; reset_plates
    /// clears. `degrees` alone = the classic vertical-axis spin.
    static func rotatePlate(_ module: String, _ degrees: Double, pitch: Double = 0, roll: Double = 0) -> String {
        guard m.platesEnabled || m.galaxyMode else { return "no plate layout — turn on set_plates or set_galaxy first" }
        guard !module.isEmpty else { return "module is required (a top-level directory — see list_files)" }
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
    static func focusPlate(_ module: String) -> String {
        guard m.platesEnabled || m.galaxyMode else { return "no plate layout — turn on set_plates or set_galaxy first" }
        if module.isEmpty { m.focusPlate(nil); return "plate selection cleared — all plates restored" }
        m.focusPlate(module)   // explicit focus → also re-centres the camera (a plain board click does not)
        noteReading("dir:" + module)
        return "focused plate '\(module)' — others dimmed, camera centred on it"
    }
    /// "An agent is reading X" → send a devnion to walk over and inspect that box (canonical NodeID).
    private static func noteReading(_ id: String) { m.boardRenderProxy?.walkerVisit(forID: id) }

    // MARK: notes — note-comments on code nodes (persisted in the project's MetaRepo, never touching source)

    static func addNote(_ target: String, _ body: String, _ author: String?) -> String {
        let t = target.trimmingCharacters(in: .whitespaces)
        let b = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !b.isEmpty else { return "target (canonical NodeID) and body are required" }
        noteReading(t)   // an agent annotating a node is attention there → a devnion walks over to inspect
        return "added \(m.addNote(target: t, body: b, author: author ?? "agent").id) on \(t)"
    }
    static func listNotes(_ target: String?) -> String {
        let items: [Note] = (target?.isEmpty == false) ? m.notes(for: target!) : m.notes.notes
        return json(items.map { ["id": $0.id, "target": $0.target, "body": $0.body, "author": $0.author] })
    }
    static func updateNote(_ id: String, _ body: String) -> String {
        let b = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty else { return "body is required" }
        return m.updateNote(id, body: b) ? "updated \(id)" : "no such note: \(id)"
    }
    static func deleteNote(_ id: String) -> String {
        m.deleteNote(id) ? "deleted \(id)" : "no such note: \(id)"
    }

    // MARK: diagnostics (analysis overlays)

    /// Dependency cycles in the open repo — call-graph SCCs at file + function level. JSON with each cyclic
    /// group (sorted, for determinism) + counts; empty lists for an acyclic repo.
    static func findCycles() -> String {
        let fileCycles = CycleDetection.fileCycles(callEdges: m.callEdges)
            .map { $0.sorted() }.sorted { ($0.first ?? "") < ($1.first ?? "") }
        let fnCycles = CycleDetection.functionCycles(callEdges: m.callEdges)
            .map { $0.sorted() }.sorted { ($0.first ?? "") < ($1.first ?? "") }
        return json([
            "fileCycles": fileCycles,
            "functionCycles": fnCycles,
            "fileCycleCount": fileCycles.count,
            "functionCycleCount": fnCycles.count,
        ])
    }

    /// Toggle the magenta dependency-cycle overlay on the 3D board.
    static func setHighlightCycles(_ on: Bool) -> String {
        m.setHighlightCycles(on)
        let n = m.cycleFiles.count
        return on ? "highlighting \(n) file\(n == 1 ? "" : "s") in dependency cycles" : "cycle highlight off"
    }

    // MARK: shape grammar (construct classification)

    /// Recover a function's architectural role: its construct + confidence + the shape it maps to.
    static func classifyNode(_ id: String) -> String {
        let raw = id.hasPrefix("fn:") ? String(id.dropFirst(3)) : id
        let all = ConstructClassifier.classifyAll(functionsByFile: m.functionsByFile,
                                                  callEdges: m.callEdges, externalRefs: m.externalRefs)
        guard let c = all[raw] else { return json(["error": "no such function: \(id)"]) }
        return json(["node": "fn:" + raw, "construct": c.construct.rawValue,
                     "shape": c.construct.shape.label, "confidence": c.confidence])
    }

    /// Pin a function to a construct, locking its shape (overrides the auto-classification). Reuses the
    /// legend's per-instance override, so it persists with the project like any other shape pin.
    static func setConstruct(_ id: String, _ construct: String) -> String {
        let raw = id.hasPrefix("fn:") ? String(id.dropFirst(3)) : id
        guard let c = Construct(rawValue: construct) else {
            return "unknown construct: \(construct) — try one of: \(Construct.allCases.map(\.rawValue).joined(separator: ", "))"
        }
        var style = m.legend.instanceOverrides[raw] ?? PrimitiveStyle()
        style.shape = c.shape
        m.setInstanceOverride(raw, style)
        noteReading("fn:" + raw)
        return "pinned fn:\(raw) as \(c.rawValue) (\(c.shape.label))"
    }

    /// The detected paradigm of each top-level module (the grammar's hue channel).
    static func listParadigms() -> String {
        let all = ConstructClassifier.classifyAll(functionsByFile: m.functionsByFile,
                                                  callEdges: m.callEdges, externalRefs: m.externalRefs)
        let para = ParadigmClassifier.classifyModules(functionsByFile: m.functionsByFile,
                                                      importsByFile: m.importsByFile, classifications: all)
        return json(para.sorted { $0.key < $1.key }.map { ["module": $0.key, "paradigm": $0.value.rawValue] })
    }

    /// Toggle the paradigm-hue tint (functions colored by their module's paradigm instead of kind).
    static func setParadigmHue(_ on: Bool) -> String {
        m.setParadigmHue(on)
        return on ? "paradigm hue on — functions tinted by their module's paradigm" : "paradigm hue off — kind colors"
    }

    // MARK: projects (the per-repo MetaRepo)

    /// Every MetaRepo project (one per repo ever opened), most-recently-opened first.
    static func listProjects() -> String {
        json(m.projectStore.projects.sorted { $0.lastOpenedAt > $1.lastOpenedAt }.map {
            ["id": $0.id, "name": $0.name, "repoRoot": $0.repoRoot, "current": $0.id == m.projectStore.current?.id]
        })
    }
    /// The current project (the open repo's MetaRepo).
    static func currentProject() -> String {
        guard let p = m.projectStore.current else { return json(["open": false]) }
        return json(["open": true, "id": p.id, "name": p.name, "repoRoot": p.repoRoot])
    }
    /// Switch to a project by id (loads its repo).
    static func openProject(_ id: String) -> String {
        guard let p = m.projectStore.projects.first(where: { $0.id == id }) else {
            return "no such project: \(id) (use list_projects for ids)"
        }
        m.load(root: p.repoRoot)
        return "opening project \(p.name) — \(p.repoRoot)"
    }

    // MARK: history (commit timeline)
    private static func commit(for sha: String) -> Commit? {
        m.commits.first { $0.sha == sha || $0.shortSHA == sha || $0.sha.hasPrefix(sha) }
    }
    static func listCommits(_ limit: Int) -> String {
        json(GitTimeline.commits(root: m.repo?.root ?? "", limit: limit).map {
            ["sha": $0.shortSHA, "date": $0.date, "author": $0.author, "subject": $0.subject]
        })
    }
    static func getCommit(_ sha: String) -> String {
        guard let root = m.repo?.root else { return "no repo open" }
        let c = commit(for: sha)
        return json(["sha": c?.shortSHA ?? sha, "subject": c?.subject ?? "", "author": c?.author ?? "",
                     "date": c?.date ?? "", "affectedFiles": GitTimeline.affectedFiles(root: root, sha: sha)])
    }
    static func highlightCommit(_ sha: String) -> String {
        guard let c = commit(for: sha) else { return "unknown commit \(sha)" }
        m.rightTab = .history; m.selectCommit(c)
        return "highlighting \(c.shortSHA): \(c.subject)"
    }
    static func clearCommitHighlight() -> String { m.clearCommitSelection(); return "cleared commit highlight" }
    static func viewRepoAt(_ sha: String) -> String {
        guard let c = commit(for: sha) else { return "unknown commit \(sha)" }
        m.viewRepoAtCommit(c)
        return "reconstructing the board at \(c.shortSHA)"
    }
    static func returnToLive() -> String { m.returnToLive(); return "returned to the live working tree" }
    static func loadRepo(_ path: String) -> String {
        let p = (path as NSString).expandingTildeInPath
        guard !p.isEmpty else { return "no path" }
        let root = RepoLoader.gitToplevel(of: p) ?? p
        m.load(root: root)
        return "loading \(root)"
    }

    // MARK: capture (rich result: a PNG image block + a text note)
    static func captureScene(_ width: Int, _ height: Int, _ path: String?) -> (content: [[String: Any]], isError: Bool) {
        guard let png = m.boardRenderProxy?.snapshotPNG(width: width, height: height) else {
            return ([["type": "text", "text": "No board to capture — open a repository first."]], true)
        }
        let w = max(16, min(width, 4096)), h = max(16, min(height, 4096))
        var note = "Captured the board at \(w)×\(h) px (\(png.count) bytes)."
        if let path, !path.isEmpty {
            // Saving to disk is a WRITE driven by a prompt-injectable agent, so confine it to the open
            // repo (the same boundary as apply_edit) — otherwise capture_scene is an arbitrary-write
            // primitive (e.g. clobbering ~/.zshrc). The PNG is still returned inline regardless.
            if let root = m.repo?.root, let url = confinedURL(root: root, path: path) {
                do { try png.write(to: url, options: .atomic); note += " Saved to \(url.path)." }
                catch { note += " Could not save to \(url.path): \(error.localizedDescription)." }
            } else {
                note += " (Not saved: the path must be relative to and inside the open repository.)"
            }
        }
        let image: [String: Any] = ["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"]
        return ([image, ["type": "text", "text": note]], false)
    }

    // MARK: legend / shape
    static func promoteDir(_ dir: String, _ on: Bool) -> String { m.setDirectoryPromoted(dir, on); return "ok" }
    static func setCategoryStyle(_ cat: String, _ shape: String?, _ colorHex: String?, _ rough: Double?, _ metal: Double?, _ height: Double?) -> String {
        guard let category = PrimitiveCategory(rawValue: cat) else { return "unknown category \(cat)" }
        var s = m.legend.categories[category] ?? PrimitiveStyle()
        applyStyle(&s, shape: shape, colorHex: colorHex, rough: rough, metal: metal, height: height)
        m.setCategoryStyle(category, s)
        return "ok"
    }
    static func setInstanceOverride(_ id: String, _ shape: String?, _ colorHex: String?, _ rough: Double?, _ metal: Double?, _ height: Double?) -> String {
        guard !id.isEmpty else { return "no id" }
        var s = m.legend.instanceOverrides[id] ?? PrimitiveStyle()
        applyStyle(&s, shape: shape, colorHex: colorHex, rough: rough, metal: metal, height: height)
        m.setInstanceOverride(id, s)
        return "ok"
    }
    static func clearOverride(_ id: String) -> String { m.clearInstanceOverride(id); return "ok" }
    static func resetLegend() -> String { m.resetLegend(); return "ok" }
    /// Restyle a function TYPE — a kind (pure/impure/…) or a construct role (handler/reducer/…). `factory`
    /// and `component` are both; an optional `kind:` / `construct:` prefix disambiguates.
    static func setFunctionTypeStyle(_ type: String, _ shape: String?, _ colorHex: String?, _ rough: Double?, _ metal: Double?, _ height: Double?) -> String {
        let parts = type.split(separator: ":", maxSplits: 1).map(String.init)
        let scope = parts.count == 2 ? parts[0].lowercased() : ""
        let name = parts.count == 2 ? parts[1] : (parts.first ?? "")
        if scope != "construct", let kind = FunctionKind(rawValue: name) {
            var s = m.legend.functionKindStyles[kind] ?? PrimitiveStyle()
            applyStyle(&s, shape: shape, colorHex: colorHex, rough: rough, metal: metal, height: height)
            m.setFunctionKindStyle(kind, s)
            return "ok — styled function kind '\(name)'"
        }
        if scope != "kind", let con = Construct(rawValue: name), con != .plain {
            var s = m.legend.constructStyles[con] ?? PrimitiveStyle()
            applyStyle(&s, shape: shape, colorHex: colorHex, rough: rough, metal: metal, height: height)
            m.setConstructStyle(con, s)
            return "ok — styled construct role '\(name)'"
        }
        let kinds = FunctionKind.allCases.map { $0.rawValue }.joined(separator: "|")
        let cons = Construct.allCases.filter { $0 != .plain }.map { $0.rawValue }.joined(separator: "|")
        return "unknown function type '\(type)'. kinds: \(kinds); constructs: \(cons). Prefix kind:/construct: to disambiguate factory & component."
    }

    // MARK: groups (the editable overlay — explicit + rule-based; never touches the filesystem)
    static func createGroup(_ name: String, _ members: [String], _ kind: String?, _ query: String?, _ under: String?, _ imports: String?, _ color: String?) -> String {
        "created \(m.createGroup(name: name.isEmpty ? "Group" : name, members: Set(members), rule: ruleFrom(kind, query, under, imports), colorHex: color))"
    }
    static func createGroupFromSelection(_ name: String, _ color: String?) -> String {
        guard !m.selection.isEmpty else { return "selection is empty — nothing to group" }
        return "created \(m.createGroupFromSelection(name: name.isEmpty ? "Group" : name, colorHex: color))"
    }
    static func deleteGroup(_ id: String) -> String { m.deleteGroup(id); return "deleted \(id)" }
    static func renameGroup(_ id: String, _ name: String) -> String { m.renameGroup(id, name); return "ok" }
    static func addToGroup(_ id: String, _ ids: [String]) -> String { m.addToGroup(id, Set(ids)); return "ok" }
    static func removeFromGroup(_ id: String, _ ids: [String]) -> String { m.removeFromGroup(id, Set(ids)); return "ok" }
    static func listGroups() -> String {
        json(m.overlay.groups.map { g -> [String: Any] in
            var d: [String: Any] = ["id": g.id, "name": g.name, "explicitMembers": g.members.count,
                                    "effectiveMembers": m.groupMembers(g.id).count, "collapsed": g.collapsed]
            if let c = g.colorHex { d["color"] = c }
            if let r = g.rule, !r.isEmpty { d["rule"] = ruleDict(r) }
            return d
        })
    }
    static func selectGroup(_ id: String) -> String {
        let members = m.groupMembers(id)
        guard !members.isEmpty else { return "group \(id) has no resolvable members" }
        m.selection = members
        return "selected \(members.count) member(s) of \(id)"
    }
    /// Rearrange a group on the board (absolute XZ offset, world units) — relocates its files WITHOUT
    /// moving them on disk. (0,0) = home.
    static func moveGroup(_ id: String, _ dx: Double, _ dz: Double) -> String {
        m.setGroupOffset(id, dx: Float(dx), dz: Float(dz))
        return "moved \(id) → offset (\(dx), \(dz))"
    }
    /// Arrange all groups as concentric onion rings (group order = inner→outer).
    static func applyOnionLayout(_ spacing: Double?) -> String {
        m.applyOnionLayout(spacing: Float(spacing ?? 6))
        return "arranged \(m.overlay.groups.count) group(s) as concentric onion rings"
    }
    static func resetLayout() -> String { m.resetLayout(); return "layout reset to treemap" }
    /// Spread a group's members apart about its centre (absolute factor: 0 = packed, ~1 = double the
    /// spread). Declutters a dense cluster without moving files on disk.
    static func scatterGroup(_ id: String, _ amount: Double) -> String {
        m.setGroupScatter(id, Float(amount))
        return "scattered \(id) → spread factor \(m.groupScatter(id))"
    }
    private static func ruleFrom(_ kind: String?, _ query: String?, _ under: String?, _ imports: String?) -> GroupRule? {
        let r = GroupRule(kind: kind.flatMap { NodeKind(rawValue: $0) }, query: query, under: under, importsModule: imports)
        return r.isEmpty ? nil : r
    }
    private static func ruleDict(_ r: GroupRule) -> [String: Any] {
        var d: [String: Any] = [:]
        if let k = r.kind { d["kind"] = k.rawValue }
        if let q = r.query { d["query"] = q }
        if let u = r.under { d["under"] = u }
        if let i = r.importsModule { d["imports"] = i }
        return d
    }

    /// Patch the provided fields onto a (category or instance) style; omitted/unparseable fields inherit.
    private static func applyStyle(_ s: inout PrimitiveStyle, shape: String?, colorHex: String?, rough: Double?, metal: Double?, height: Double?) {
        if let shape, let sc = shapeFromName(shape) { s.shape = sc }
        if let colorHex, let c = colorFromHex(colorHex) { s.color = c }
        if let rough { s.roughness = Float(rough) }
        if let metal { s.metalness = Float(metal) }
        if let height { s.heightScale = Float(height) }
    }

    // MARK: spray (graffiti tags on file boxes)
    static func setSpray(_ path: String, _ text: String, _ color: Int?) -> String {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { m.setSpray(path, nil); return "cleared spray on \(path)" }
        let ci = max(0, min(color ?? (sprayRGB.count - 1), sprayRGB.count - 1))
        m.setSpray(path, SprayTag(text: String(t.prefix(3)), colorIndex: ci))
        return "sprayed \(path)"
    }
    static func clearSpray(_ path: String) -> String { m.setSpray(path, nil); return "cleared spray on \(path)" }

    // MARK: code edit (guarded; registered only when VERBINAL_MCP_ALLOW_EDIT is set)
    static func applyEdit(_ path: String, _ content: String) -> String {
        guard let root = m.repo?.root else { return "no repo loaded" }
        guard let url = confinedURL(root: root, path: path) else { return "path escapes the repository: \(path)" }
        do { try Data(content.utf8).write(to: url, options: .atomic) } catch { return "write failed: \(error.localizedDescription)" }
        if m.document.path == path { m.document.reloadFromDisk() }
        return "wrote \(content.utf8.count) bytes to \(path)"
    }
    static func saveFile() -> String { "\(m.document.save())" }

    // MARK: parsing helpers
    private static func shapeFromName(_ name: String) -> ShapeClass? {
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
    private static func colorFromHex(_ hex: String) -> SIMD3<Float>? {
        var s = hex.trimmingCharacters(in: .whitespaces); if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return SIMD3(Float((v >> 16) & 0xFF) / 255, Float((v >> 8) & 0xFF) / 255, Float(v & 0xFF) / 255)
    }
}
