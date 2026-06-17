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
        t += camera()
        t += navigation()
        t += capture()
        t += legend()
        t += spray()
        if ProcessInfo.processInfo.environment["VERBINAL_MCP_ALLOW_EDIT"] != nil { t += edit() }
        return t
    }

    private static func query() -> [VerbinalTool] {
        [
            tool("describe_app", "Overview of Verbinal Code and a categorized tour of these tools.", obj()) { _ in AppActions.describeApp() },
            tool("get_current_view", "The current state as JSON: open repo, selected file/function, active right-panel tab, board view mode, shape-edit mode, and camera pose (azimuth/elevation in radians, distance, orthographic).", obj()) { _ in AppActions.currentView() },
            tool("get_repo_summary", "Counts of files, functions, and imported packages in the open repo.", obj()) { _ in AppActions.repoSummary() },
            tool("list_files", "Repo-relative paths of the files on the board.", obj(["limit": num("max paths to return (default 200)")])) { a in AppActions.listFiles(int(a["limit"]) ?? 200) },
            tool("list_functions", "With `file`: that file's functions (id, name, start/end line). Without: a map of file → function count.", obj(["file": str("repo-relative file path (optional)")])) { a in AppActions.listFunctions(a["file"] as? String) },
            tool("read_file", "Return a file's source text (optionally a line range). Reads the loaded repo from disk; bounded to ~400 KB.", obj(["path": str("repo-relative file path"), "start": num("first line, 1-based (optional)"), "end": num("last line, inclusive (optional)")])) { a in AppActions.readFile(a["path"] as? String ?? "", int(a["start"]), int(a["end"])) },
        ]
    }

    private static func camera() -> [VerbinalTool] {
        [
            tool("camera_orbit", "Orbit the board camera by azimuth and elevation, in DEGREES (positive azimuth turns the view; positive elevation tilts up; elevation clamps near ±90°).", obj(["azimuth": num("degrees, e.g. 90 = quarter turn"), "elevation": num("degrees")])) { a in AppActions.orbitDegrees(dbl(a["azimuth"]) ?? 0, dbl(a["elevation"]) ?? 0) },
            tool("camera_pan", "Pan (slide) the camera target in the view plane by screen-space deltas; magnitude scales with zoom.", obj(["dx": num("rightward drag units"), "dy": num("upward drag units")])) { a in AppActions.pan(dbl(a["dx"]) ?? 0, dbl(a["dy"]) ?? 0) },
            tool("camera_zoom", "Dolly the camera. `delta` is a percent: positive zooms in (50 ≈ half the distance), negative zooms out (-100 ≈ twice as far).", obj(["delta": num("percent; + = closer, - = farther")])) { a in AppActions.zoom(dbl(a["delta"]) ?? 0) },
            tool("camera_reset", "Snap the camera back to the home framing (the F-key view).", obj()) { _ in AppActions.resetCamera() },
            tool("camera_set_projection", "Switch the camera projection: orthographic (CAD drafting view) or perspective.", obj(["orthographic": boolp("true = orthographic, false = perspective")])) { a in AppActions.setProjection((a["orthographic"] as? Bool) ?? true) },
            tool("camera_frame", "Center the camera on a board element by id (a function id, file path, \"pkg:<module>\", or \"ch:<channel>\"); keeps the current zoom.", obj(["id": str("function id / file path / pkg:… / ch:…")])) { a in AppActions.cameraFrame(a["id"] as? String ?? "") },
        ]
    }

    private static func navigation() -> [VerbinalTool] {
        [
            tool("select_function", "Select + spotlight a function by id (glows its box, focuses its links, switches the right panel to Code and scrolls to it).", obj(["id": str("function id (from list_functions)")])) { a in AppActions.selectFunction(a["id"] as? String ?? "") },
            tool("select_file", "Select a file by repo-relative path (glows its box and focuses its links).", obj(["path": str("repo-relative file path")])) { a in AppActions.selectFile(a["path"] as? String ?? "") },
            tool("clear_selection", "Clear the current selection / focus.", obj()) { _ in AppActions.clearSelection() },
            tool("open_file", "Open a file in the right-panel Code tab.", obj(["path": str("repo-relative file path")])) { a in AppActions.openFile(a["path"] as? String ?? "") },
            tool("set_view_mode", "Set the board granularity: 'function' (each function is a glyph) or 'file' (each file is one box).", obj(["mode": str("function | file")])) { a in AppActions.setViewMode(a["mode"] as? String ?? "function") },
            tool("set_panel_tab", "Switch the right panel tab.", obj(["tab": str("files | code | legend")])) { a in AppActions.setTab(a["tab"] as? String ?? "files") },
            tool("show_info", "Show a translucent info banner over the board (e.g. to annotate what you're showing).", obj(["text": str("banner text (up to ~3 lines)")])) { a in AppActions.showInfo(a["text"] as? String ?? "") },
            tool("hide_info", "Hide the info banner.", obj()) { _ in AppActions.hideInfo() },
            tool("load_repo", "Load a git repository by absolute path (replaces the current board). The path must be readable; in the sandboxed App Store build, open it once via File ▸ Open Folder to grant access.", obj(["path": str("absolute path to a repo (or any folder inside it)")])) { a in AppActions.loadRepo(a["path"] as? String ?? "") },
        ]
    }

    private static func capture() -> [VerbinalTool] {
        [
            imageTool("capture_scene", "Render the current 3D board (current camera pose, selection, and legend) to a PNG and return it inline as an image. Optionally also saves the PNG to disk.", obj(["width": num("pixels, 16–4096 (default 1600)"), "height": num("pixels, 16–4096 (default 1100)"), "path": str("optional absolute path to also save the PNG")])) { a in AppActions.captureScene(int(a["width"]) ?? 1600, int(a["height"]) ?? 1100, a["path"] as? String) },
        ]
    }

    private static func legend() -> [VerbinalTool] {
        [
            tool("promote_directory", "Show or hide a top-level directory as a raised 3D module platform that its files sit on.", obj(["dir": str("top-level directory path"), "promoted": boolp("true = show as a 3D module slab, false = hide")])) { a in AppActions.promoteDir(a["dir"] as? String ?? "", (a["promoted"] as? Bool) ?? true) },
            tool("set_category_style", "Restyle a whole primitive category. Any omitted field is left unchanged; this overrides the built-in look for every instance of the category.", obj(["category": str("function | file | module | package"), "shape": str("box | panel | capped | cylinder | frustum | capsule (optional)"), "colorHex": str("#RRGGBB (optional)"), "roughness": num("0..1 (optional)"), "metalness": num("0..1 (optional)"), "height": num("height multiplier, ~0.3..2.5 (optional)")])) { a in AppActions.setCategoryStyle(a["category"] as? String ?? "", a["shape"] as? String, a["colorHex"] as? String, dbl(a["roughness"]), dbl(a["metalness"]), dbl(a["height"])) },
            tool("set_instance_override", "Restyle a single board element by id, overriding its category. Same fields as set_category_style; omitted fields inherit.", obj(["id": str("function id / file path / pkg:<module>"), "shape": str("box | panel | capped | cylinder | frustum | capsule (optional)"), "colorHex": str("#RRGGBB (optional)"), "roughness": num("0..1 (optional)"), "metalness": num("0..1 (optional)"), "height": num("height multiplier (optional)")])) { a in AppActions.setInstanceOverride(a["id"] as? String ?? "", a["shape"] as? String, a["colorHex"] as? String, dbl(a["roughness"]), dbl(a["metalness"]), dbl(a["height"])) },
            tool("clear_override", "Remove a single element's per-instance override so it returns to its category / built-in style.", obj(["id": str("function id / file path / pkg:<module>")])) { a in AppActions.clearOverride(a["id"] as? String ?? "") },
            tool("reset_legend", "Reset the whole shape legend (all category styles, instance overrides, and promoted directories) to defaults.", obj()) { _ in AppActions.resetLegend() },
        ]
    }

    private static func spray() -> [VerbinalTool] {
        [
            tool("set_spray", "Paint a short graffiti tag on a file's box. Palette index: 0 red, 1 orange, 2 yellow, 3 green, 4 cyan, 5 pink, 6 white.", obj(["path": str("repo-relative file path"), "text": str("up to 3 characters"), "color": num("palette index 0..6 (default 6 = white)")])) { a in AppActions.setSpray(a["path"] as? String ?? "", a["text"] as? String ?? "", int(a["color"])) },
            tool("clear_spray", "Remove the graffiti tag from a file's box.", obj(["path": str("repo-relative file path")])) { a in AppActions.clearSpray(a["path"] as? String ?? "") },
        ]
    }

    private static func edit() -> [VerbinalTool] {
        [
            tool("apply_edit", "GUARDED: overwrite a repo file's full content on disk.", obj(["path": str("repo-relative file path"), "content": str("new full file content")])) { a in AppActions.applyEdit(a["path"] as? String ?? "", a["content"] as? String ?? "") },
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
    private static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
    private static func num(_ d: String) -> [String: Any] { ["type": "number", "description": d] }
    private static func boolp(_ d: String) -> [String: Any] { ["type": "boolean", "description": d] }
    private static func int(_ v: Any?) -> Int? { (v as? Int) ?? (v as? Double).map(Int.init) ?? (v as? String).flatMap { Int($0) } }
    private static func dbl(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map(Double.init) ?? (v as? String).flatMap { Double($0) } }
}
