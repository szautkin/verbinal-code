import Foundation

/// The verbinal MCP tool set. Camera / selection / navigation / legend / query are always available;
/// the code-editing tools (the only disk-writing surface) are opt-in via VERBINAL_MCP_ALLOW_EDIT.
enum VerbinalTools {
    static func all() -> [VerbinalTool] {
        var t: [VerbinalTool] = [
            // query
            tool("describe_app", "Describe the app and what these tools do.", obj()) { _ in AppActions.describeApp() },
            tool("get_current_view", "Current selection, camera pose, active tab, and view mode (JSON).", obj()) { _ in AppActions.currentView() },
            tool("list_files", "List repo file paths.", obj(["limit": num("max files (default 200)")])) { a in AppActions.listFiles(int(a["limit"]) ?? 200) },
            tool("list_functions", "List functions; pass a file path for that file's functions, else counts per file.", obj(["file": str("file path (optional)")])) { a in AppActions.listFunctions(a["file"] as? String) },
            tool("get_repo_summary", "Counts of files / functions / packages.", obj()) { _ in AppActions.repoSummary() },
            // camera
            tool("camera_orbit", "Orbit the board camera by azimuth + elevation deltas.", obj(["azimuth": num("delta"), "elevation": num("delta")])) { a in AppActions.orbit(dbl(a["azimuth"]) ?? 0, dbl(a["elevation"]) ?? 0) },
            tool("camera_pan", "Pan the camera target by dx, dy.", obj(["dx": num(""), "dy": num("")])) { a in AppActions.pan(dbl(a["dx"]) ?? 0, dbl(a["dy"]) ?? 0) },
            tool("camera_zoom", "Zoom the camera (positive = in).", obj(["delta": num("")])) { a in AppActions.zoom(dbl(a["delta"]) ?? 0) },
            tool("camera_reset", "Reset the camera to the home framing.", obj()) { _ in AppActions.resetCamera() },
            tool("camera_set_projection", "Set orthographic (true) or perspective (false).", obj(["orthographic": boolp("")])) { a in AppActions.setProjection((a["orthographic"] as? Bool) ?? true) },
            // selection / navigation
            tool("select_function", "Select + spotlight a function by id (switches to the Code tab).", obj(["id": str("function id")])) { a in AppActions.selectFunction(a["id"] as? String ?? "") },
            tool("select_file", "Select a file by repo-relative path.", obj(["path": str("file path")])) { a in AppActions.selectFile(a["path"] as? String ?? "") },
            tool("clear_selection", "Clear the current selection.", obj()) { _ in AppActions.clearSelection() },
            tool("open_file", "Open a file in the Code tab.", obj(["path": str("file path")])) { a in AppActions.openFile(a["path"] as? String ?? "") },
            tool("set_view_mode", "Board granularity: 'function' or 'file'.", obj(["mode": str("function|file")])) { a in AppActions.setViewMode(a["mode"] as? String ?? "function") },
            tool("set_panel_tab", "Right panel tab: files | code | legend.", obj(["tab": str("files|code|legend")])) { a in AppActions.setTab(a["tab"] as? String ?? "files") },
            tool("show_info", "Show an info banner over the board.", obj(["text": str("text to show")])) { a in AppActions.showInfo(a["text"] as? String ?? "") },
            tool("hide_info", "Hide the info banner.", obj()) { _ in AppActions.hideInfo() },
            // legend / shape
            tool("promote_directory", "Show/hide a directory as a 3D module container.", obj(["dir": str("top-level dir"), "promoted": boolp("")])) { a in AppActions.promoteDir(a["dir"] as? String ?? "", (a["promoted"] as? Bool) ?? true) },
            tool("set_category_style", "Set a primitive category's material/color. category: function|file|module|package.", obj(["category": str("function|file|module|package"), "roughness": num("0..1"), "metalness": num("0..1"), "colorHex": str("#RRGGBB")])) { a in AppActions.setCategoryMaterial(a["category"] as? String ?? "", dbl(a["roughness"]), dbl(a["metalness"]), a["colorHex"] as? String) },
        ]
        if ProcessInfo.processInfo.environment["VERBINAL_MCP_ALLOW_EDIT"] != nil {
            t += [
                tool("apply_edit", "GUARDED: overwrite a repo file's full content on disk.", obj(["path": str("file path"), "content": str("new full content")])) { a in AppActions.applyEdit(a["path"] as? String ?? "", a["content"] as? String ?? "") },
                tool("save_file", "Save the currently-open editor document to disk.", obj()) { _ in AppActions.saveFile() },
            ]
        }
        return t
    }

    // MARK: tiny JSON-Schema helpers
    private static func tool(_ name: String, _ desc: String, _ schema: [String: Any], _ invoke: @escaping @MainActor ([String: Any]) -> String) -> VerbinalTool {
        VerbinalTool(name: name, description: desc, inputSchema: schema, invoke: invoke)
    }
    private static func obj(_ props: [String: Any] = [:]) -> [String: Any] { ["type": "object", "properties": props] }
    private static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
    private static func num(_ d: String) -> [String: Any] { ["type": "number", "description": d] }
    private static func boolp(_ d: String) -> [String: Any] { ["type": "boolean", "description": d] }
    private static func int(_ v: Any?) -> Int? { (v as? Int) ?? (v as? Double).map(Int.init) ?? (v as? String).flatMap { Int($0) } }
    private static func dbl(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map(Double.init) ?? (v as? String).flatMap { Double($0) } }
}
