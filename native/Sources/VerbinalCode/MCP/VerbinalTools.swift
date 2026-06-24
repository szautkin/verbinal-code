import Foundation

/// The verbinal MCP tool set. Query / camera / selection / navigation / legend / spray / capture are
/// always available; the code-editing tools (the only disk-writing surface) are opt-in via the
/// VERBINAL_MCP_ALLOW_EDIT environment variable. Every tool and parameter carries a description; the
/// protocol-level overview is `MCPServer.instructions` (sent at `initialize`) + the `describe_app` tool.
enum VerbinalTools {
    // Built in small per-category chunks: a single ~27-element literal of tools (closures + nested
    // schema dictionaries) overwhelms Swift's expression type-checker.
    static func all() -> [VerbinalTool] {
        var t: [VerbinalTool] = []
        t += query()
        t += structure()
        t += camera()
        t += navigation()
        t += capture()
        t += legend()
        t += group()
        t += history()
        t += spray()
        t += notes()
        t += diagnostics()
        t += grammar()
        t += projects()
        if ProcessInfo.processInfo.environment["VERBINAL_MCP_ALLOW_EDIT"] != nil { t += edit() }
        return t
    }

    /// Note-comments attached to code nodes — part of the project's persistent MetaRepo (the "git 3.0"
    /// layer): they survive reopen and never touch the source files. Always available (read + annotate).
    private static func notes() -> [VerbinalTool] {
        [
            tool("add_note", "Attach a persistent note-comment to a code node by canonical NodeID (file:… / fn:… / dir:… / pkg:… / ch:…). Lives in the project's MetaRepo, survives reopen, never edits source. Returns the note id.",
                 obj(["target": str("canonical NodeID to annotate"), "body": str("the note text"),
                      "author": str("who is noting (optional; defaults to 'agent')")], required: ["target", "body"]))
                { a in AppActions.addNote(a["target"] as? String ?? "", a["body"] as? String ?? "", a["author"] as? String) },
            tool("list_notes", "List note-comments — all of them, or only those on one node when `target` is given. Returns id/target/body/author per note.",
                 obj(["target": str("canonical NodeID to filter by (optional)")]))
                { a in AppActions.listNotes(a["target"] as? String) },
            tool("update_note", "Replace a note's body by its id.",
                 obj(["id": str("note id"), "body": str("the new text")], required: ["id", "body"]))
                { a in AppActions.updateNote(a["id"] as? String ?? "", a["body"] as? String ?? "") },
            tool("delete_note", "Delete a note-comment by its id.",
                 obj(["id": str("note id")], required: ["id"]))
                { a in AppActions.deleteNote(a["id"] as? String ?? "") },
        ]
    }

    /// Analysis overlays from the shape grammar (arc-dec/repo-to-3d-shape-grammar.md §6.2/§7) — heuristic
    /// signal over the call graph, surfaced for review.
    private static func diagnostics() -> [VerbinalTool] {
        [
            tool("find_cycles", "Find dependency cycles in the open repo: strongly-connected clusters of the call graph, at file level (files that mutually depend via cross-file calls) and function level (mutual recursion). Returns the cyclic groups + counts; a clean repo returns empty lists. Heuristic (call edges are name-matched).", obj())
                { _ in AppActions.findCycles() },
            tool("highlight_cycles", "Toggle the dependency-cycle overlay on the 3D board: when on, files in a call-graph cycle are outlined in magenta (and it tracks live edits). Returns how many files are outlined.", obj(["on": boolp("true to highlight cycles, false to clear")]))
                { a in AppActions.setHighlightCycles(a["on"] as? Bool ?? true) },
        ]
    }

    /// Shape grammar: the construct classification that drives each function's shape (arc-dec/repo-to-3d-
    /// shape-grammar.md §3–4). Read the recovered role, or pin one.
    private static func grammar() -> [VerbinalTool] {
        [
            tool("classify_node", "Recover a function's architectural role under the shape grammar: its construct + confidence + the shape it maps to. Pass a canonical fn: id or a raw function id.", obj(["node": str("function NodeID")], required: ["node"]))
                { a in AppActions.classifyNode(a["node"] as? String ?? "") },
            tool("set_construct", "Pin a function to an architectural construct, locking its shape (overrides the auto-classification; persists with the project). Constructs: reducer, valueObject, factory, entity, useCase, port, adapter, handler, entryPoint, godObject, isr, eventLog, actor, component, plain.", obj(["node": str("function NodeID"), "construct": str("construct name")], required: ["node", "construct"]))
                { a in AppActions.setConstruct(a["node"] as? String ?? "", a["construct"] as? String ?? "") },
            tool("list_paradigms", "The detected architectural paradigm of each top-level module (the grammar's hue channel): onion / mvu / otp / realtime / dataflow / neutral. Heuristic from the module's construct mix + folder/import idioms.", obj())
                { _ in AppActions.listParadigms() },
            tool("set_paradigm_hue", "Toggle the paradigm-hue tint: when on, each function is colored by its module's detected paradigm instead of its kind color (hue = paradigm). Persisted.", obj(["on": boolp("true = tint by paradigm, false = kind colors")]))
                { a in AppActions.setParadigmHue((a["on"] as? Bool) ?? true) },
        ]
    }

    /// The per-repo MetaRepo projects (the "git 3.0" workspace): one project per repo ever opened.
    private static func projects() -> [VerbinalTool] {
        [
            tool("list_projects", "List the MetaRepo projects — one per repository ever opened. Returns id / name / repoRoot and which is current, most-recently-opened first.", obj())
                { _ in AppActions.listProjects() },
            tool("get_current_project", "The current project (the open repo's MetaRepo): id / name / repoRoot, or open=false when no repo is open.", obj())
                { _ in AppActions.currentProject() },
            tool("open_project", "Switch to a project by id (loads its repo). Use list_projects to get the ids.", obj(["id": str("project id")], required: ["id"]))
                { a in AppActions.openProject(a["id"] as? String ?? "") },
        ]
    }

    private static func query() -> [VerbinalTool] {
        [
            tool("describe_app", "Overview of Verbinal Code and a categorized tour of these tools.", obj()) { _ in AppActions.describeApp() },
            tool("get_current_view", "The current state as JSON: open repo, selected file/function, active right-panel tab, board view mode, shape-edit mode, and camera pose (azimuthDeg/elevationDeg in DEGREES — matching camera_orbit — plus distance, orthographic).", obj()) { _ in AppActions.currentView() },
            tool("get_repo_summary", "Counts of files, functions, and imported packages in the open repo.", obj()) { _ in AppActions.repoSummary() },
            tool("list_files", "Repo-relative paths of the files on the board.", obj(["limit": num("max paths to return (default 200)")])) { a in AppActions.listFiles(int(a["limit"]) ?? 200) },
            tool("list_functions", "With `file`: that file's functions (id, name, start/end line). Without: a map of file → function count.", obj(["file": str("repo-relative file path (optional)")])) { a in AppActions.listFunctions(a["file"] as? String) },
            tool("read_file", "Return a file's source text (optionally a line range). Reads the loaded repo from disk; bounded to ~400 KB.", obj(["path": str("repo-relative file path"), "start": num("first line, 1-based (optional)"), "end": num("last line, inclusive (optional)")], required: ["path"])) { a in AppActions.readFile(a["path"] as? String ?? "", int(a["start"]), int(a["end"])) },
        ]
    }

    private static func structure() -> [VerbinalTool] {
        [
            tool("get_structure", "Bounded nested structure tree (folders → files → functions) from a node id or the repo roots, to `depth` levels. Collapsed nodes report childCount; capped for big repos. Canonical NodeIDs: dir:<path> / file:<path> / fn:<id> / pkg:<module> / ch:<channel>.", obj(["scope": str("root NodeID to start from (optional; default = repo roots)"), "depth": num("levels to expand (default 2, max 8)")])) { a in AppActions.getStructure(a["scope"] as? String, int(a["depth"]) ?? 2) },
            tool("get_node", "One node by canonical id: kind / name / loc / path, child ids, and its dependency edges (imports/calls/external), in and out.", obj(["id": str("canonical NodeID (dir:/file:/fn:/pkg:/ch:)")], required: ["id"])) { a in AppActions.getNode(a["id"] as? String ?? "") },
            tool("find_nodes", "Search the structure graph; combine any filters. Returns up to `limit` matches + the total found.", obj(["kind": str("folder|file|function|module|channel (optional)"), "query": str("case-insensitive substring on name/path (optional)"), "under": str("repo-relative path prefix (optional)"), "imports": str("module name → the files that import it (optional)"), "limit": num("max matches (default 50, max 500)")])) { a in AppActions.findNodes(a["kind"] as? String, a["query"] as? String, a["under"] as? String, a["imports"] as? String, int(a["limit"]) ?? 50) },
            tool("get_dependencies", "Dependency edges (imports / calls / external — not structural containment) touching a node, with neighbor name/path + weight.", obj(["id": str("canonical NodeID"), "direction": str("out | in | both (default both)")], required: ["id"])) { a in AppActions.getDependencies(a["id"] as? String ?? "", a["direction"] as? String ?? "both") },
            tool("select_node", "Select/spotlight any element by canonical NodeID (bridges find_nodes → selection). file:/fn: select + focus; pkg:/ch: focus their links.", obj(["id": str("canonical NodeID (file:/fn:/pkg:/ch:)")], required: ["id"])) { a in AppActions.selectNode(a["id"] as? String ?? "") },
        ]
    }

    private static func camera() -> [VerbinalTool] {
        [
            tool("camera_orbit", "Orbit the board camera by azimuth and elevation, in DEGREES (positive azimuth turns the view; positive elevation tilts up; elevation clamps near ±90°).", obj(["azimuth": num("degrees, e.g. 90 = quarter turn"), "elevation": num("degrees")])) { a in AppActions.orbitDegrees(dbl(a["azimuth"]) ?? 0, dbl(a["elevation"]) ?? 0) },
            tool("camera_pan", "Pan (slide) the camera target in the view plane by screen-space deltas; magnitude scales with zoom.", obj(["dx": num("rightward drag units"), "dy": num("upward drag units")])) { a in AppActions.pan(dbl(a["dx"]) ?? 0, dbl(a["dy"]) ?? 0) },
            tool("camera_zoom", "Dolly the camera. `delta` is a percent: positive zooms in (50 ≈ half the distance), negative zooms out (-100 ≈ twice as far).", obj(["delta": num("percent; + = closer, - = farther")])) { a in AppActions.zoom(dbl(a["delta"]) ?? 0) },
            tool("camera_reset", "Snap the camera back to the home framing (the F-key view).", obj()) { _ in AppActions.resetCamera() },
            tool("camera_set_projection", "Switch the camera projection: orthographic (CAD drafting view) or perspective.", obj(["orthographic": boolp("true = orthographic, false = perspective")])) { a in AppActions.setProjection((a["orthographic"] as? Bool) ?? true) },
            tool("camera_frame", "Center the camera on a board element by id (a function id, file path, \"pkg:<module>\", or \"ch:<channel>\"); keeps the current zoom.", obj(["id": str("function id / file path / pkg:… / ch:…")], required: ["id"])) { a in AppActions.cameraFrame(a["id"] as? String ?? "") },
        ]
    }

    private static func navigation() -> [VerbinalTool] {
        [
            tool("select_function", "Select + spotlight a function by id (glows its box, focuses its links, switches the right panel to Code and scrolls to it).", obj(["id": str("function id (from list_functions)")], required: ["id"])) { a in AppActions.selectFunction(a["id"] as? String ?? "") },
            tool("select_file", "Select a file by repo-relative path (glows its box and focuses its links).", obj(["path": str("repo-relative file path")], required: ["path"])) { a in AppActions.selectFile(a["path"] as? String ?? "") },
            tool("clear_selection", "Clear the current selection / focus.", obj()) { _ in AppActions.clearSelection() },
            tool("select_nodes", "Select many elements at once by canonical NodeID (multi-glow) — replaces the current selection. Pairs with find_nodes.", obj(["ids": ["type": "array", "items": ["type": "string"], "description": "canonical NodeIDs (file:/fn:/pkg:/ch:)"]])) { a in AppActions.selectNodes((a["ids"] as? [String]) ?? []) },
            tool("open_file", "Open a file in the right-panel Code tab.", obj(["path": str("repo-relative file path")], required: ["path"])) { a in AppActions.openFile(a["path"] as? String ?? "") },
            tool("set_view_mode", "Set the board granularity: 'function' (each function is a glyph) or 'file' (each file is one box).", obj(["mode": str("function | file")])) { a in AppActions.setViewMode(a["mode"] as? String ?? "function") },
            tool("set_panel_tab", "Switch the right panel tab.", obj(["tab": str("files | code | legend")])) { a in AppActions.setTab(a["tab"] as? String ?? "files") },
            tool("show_info", "Show a translucent info banner over the board (e.g. to annotate what you're showing).", obj(["text": str("banner text (up to ~3 lines)")], required: ["text"])) { a in AppActions.showInfo(a["text"] as? String ?? "") },
            tool("hide_info", "Hide the info banner.", obj()) { _ in AppActions.hideInfo() },
            tool("set_link_visibility", "Declutter the board by showing/hiding links. kind: imports | calls | external | all (all = global on/off).", obj(["kind": str("imports | calls | external | all"), "visible": boolp("true = show, false = hide")])) { a in AppActions.setLinkVisibility(a["kind"] as? String ?? "all", (a["visible"] as? Bool) ?? true) },
            tool("set_tier_visibility", "Show/hide a spatial tier — sky (channels/beams), surface (files/functions/calls), or underground (packages/imports). A hidden tier isn't drawn or selectable.", obj(["tier": str("sky | surface | underground"), "visible": boolp("true = show, false = hide")], required: ["tier"])) { a in AppActions.setTierVisibility(a["tier"] as? String ?? "", (a["visible"] as? Bool) ?? true) },
            tool("set_view_3d", "Toggle the 3D angled view (on) vs a top-down flat 2D view (off).", obj(["on": boolp("true = 3D, false = top-down")])) { a in AppActions.set3D((a["on"] as? Bool) ?? true) },
            tool("set_watch", "Turn the live repo watcher on/off. When on, the board rebuilds automatically when files change on disk from any app (editor save, git checkout, formatter) — incrementally, only re-parsing what changed. Persisted; on by default.", obj(["on": boolp("true = watch for changes, false = stop")])) { a in AppActions.setWatch((a["on"] as? Bool) ?? true) },
            tool("set_people", "Turn the playful 'little developer' minifigs on/off. When on, a watcher-detected change pops a tiny developer (holding a glowing laptop) in at each changed file for a few seconds — ~1 per 5 changed files. Purely cosmetic; persisted; on by default.", obj(["on": boolp("true = show the little developers, false = hide")])) { a in AppActions.setPeople((a["on"] as? Bool) ?? true) },
            tool("set_plates", "Toggle spatial 'plates': when on, files are separated into per-module plates packed in a grid — the 3D scene becomes many distinct regions instead of one board (the file boxes relocate; nothing on disk moves). Layout-only; persisted.", obj(["on": boolp("true = separate into per-module plates, false = single board")])) { a in AppActions.setPlates((a["on"] as? Bool) ?? true) },
            tool("set_galaxy", "Toggle the Volatility Galaxy layout: modules are placed on concentric rings by volatility band — pure/stable code in the inner core, I/O-heavy code on the outer edge. A layout mode (wins over plates); persisted.", obj(["on": boolp("true = galaxy layout, false = off")])) { a in AppActions.setGalaxy((a["on"] as? Bool) ?? true) },
            tool("set_noise_display", "How CodeWorld sizes low-signal files (lockfiles, generated code, minified bundles, sourcemaps) — huge by line count but meaningless in the map: 'shrunk' (default — capped small so they don't dwarf real code), 'real' (true LOC-based size), or 'hidden' (removed from the board; still listed in the Files panel). Persisted.", obj(["mode": str("shrunk | real | hidden")])) { a in AppActions.setNoiseDisplay(a["mode"] as? String ?? "shrunk") },
            tool("set_background", "CodeWorld backdrop the board floats in: 'studio' (clean blue, default), 'light' (bright showroom), 'dark' (deep space), or 'neutral' (even grey). Sets sky gradient + ambient + fog. Persisted.", obj(["style": str("studio | light | dark | neutral")])) { a in AppActions.setBackground(a["style"] as? String ?? "studio") },
            tool("set_material", "Surface finish for the board's solids: 'matte' (default, flat clean), 'satin' (soft sheen), or 'glossy' (wet product-render highlights). Persisted.", obj(["finish": str("matte | satin | glossy")])) { a in AppActions.setMaterial(a["finish"] as? String ?? "matte") },
            tool("set_lighting", "Scene key light: 'headlight' (default — rides the camera, so the face you're looking at is always lit; best for inspection), 'studio' (a fixed raking key, more dramatic shadows), or 'flat' (directional light OFF — even, shadowless, everything uniformly visible). Persisted.", obj(["mode": str("headlight | studio | flat")])) { a in AppActions.setLighting(a["mode"] as? String ?? "headlight") },
            tool("set_light_param", "Adjust a scene light value (all live + persisted, also in the Lights panel): 'key' (key brightness 0–7), 'ambient' (fill 0–3), 'glow' (emissive bloom of beacons + devnion screens, 0–1.5; set 0 to remove all light blobs), 'azimuth' (studio key compass position 0–360°), 'elevation' (studio key height 5–88°).", obj(["param": str("key | ambient | glow | azimuth | elevation"), "value": num("the new value")], required: ["param"])) { a in AppActions.setLightParam(a["param"] as? String ?? "", dbl(a["value"]) ?? 0) },
            tool("set_plate_shape", "The base shape of a module's plate foundation: 'rect' (default), 'circle', or 'octagon'. Round plates pack their files into a disc to fit the shape. With `module` (a top-level directory — see list_files) it shapes ONLY that plate; without it, sets the default for every plate that has no per-plate override. Persisted.", obj(["shape": str("rect | circle | octagon"), "module": str("top-level module / directory — optional; omit to set the default for all plates")])) { a in AppActions.setPlateShape(a["shape"] as? String ?? "rect", module: a["module"] as? String) },
            tool("move_plate", "Nudge a module's plate in 3D, layered on the auto plate/galaxy layout: dx/dz slide it on the ground, dy lifts it. `module` is a top-level directory (see list_files). Persisted; reset_plates clears all.", obj(["module": str("top-level module / directory"), "dx": num("ground X nudge (optional)"), "dz": num("ground Z nudge (optional)"), "dy": num("elevation nudge (optional)")], required: ["module"])) { a in AppActions.movePlate(a["module"] as? String ?? "", dbl(a["dx"]) ?? 0, dbl(a["dz"]) ?? 0, dbl(a["dy"]) ?? 0) },
            tool("reset_plates", "Clear all manual plate moves + spins — back to the auto plate/galaxy layout.", obj()) { _ in AppActions.resetPlates() },
            tool("reanalyze", "Force a fresh analysis of the current repo: re-extract functions / imports / call-graph from source, ignoring the persisted snapshot cache. Use when the board shows stale or wrong functions (e.g. a function on a line that isn't a function) after the source changed or the analyzer was updated.", obj()) { _ in AppActions.reanalyze() },
            tool("rotate_plate", "Tumble a module's plate (its whole column — boxes, slab, tiers, sky beacons, underground packages — turns together), layered on the auto layout. `degrees` spins about the vertical axis (the classic turntable); optional `pitch_degrees` tips it forward/back and `roll_degrees` rolls it sideways — together they reach any 3-axis orientation. `module` is a top-level directory. Persisted; reset_plates clears.", obj(["module": str("top-level module / directory"), "degrees": num("yaw / vertical-axis spin in degrees (+/-)"), "pitch_degrees": num("tip forward/back in degrees (optional)"), "roll_degrees": num("roll sideways in degrees (optional)")], required: ["module"])) { a in AppActions.rotatePlate(a["module"] as? String ?? "", dbl(a["degrees"]) ?? 0, pitch: dbl(a["pitch_degrees"]) ?? 0, roll: dbl(a["roll_degrees"]) ?? 0) },
            tool("focus_plate", "Select/focus a module's plate: it pops, the others dim & desaturate, and the camera re-centres its orbit on it. Pass an empty module to deselect (restore all). Needs a plate/galaxy layout active.", obj(["module": str("top-level module / directory; empty = deselect")])) { a in AppActions.focusPlate(a["module"] as? String ?? "") },
            tool("load_repo", "Load a git repository by absolute path (replaces the current board). The path must be readable; in the sandboxed App Store build, open it once via File ▸ Open Folder to grant access.", obj(["path": str("absolute path to a repo (or any folder inside it)")], required: ["path"])) { a in AppActions.loadRepo(a["path"] as? String ?? "") },
        ]
    }

    private static func capture() -> [VerbinalTool] {
        [
            imageTool("capture_scene", "Render the current 3D board (current camera pose, selection, and legend) to a PNG and return it inline as an image. Optionally also saves the PNG to disk.", obj(["width": num("pixels, 16–4096 (default 1600)"), "height": num("pixels, 16–4096 (default 1100)"), "path": str("optional repo-relative path to also save the PNG inside the open repo")])) { a in AppActions.captureScene(int(a["width"]) ?? 1600, int(a["height"]) ?? 1100, a["path"] as? String) },
        ]
    }

    private static func legend() -> [VerbinalTool] {
        [
            tool("promote_directory", "Show or hide a top-level directory as a raised 3D module platform that its files sit on.", obj(["dir": str("top-level directory path"), "promoted": boolp("true = show as a 3D module slab, false = hide")], required: ["dir"])) { a in AppActions.promoteDir(a["dir"] as? String ?? "", (a["promoted"] as? Bool) ?? true) },
            tool("set_category_style", "Restyle a whole primitive category. Any omitted field is left unchanged; this overrides the built-in look for every instance of the category.", obj(["category": str("function | file | module | package"), "shape": str("box | panel | capped | cylinder | frustum | capsule (optional)"), "colorHex": str("#RRGGBB (optional)"), "roughness": num("0..1 (optional)"), "metalness": num("0..1 (optional)"), "height": num("height multiplier, ~0.3..2.5 (optional)")], required: ["category"])) { a in AppActions.setCategoryStyle(a["category"] as? String ?? "", a["shape"] as? String, a["colorHex"] as? String, dbl(a["roughness"]), dbl(a["metalness"]), dbl(a["height"])) },
            tool("set_instance_override", "Restyle a single board element by id, overriding its category. Same fields as set_category_style; omitted fields inherit.", obj(["id": str("function id / file path / pkg:<module>"), "shape": str("box | panel | capped | cylinder | frustum | capsule (optional)"), "colorHex": str("#RRGGBB (optional)"), "roughness": num("0..1 (optional)"), "metalness": num("0..1 (optional)"), "height": num("height multiplier (optional)")], required: ["id"])) { a in AppActions.setInstanceOverride(a["id"] as? String ?? "", a["shape"] as? String, a["colorHex"] as? String, dbl(a["roughness"]), dbl(a["metalness"]), dbl(a["height"])) },
            tool("set_function_type_style", "Restyle every function of a TYPE — a kind (pure|impure|event|component|generator|factory|entry) or a construct role (reducer|valueObject|factory|entity|useCase|port|adapter|handler|entryPoint|godObject|isr|eventLog|actor|component). A tier under the function category; layered most-specific first: instance override > construct > kind > function category > built-in. `factory` and `component` are both a kind and a role — prefix `kind:` or `construct:` to choose. Omitted fields inherit.", obj(["type": str("a kind or construct role name (optionally 'kind:NAME' / 'construct:NAME')"), "shape": str("box | panel | capped | cylinder | frustum | capsule | sphere | octahedron | icosahedron | cone | pyramid | torus | strata | spiked | shard (optional)"), "colorHex": str("#RRGGBB (optional)"), "roughness": num("0..1 (optional)"), "metalness": num("0..1 (optional)"), "height": num("height multiplier (optional)")], required: ["type"])) { a in AppActions.setFunctionTypeStyle(a["type"] as? String ?? "", a["shape"] as? String, a["colorHex"] as? String, dbl(a["roughness"]), dbl(a["metalness"]), dbl(a["height"])) },
            tool("clear_override", "Remove a single element's per-instance override so it returns to its category / built-in style.", obj(["id": str("function id / file path / pkg:<module>")], required: ["id"])) { a in AppActions.clearOverride(a["id"] as? String ?? "") },
            tool("reset_legend", "Reset the whole shape legend (all category styles, instance overrides, and promoted directories) to defaults.", obj()) { _ in AppActions.resetLegend() },
        ]
    }

    private static func group() -> [VerbinalTool] {
        [
            tool("create_group", "Create a logical group — a saved overlay that NEVER moves files on disk. Members are explicit NodeIDs and/or a rule (kind/query/under/imports, mirroring find_nodes); a group may use either or both. Returns the group id.", obj(["name": str("group name"), "members": ["type": "array", "items": ["type": "string"], "description": "explicit canonical NodeIDs (optional)"], "kind": str("rule: folder|file|function|module|channel (optional)"), "query": str("rule: substring on name/path (optional)"), "under": str("rule: repo-relative path prefix (optional)"), "imports": str("rule: module name (optional)"), "color": str("#RRGGBB container tint (optional)")], required: ["name"])) { a in AppActions.createGroup(a["name"] as? String ?? "", (a["members"] as? [String]) ?? [], a["kind"] as? String, a["query"] as? String, a["under"] as? String, a["imports"] as? String, a["color"] as? String) },
            tool("create_group_from_selection", "Create a group from the currently-selected elements.", obj(["name": str("group name"), "color": str("#RRGGBB tint (optional)")], required: ["name"])) { a in AppActions.createGroupFromSelection(a["name"] as? String ?? "", a["color"] as? String) },
            tool("list_groups", "List the overlay's groups: id, name, explicit + effective member counts, rule, color, collapsed.", obj()) { _ in AppActions.listGroups() },
            tool("select_group", "Select + glow all members of a group (resolves explicit + rule members against the current graph).", obj(["id": str("group id (group:…)")], required: ["id"])) { a in AppActions.selectGroup(a["id"] as? String ?? "") },
            tool("move_group", "Rearrange a group on the board by setting its XZ offset (world units; board spans ±12) — relocates its files visually WITHOUT moving them on disk. dx,dz are absolute (0,0 = home).", obj(["id": str("group id"), "dx": num("X offset (world units)"), "dz": num("Z offset (world units)")], required: ["id"])) { a in AppActions.moveGroup(a["id"] as? String ?? "", dbl(a["dx"]) ?? 0, dbl(a["dz"]) ?? 0) },
            tool("apply_onion_layout", "Arrange ALL groups as concentric onion rings — group order is inner→outer (create domain, then application, then infrastructure). Offsets their files into rings WITHOUT moving anything on disk. reset_layout undoes it.", obj(["spacing": num("ring spacing in world units (default 6)")])) { a in AppActions.applyOnionLayout(dbl(a["spacing"])) },
            tool("reset_layout", "Clear all group rearrange offsets (back to the default treemap layout).", obj()) { _ in AppActions.resetLayout() },
            tool("scatter_group", "Spread a group's members apart, fanning them out about the group's centre to declutter a dense cluster — files are NOT moved on disk. amount is an absolute spread factor: 0 = packed (default look), ~0.5 = +50% spread, ~1 = double; clamped to 3. reset_layout undoes it.", obj(["id": str("group id (group:…)"), "amount": num("spread factor: 0 packed → ~1 double → max 3")], required: ["id"])) { a in AppActions.scatterGroup(a["id"] as? String ?? "", dbl(a["amount"]) ?? 0) },
            tool("add_to_group", "Add elements to a group by canonical NodeID.", obj(["id": str("group id"), "ids": ["type": "array", "items": ["type": "string"], "description": "canonical NodeIDs to add"]], required: ["id"])) { a in AppActions.addToGroup(a["id"] as? String ?? "", (a["ids"] as? [String]) ?? []) },
            tool("remove_from_group", "Remove elements from a group by canonical NodeID.", obj(["id": str("group id"), "ids": ["type": "array", "items": ["type": "string"], "description": "canonical NodeIDs to remove"]], required: ["id"])) { a in AppActions.removeFromGroup(a["id"] as? String ?? "", (a["ids"] as? [String]) ?? []) },
            tool("rename_group", "Rename a group.", obj(["id": str("group id"), "name": str("new name")], required: ["id", "name"])) { a in AppActions.renameGroup(a["id"] as? String ?? "", a["name"] as? String ?? "") },
            tool("delete_group", "Delete a group (does not touch files or board geometry).", obj(["id": str("group id")], required: ["id"])) { a in AppActions.deleteGroup(a["id"] as? String ?? "") },
        ]
    }

    private static func history() -> [VerbinalTool] {
        [
            tool("list_commits", "The repo's recent commits (newest first): short SHA, date, author, subject.", obj(["limit": num("max commits (default 100)")])) { a in AppActions.listCommits(int(a["limit"]) ?? 100) },
            tool("get_commit", "One commit's subject/author/date + the repo-relative paths of the files it changed.", obj(["sha": str("commit SHA (short or full)")], required: ["sha"])) { a in AppActions.getCommit(a["sha"] as? String ?? "") },
            tool("highlight_commit", "Open the History tab on a commit: list its changed files and outline the ones present on the CodeWorld board (amber).", obj(["sha": str("commit SHA (short or full)")], required: ["sha"])) { a in AppActions.highlightCommit(a["sha"] as? String ?? "") },
            tool("clear_commit_highlight", "Clear the commit selection + its affected-file outlines.", obj()) { _ in AppActions.clearCommitHighlight() },
            tool("view_repo_at_commit", "Time-travel: reconstruct the CodeWorld board as the repo was at this commit (pauses the file watcher). Use return_to_live to come back.", obj(["sha": str("commit SHA (short or full)")], required: ["sha"])) { a in AppActions.viewRepoAt(a["sha"] as? String ?? "") },
            tool("return_to_live", "Leave history time-travel and reload the live working tree (resumes the watcher).", obj()) { _ in AppActions.returnToLive() },
        ]
    }

    private static func spray() -> [VerbinalTool] {
        [
            tool("set_spray", "Paint a short graffiti tag on a file's box. Palette index: 0 red, 1 orange, 2 yellow, 3 green, 4 cyan, 5 pink, 6 white.", obj(["path": str("repo-relative file path"), "text": str("up to 3 characters"), "color": num("palette index 0..6 (default 6 = white)")], required: ["path", "text"])) { a in AppActions.setSpray(a["path"] as? String ?? "", a["text"] as? String ?? "", int(a["color"])) },
            tool("clear_spray", "Remove the graffiti tag from a file's box.", obj(["path": str("repo-relative file path")], required: ["path"])) { a in AppActions.clearSpray(a["path"] as? String ?? "") },
        ]
    }

    private static func edit() -> [VerbinalTool] {
        [
            tool("apply_edit", "GUARDED: overwrite a repo file's full content on disk.", obj(["path": str("repo-relative file path"), "content": str("new full file content")], required: ["path", "content"])) { a in AppActions.applyEdit(a["path"] as? String ?? "", a["content"] as? String ?? "") },
            tool("save_file", "GUARDED: save the currently-open editor document to disk.", obj()) { _ in AppActions.saveFile() },
        ]
    }

    // MARK: tiny JSON-Schema + tool helpers
    private static func tool(_ name: String, _ desc: String, _ schema: [String: Any], _ invoke: @escaping @MainActor ([String: Any]) -> String) -> VerbinalTool {
        VerbinalTool(name: name, description: desc, inputSchema: schema, invoke: invoke)
    }
    /// A tool whose result is rich MCP content (e.g. an image) rather than plain text.
    private static func imageTool(_ name: String, _ desc: String, _ schema: [String: Any],
                                  _ rich: @escaping @MainActor ([String: Any]) -> (content: [[String: Any]], isError: Bool)) -> VerbinalTool {
        VerbinalTool(name: name, description: desc, inputSchema: schema, invoke: { _ in "" }, rich: rich)
    }
    private static func obj(_ props: [String: Any] = [:]) -> [String: Any] { ["type": "object", "properties": props] }
    /// Same object schema, but advertising a JSON-Schema `required` array (the params whose invoke closure
    /// has NO meaningful `??` default — an empty-string sentinel still counts as required). Used by
    /// `MCPServer` to reject a `tools/call` that omits one (-32602) and surfaced verbatim in tools/list.
    private static func obj(_ props: [String: Any], required: [String]) -> [String: Any] {
        ["type": "object", "properties": props, "required": required]
    }
    private static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
    private static func num(_ d: String) -> [String: Any] { ["type": "number", "description": d] }
    private static func boolp(_ d: String) -> [String: Any] { ["type": "boolean", "description": d] }
    private static func int(_ v: Any?) -> Int? { (v as? Int) ?? (v as? Double).map(Int.init) ?? (v as? String).flatMap { Int($0) } }
    private static func dbl(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map(Double.init) ?? (v as? String).flatMap { Double($0) } }
}
