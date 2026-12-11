import Foundation

/// The verbinal MCP tool set. Every tool is listed; what a CHANGE does is the person's call — each tool's class
/// (`ToolClass`) decides whether it applies at once or waits for them, and changes take a `why`. Every tool and parameter carries a description; the
/// protocol-level overview is `MCPServer.instructions` (sent at `initialize`) + the `describe_app` tool.
enum VerbinalTools {
    // Built in small per-category chunks: a single ~27-element literal of tools (closures + nested
    // schema dictionaries) overwhelms Swift's expression type-checker.
    @MainActor static func all(model: AppModel) -> [VerbinalTool] {
        let actions = AppActions(model: model)   // the injected seam every tool closure dispatches through
        var t: [VerbinalTool] = []
        t += toolMap().in("map")
        t += session().in("session")
        t += query(actions).in("repository")
        t += structure(actions).in("graph")
        t += camera(actions).in("camera")
        t += navigation(actions).in("board")
        t += showing().in("ui")
        t += activity().in("activity")
        t += aiGuide().in("guide")
        t += capture(actions).in("capture")
        t += legend(actions).in("legend")
        t += group(actions).in("groups")
        t += slabs(actions).in("slabs")
        t += blueprint(actions).in("blueprint")
        t += bases(actions).in("bases")
        t += history(actions).in("history")
        t += spray(actions).in("marks")
        t += notes(actions).in("notes")
        t += diagnostics(actions).in("analysis")
        t += grammar(actions).in("grammar")
        t += projects(actions).in("projects")
        t += edit(actions).in("edit")   // always listed: the person decides per kind (Settings ▸ AI Agent; Edit code asks by default)
        // The batch (C4) calls the tools above by their own handlers; it is never one of its own steps.
        let registry = Dictionary(t.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        t += [tool("apply_changes", "Run several layout tools IN ORDER AS ONE CHANGE — one approval, one undo step: create slabs, place them (set_island), tag them, declare dependency rules… — any architecture in one call. All or nothing: every step's arguments are checked first, and if a step fails the work goes back exactly as it was before step 1 and the answer names the step. Steps may be layout, notes & marks, and view tools; code edits, files, projects and settings are refused (they keep their own permissions). Give `why` once, for the whole batch; a step needs none.", obj([
            "steps": ["type": "array", "maxItems": 300, "description": "the calls, in order: [{tool, args}]",
                      "items": ["type": "object", "properties": ["tool": ["type": "string"], "args": ["type": "object"]], "required": ["tool"]]],
        ], required: ["steps"])) { a in actions.applyChanges(a, registry: registry) }].in("board")
        return t
    }

    /// The app's areas, in order — Verbinal's "apps": what list_apps shows and describe_app `app` opens.
    static let areas: [(key: String, title: String, summary: String)] = [
        ("map", "Finding your way", "The areas, a tool by what it does, one tool in full, and the window as the person sees it."),
        ("session", "Session", "Your session with the person: start it, read its log, follow your changes waiting in Pending."),
        ("repository", "Repository", "The open repository: overview, current view, files, functions, source text, project-wide search."),
        ("graph", "Code graph", "The canonical code graph: structure tree, nodes, dependency edges; select by id."),
        ("camera", "Camera", "Moving the view: orbit, pan, zoom, frame, fly to a node, back."),
        ("ui", "Showing the person", "What is on screen, pointing at it, hints and tours, selecting a tab or an entry, opening a section, panel or window, Settings where something is set — it shows, never presses."),
        ("guide", "AI Guide", "What the person tells every assistant: their guides (read-only tools with their instructions) and their descriptions of these tools — read them; propose a change, which always waits for the person."),
        ("activity", "Activity", "What the app is doing — the activity bar: loads and analyses, who started them, how far they got, why one failed; pause, resume, retry."),
        ("board", "Board & editor", "Selection, the Code editor (open, definitions, callers, diagnostics), panels, view modes, overlays, appearance and lights, plates, watching and reloading."),
        ("capture", "Capture", "CodeWorld as an image."),
        ("legend", "Legend", "How code looks: category styles, per-element overrides, promoted folders."),
        ("groups", "Groups", "Logical groups of elements and their arrangement on the board."),
        ("slabs", "Slabs & islands", "Your own islands (slabs), moving files between islands, where the layout is stored."),
        ("blueprint", "Blueprint", "Planning an architecture before its code: parts with a role, an intent and contracts, wired into a chain — each part a ghost on its own slab until code stands there."),
        ("bases", "Bases", "The repository split into islands: list, cluster, collapse, hide folders, focus, style."),
        ("history", "History", "Commits: list, inspect, highlight, view the repository at a commit."),
        ("marks", "Marks", "Graffiti sprays and bulk file marks."),
        ("notes", "Notes", "Persistent notes on code nodes."),
        ("analysis", "Analysis", "Huge repositories: entering islands, opening folders; dependency cycles."),
        ("grammar", "Shape grammar", "Recovered architectural roles and module paradigms."),
        ("projects", "Projects", "Every repository opened before, and switching between them."),
        ("edit", "Edit code", "Changing source files: edits, saves, renames, moving and extracting functions."),
    ]

    /// Finding your way — answered by the server, which knows every tool, its class and the person's permissions.
    @MainActor private static func toolMap() -> [VerbinalTool] {
        [
            tool("list_apps", "The app's areas — each with its key, what it covers, and how many tools it has. describe_app with `app` lists one area's tools, one line each.",
                 obj()) { _ in "list_apps is answered by the server." },
            tool("search_tools", "Find a tool by what it does: your words against every tool's name and description, best matches first (up to 15). Returns name, area, first line and a score.",
                 obj(["query": str("words describing what you want to do, e.g. \"move files island\"")], required: ["query"])) { _ in "search_tools is answered by the server." },
            tool("man", "One tool in full: its description, input schema (with `why` for a change), its class (read / view / a kind of change / removes or resets), and whether a call applies at once or waits for the person right now.",
                 obj(["tool": str("the tool's name")], required: ["tool"])) { _ in "man is answered by the server." },
            imageTool("capture_view", "The window as the person sees it — titlebar, toolbar, the board and every panel, or another of Verbinal Code's windows (Settings, Session Logs, Pending Changes, Assistant Session) — as a PNG. capture_scene renders only the 3D board, at any size; this shows the whole window, at most `maxWidth` pixels wide (default 1600).",
                      obj(["window": str("main (default) | settings | the title of an open window, e.g. \"Session Logs\""),
                           "maxWidth": ["type": "integer", "description": "largest width in pixels (default 1600)"]])) { a in
                let name = a["window"] as? String ?? "main"
                guard let window = WindowCapture.window(named: name),
                      let shot = WindowCapture.png(of: window, maxWidth: max(200, (a["maxWidth"] as? NSNumber)?.intValue ?? 1600)) else {
                    return ([["type": "text", "text": "noWindow — no open window “\(name)”. Open now: \(WindowCapture.openNames.joined(separator: ", "))."]], true)
                }
                return ([["type": "image", "data": shot.data.base64EncodedString(), "mimeType": "image/png"],
                         ["type": "text", "text": "\(window.title.isEmpty ? "main window" : window.title) — \(shot.width)×\(shot.height)"]], false)
            },
        ]
    }

    /// The assistant's session (dev_info/agent-transparency-plan.md, A2). Answered by the server's connection layer —
    /// it needs the connection and waits for the person — so this entry is its listing and schema.
    @MainActor private static func session() -> [VerbinalTool] {
        [
            tool("start_session", "Start your session with Verbinal Code — call this first: no other tool but describe_app works before it. Say who you are (`agent`, and `model` if you know it) and, in one sentence, your `purpose`. Verbinal Code asks the person, who allows the session — often with instructions for it — or declines; the call waits for their answer. Allowed, it answers `session`, the id every entry of your session's log carries, and `instructions`: the person's instructions for this session, which you must follow throughout. Call it once: when Verbinal Code restarts, your session continues while your client keeps the same `mcp` process, and a second call answers `alreadyStarted: true` without asking again. A session ends after a time without calls, set by the person; a call then fails with sessionRequired, saying why, and start_session asks the person again. Declined, it fails with sessionDeclined: ask the person in the conversation before trying again.",
                 obj(["agent": str("your name, as the person should see it, e.g. \"Claude\" (≤ 80 characters)"),
                      "model": str("your model, if you know it"),
                      "purpose": str("what you are here to do, in one sentence (≤ 300 characters)")], required: ["agent"]))
                { _ in "start_session is answered over an MCP connection: call it through Verbinal Code's `mcp` bridge." },
            tool("get_session_log", "Read your session's log — every entry Verbinal Code kept since your session started: your calls (each with its outcome and time), what changed and why, the app's decisions (with their rule in `tag`), proposals the person rejected or you withdrew, failures, and the connection coming and going. Each entry has `who` (assistant, anotherAssistant, person, app), and `call` / `proposal` links explain_log_entry follows. Filters: `only` (all | changes | decisions | failures | calls), `who`, `about` (a tool's name), `text`, `from` / `to` (ISO dates); `since` (an earlier answer's `now`) returns only what is new. Answers the person's instructions for your session too.",
                 obj(["only": str("all (default) | changes | decisions | failures | calls"),
                      "who": str("assistant | anotherAssistant | person | app"),
                      "about": str("only entries about this tool"),
                      "text": str("only entries whose sentence or why contains this"),
                      "from": str("ISO 8601 time — entries at or after it"),
                      "to": str("ISO 8601 time — entries at or before it"),
                      "since": ["type": "integer", "description": "return only entries after this token (an earlier answer's `now`)"]]))
                { _ in "get_session_log is answered over an MCP connection." },
            tool("list_proposals", "Your changes waiting for the person (Pending) and the ones they decided lately — each with its id, tool, what it would do, your why, its state (pending | applied | rejected | withdrawn) and, once applied, what it answered.",
                 obj()) { _ in "list_proposals is answered over an MCP connection." },
            tool("get_proposal", "One of your proposals by id (from a `pending` answer or list_proposals): its state, and what applying it answered.",
                 obj(["proposal": str("the proposal id")], required: ["proposal"])) { _ in "get_proposal is answered over an MCP connection." },
            tool("withdraw_proposal", "Take back one of your changes still waiting in Pending — e.g. when the conversation moved on. Fails when it is already decided.",
                 obj(["proposal": str("the proposal id")], required: ["proposal"])) { _ in "withdraw_proposal is answered over an MCP connection." },
            tool("undo_last_change", "Take back your own last change in this session — restores the layout, notes, marks or legend exactly as they were before it, and its made-by record. Refused when the work changed after it (by the person or another change — undoing would discard theirs), and for changes outside the authored work (code edits: the editor or git; projects; settings). A change of the kind “Remove what an assistant made” — never the person's own.",
                 obj()) { _ in "undo_last_change is answered over an MCP connection." },
            tool("list_events", "Poll what you may be waiting on. Pass `since_token` (an earlier answer's `nextToken`) for only what is newer; `expired: true` means your token is older than the 500 kept — start again from \"\". Kinds: proposalArrived (your change waits in Pending), proposalApplied (`appliedBy`: person — from Pending — or autoApply — at once), proposalRejected, proposalWithdrawn, proposalFailed (each with `proposalID`, `proposalKind`, `tool`); hintsDismissed (the last hint of a set you showed went: `hintSet`, `how` — closed, timedOut, escape, screenChanged, elementGone, windowClosed, cleared, replaced — so a tour can wait on the person's reading); sessionEnded (`why`); and the app's — repoOpened, repoClosed, repoFailed, filesChanged, personSaved, overlayFileChanged, marksFileChanged (with its `line`).",
                 obj(["since_token": str("Token from a previous answer; empty or absent reads from the start of what is kept.")])) { _ in "list_events is answered over an MCP connection." },
            tool("explain_log_entry", "One entry of your session's log in full — its links, its code and what it means (`meaning`), and the entries it came from (`causes`) and led to (`effects`): the call that held a change, the person's answer, the change itself.",
                 obj(["token": ["type": "integer", "description": "the entry's token, from get_session_log"]], required: ["token"])) { _ in "explain_log_entry is answered over an MCP connection." },
            tool("export_session_log", "Write your session's log to a file — text (as the Session Logs window exports it) or JSON Lines — and answer its path (in Verbinal Code's own container).",
                 obj(["format": str("text (default) | jsonl")])) { _ in "export_session_log is answered over an MCP connection." },
            tool("delete_session_logs", "Delete session logs — by id (`sessions`, from list_session_logs) or every closed one (`allClosed`). Never an open session's. The person's record, so a change of the kind “Remove notes, marks, groups, slabs and logs”.",
                 obj(["sessions": ["type": "array", "items": ["type": "string"], "description": "session ids to delete"],
                      "allClosed": ["type": "boolean", "description": "delete every closed session's log"]])) { _ in "delete_session_logs is answered over an MCP connection." },
            tool("list_session_logs", "List the session logs kept on this Mac (newest first, up to 100): each session's assistant, purpose, client, when it opened and was last active, its calls, changes and failures, whether it is still open, how it ended, and which one is yours.",
                 obj())
                { _ in "list_session_logs is answered over an MCP connection." },
        ]
    }

    /// Note-comments attached to code nodes — part of the project's persistent MetaRepo (the "git 3.0"
    /// layer): they survive reopen and never touch the source files. Always available (read + annotate).
    @MainActor private static func notes(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("add_note", "Attach a persistent note-comment to a code node by canonical NodeID (file:… / fn:… / dir:… / pkg:… / ch:…). Lives in the project's MetaRepo, survives reopen, never edits source. Returns the note id.",
                 obj(["target": str("canonical NodeID to annotate"), "body": str("the note text"),
                      "author": str("who is noting (optional; defaults to 'agent')")], required: ["target", "body"]))
                { a in actions.addNote(a["target"] as? String ?? "", a["body"] as? String ?? "", a["author"] as? String) },
            tool("list_notes", "List note-comments — all of them, or only those on one node when `target` is given. Returns id/target/body/author per note.",
                 obj(["target": str("canonical NodeID to filter by (optional)")]))
                { a in actions.listNotes(a["target"] as? String) },
            tool("update_note", "Replace a note's body by its id.",
                 obj(["id": str("note id"), "body": str("the new text")], required: ["id", "body"]))
                { a in actions.updateNote(a["id"] as? String ?? "", a["body"] as? String ?? "") },
            tool("delete_note", "Delete a note-comment by its id.",
                 obj(["id": str("note id")], required: ["id"]))
                { a in actions.deleteNote(a["id"] as? String ?? "") },
        ]
    }

    /// Analysis overlays from the shape grammar (arc-dec/repo-to-3d-shape-grammar.md §6.2/§7) — heuristic
    /// signal over the call graph, surfaced for review.
    @MainActor private static func diagnostics(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("enter_island", "In a repo past \(Analyzer.maxCallGraphFiles.formatted()) files (whole-repo call graph off): ENTER one island — expand it and build its own call graph (its functions resolved against each other only; calls leaving the island are not linked). Builds off the main thread; find_callers then answers within it. An island that is itself past the limit is OPENED instead: it becomes islands of its sub-folders (folder → island, recursively — list_bases shows them; close_folder merges back), and one of those can be entered. Smaller repos infer their islands from coupling and never split this way.", obj(["island": str("island id as list_bases returns it (base:… / slab:…)")], required: ["island"]))
                { a in actions.enterIsland(a["island"] as? String ?? "") },
            tool("close_folder", "Large repos: close a folder that enter_island OPENED into islands of its sub-folders (and any folder opened inside it) — back into one island.", obj(["folder": str("the opened folder path, or its island id (base:…)")], required: ["folder"]))
                { a in actions.closeFolder(a["folder"] as? String ?? "") },
            tool("find_cycles", "Find dependency cycles in the open repo: strongly-connected clusters of the call graph, at file level (files that mutually depend via cross-file calls) and function level (mutual recursion). Returns the cyclic groups + counts; a clean repo returns empty lists. Heuristic (call edges are name-matched). Past \(Analyzer.maxCallGraphFiles.formatted()) files the call graph is not built — the reply then says so in plain text rather than returning empty lists.", obj())
                { _ in actions.findCycles() },
            tool("highlight_cycles", "Toggle the dependency-cycle overlay on the 3D board: when on, files in a call-graph cycle are outlined in magenta (and it tracks live edits). Returns how many files are outlined (or, past \(Analyzer.maxCallGraphFiles.formatted()) files, that the call graph is off).", obj(["on": boolp("true to highlight cycles, false to clear")]))
                { a in actions.setHighlightCycles(a["on"] as? Bool ?? true) },
        ]
    }

    /// Shape grammar: the construct classification that drives each function's shape (arc-dec/repo-to-3d-
    /// shape-grammar.md §3–4). Read the recovered role, or pin one.
    @MainActor private static func grammar(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("classify_node", "Recover a function's architectural role under the shape grammar: its construct + confidence + the shape it maps to. Pass a canonical fn: id or a raw function id.", obj(["node": str("function NodeID")], required: ["node"]))
                { a in actions.classifyNode(a["node"] as? String ?? "") },
            tool("set_construct", "Pin a function to an architectural construct, locking its shape (overrides the auto-classification; persists with the project). Constructs: reducer, valueObject, factory, entity, useCase, port, adapter, handler, entryPoint, godObject, isr, eventLog, actor, component, plain.", obj(["node": str("function NodeID"), "construct": str("construct name")], required: ["node", "construct"]))
                { a in actions.setConstruct(a["node"] as? String ?? "", a["construct"] as? String ?? "") },
            tool("list_paradigms", "The detected architectural paradigm of each top-level module (the grammar's hue channel): onion / mvu / otp / realtime / dataflow / neutral. Heuristic from the module's construct mix + folder/import idioms.", obj())
                { _ in actions.listParadigms() },
            tool("set_paradigm_hue", "Toggle the paradigm-hue tint: when on, each function is colored by its module's detected paradigm instead of its kind color (hue = paradigm). Persisted.", obj(["on": boolp("true = tint by paradigm, false = kind colors")]))
                { a in actions.setParadigmHue((a["on"] as? Bool) ?? true) },
        ]
    }

    /// The per-repo MetaRepo projects (the "git 3.0" workspace): one project per repo ever opened.
    @MainActor private static func projects(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("list_projects", "List the MetaRepo projects — one per repository ever opened. Returns id / name / repoRoot and which is current, most-recently-opened first.", obj())
                { _ in actions.listProjects() },
            tool("get_current_project", "The current project (the open repo's MetaRepo): id / name / repoRoot, or open=false when no repo is open.", obj())
                { _ in actions.currentProject() },
            tool("open_project", "Switch to a project by id (loads its repo). Use list_projects to get the ids.", obj(["id": str("project id")], required: ["id"]))
                { a in actions.openProject(a["id"] as? String ?? "") },
        ]
    }

    @MainActor private static func query(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("describe_app", "Overview of Verbinal Code and a categorized tour of these tools — and, over a connection, which build this is, your session and connection, and what you may change without asking. With `app` (a key from list_apps): that area's tools, one line each.",
                 obj(["app": str("an area key from list_apps — lists that area's tools instead of the overview")])) { _ in actions.describeApp() },
            tool("get_current_view", "The current state as JSON: open repo, selected file/function, active right-panel tab, board view mode, shape-edit mode, and camera pose (azimuthDeg/elevationDeg in DEGREES — matching camera_orbit — plus distance, orthographic).", obj()) { _ in actions.currentView() },
            tool("get_repo_summary", "Counts of files, functions, and imported packages in the open repo, plus `callGraph` (built | off — off past \(Analyzer.maxCallGraphFiles.formatted()) files, with `callGraphNote` saying why) and `callEdges`.", obj()) { _ in actions.repoSummary() },
            tool("list_files", "Repo-relative paths of the files on the board.", obj(["limit": num("max paths to return (default 200)")])) { a in actions.listFiles(int(a["limit"]) ?? 200) },
            tool("list_functions", "With `file`: that file's functions (id, name, start/end line). Without: a map of file → function count.", obj(["file": str("repo-relative file path (optional)")])) { a in actions.listFunctions(a["file"] as? String) },
            tool("read_file", "Return a file's source text (optionally a line range). Reads the loaded repo from disk; bounded to ~400 KB.", obj(["path": str("repo-relative file path"), "start": num("first line, 1-based (optional)"), "end": num("last line, inclusive (optional)")], required: ["path"])) { a in actions.readFile(a["path"] as? String ?? "", int(a["start"]), int(a["end"])) },
            tool("search_text", "Project-wide LITERAL text search over the open repo (the Search tab's engine): files → hits with 1-based line/column + the line's text. One hit per line; skips >2 MB and binary files; stops at `limit` with truncated=true.", obj(["query": str("literal text, ≥2 chars (no regex)"), "case_sensitive": boolp("default false"), "limit": num("max hits, 1–500 (default 100)")], required: ["query"])) { a in actions.searchText(a["query"] as? String ?? "", caseSensitive: (a["case_sensitive"] as? Bool) ?? false, limit: int(a["limit"])) },
        ]
    }

    @MainActor private static func structure(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("get_structure", "Bounded nested structure tree (folders → files → functions) from a node id or the repo roots, to `depth` levels. Collapsed nodes report childCount; capped for big repos. Canonical NodeIDs: dir:<path> / file:<path> / fn:<id> / pkg:<module> / ch:<channel>.", obj(["scope": str("root NodeID to start from (optional; default = repo roots)"), "depth": num("levels to expand (default 2, max 8)")])) { a in actions.getStructure(a["scope"] as? String, int(a["depth"]) ?? 2) },
            tool("get_node", "One node by canonical id: kind / name / loc / path, child ids, and its dependency edges (imports/calls/external), in and out.", obj(["id": str("canonical NodeID (dir:/file:/fn:/pkg:/ch:)")], required: ["id"])) { a in actions.getNode(a["id"] as? String ?? "") },
            tool("find_nodes", "Search the structure graph; combine any filters. Returns up to `limit` matches + the total found.", obj(["kind": str("folder|file|function|module|channel (optional)"), "query": str("case-insensitive substring on name/path (optional)"), "under": str("repo-relative path prefix (optional)"), "imports": str("module name → the files that import it (optional)"), "limit": num("max matches (default 50, max 500)")])) { a in actions.findNodes(a["kind"] as? String, a["query"] as? String, a["under"] as? String, a["imports"] as? String, int(a["limit"]) ?? 50) },
            tool("get_dependencies", "Dependency edges (imports / calls / external — not structural containment) touching a node, with neighbor name/path + weight.", obj(["id": str("canonical NodeID"), "direction": str("out | in | both (default both)")], required: ["id"])) { a in actions.getDependencies(a["id"] as? String ?? "", a["direction"] as? String ?? "both") },
            tool("select_node", "Select/spotlight any element by canonical NodeID (bridges find_nodes → selection). file:/fn: select + focus; pkg:/ch: focus their links.", obj(["id": str("canonical NodeID (file:/fn:/pkg:/ch:)")], required: ["id"])) { a in actions.selectNode(a["id"] as? String ?? "") },
        ]
    }

    @MainActor private static func camera(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("camera_orbit", "Orbit the board camera by azimuth and elevation, in DEGREES (positive azimuth turns the view; positive elevation tilts up; elevation clamps near ±90°).", obj(["azimuth": num("degrees, e.g. 90 = quarter turn"), "elevation": num("degrees")])) { a in
                // {} would orbit by zero and report "ok" — an agent that sends no recognizable motion
                // almost certainly misnamed its args; say so instead of pretending to act.
                guard dbl(a["azimuth"]) != nil || dbl(a["elevation"]) != nil else { return "nothing to do — pass azimuth and/or elevation (degrees)" }
                return actions.orbitDegrees(dbl(a["azimuth"]) ?? 0, dbl(a["elevation"]) ?? 0) },
            tool("reveal_node", "SHOW the user a file or function in the CodeWorld, as one gesture: the camera FLIES to frame it, it becomes the selection (cyan rim; the Selection tab lists it and the Slabs panel scrolls to its island), and its glyph PULSES green. The answer to “show me that file …”: find it with find_nodes/list_files, then reveal it. Accepts a repo-relative file path, a file:/fn: canonical id, or a raw function id.", obj(["id": str("file path, file:/fn: id, or function id")], required: ["id"]))
                { a in actions.revealNode(a["id"] as? String ?? "") },
            tool("camera_back", "Fly BACK to the camera spot before the last programmatic jump (focus_base/focus_plate, camera_frame, camera_reset, a GUI island click or minimap teleport) — the B key's MCP form. Repeat to walk further back (history holds ~50 poses).", obj()) { _ in actions.cameraBack() },
            tool("camera_pan", "Pan (slide) the camera target in the view plane by screen-space deltas; magnitude scales with zoom.", obj(["dx": num("rightward drag units"), "dy": num("upward drag units")])) { a in
                guard dbl(a["dx"]) != nil || dbl(a["dy"]) != nil else { return "nothing to do — pass dx and/or dy" }
                return actions.pan(dbl(a["dx"]) ?? 0, dbl(a["dy"]) ?? 0) },
            tool("camera_zoom", "Dolly the camera. `delta` is a percent: positive zooms in (50 ≈ half the distance), negative zooms out (-100 ≈ twice as far).", obj(["delta": num("percent; + = closer, - = farther")], required: ["delta"])) { a in actions.zoom(dbl(a["delta"]) ?? 0) },
            tool("camera_reset", "Snap the camera back to the home framing (the F-key view).", obj()) { _ in actions.resetCamera() },
            tool("camera_set_projection", "Switch the camera projection or viewing angle preset: pass `preset` (top | isometric | perspective | front) to fly & fit that view, or `orthographic` (true/false) to flip the lens in place.", obj(["preset": str("optional: top (2D overhead), isometric (3D ortho), perspective (3D depth), or front (elevation)"), "orthographic": boolp("true = orthographic, false = perspective")])) { a in actions.setProjection(a["orthographic"] as? Bool, preset: a["preset"] as? String) },
            tool("camera_frame", "Center the camera on a board element by id — canonical node ids (\"file:…\"/\"fn:…\" from find_nodes/get_structure) and raw keys (function id, file path, \"pkg:<module>\", \"ch:<channel>\") both work; keeps the current zoom.", obj(["id": str("node id (file:…/fn:…) or raw key (function id / file path / pkg:… / ch:…)")], required: ["id"])) { a in actions.cameraFrame(a["id"] as? String ?? "") },
            tool("frame_selection", "Fit the camera to the CURRENT selection (flies + zooms to bound it), or ease back to the home framing when nothing is selected — the F key / toolbar scope button. Unlike camera_frame this fits the zoom distance to the whole selection.", obj()) { _ in actions.frameSelection() },
        ]
    }

    @MainActor private static func navigation(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("select_function", "Select + spotlight a function by id (glows its box, focuses its links, switches the right panel to Code and scrolls to it).", obj(["id": str("function id (from list_functions)")], required: ["id"])) { a in actions.selectFunction(a["id"] as? String ?? "") },
            tool("select_file", "Select a file by repo-relative path (glows its box and focuses its links).", obj(["path": str("repo-relative file path")], required: ["path"])) { a in actions.selectFile(a["path"] as? String ?? "") },
            tool("clear_selection", "Clear the current selection / focus.", obj()) { _ in actions.clearSelection() },
            tool("deselect_node", "Remove ONE element from the current multi-selection by canonical NodeID (the Selection panel's per-row ✕). clear_selection drops the whole set.", obj(["id": str("canonical NodeID to deselect")], required: ["id"])) { a in actions.deselectNode(a["id"] as? String ?? "") },
            tool("select_nodes", "Select many elements at once by canonical NodeID (multi-glow) — replaces the current selection. Pairs with find_nodes.", obj(["ids": ["type": "array", "items": ["type": "string"], "description": "canonical NodeIDs (file:/fn:/pkg:/ch:)"]])) { a in actions.selectNodes((a["ids"] as? [String]) ?? []) },
            tool("open_file", "Open a file in the right-panel Code tab. With `line`, scroll it centered once the buffer loads and select `match` on that line if given — the same landing a search hit or definition jump gets.", obj(["path": str("repo-relative file path"), "line": num("1-based line to reveal (optional; clamps past EOF)"), "match": str("text to select on that line (optional)")], required: ["path"])) { a in actions.openFile(a["path"] as? String ?? "", line: int(a["line"]), match: a["match"] as? String) },
            tool("find_definitions", "Where is `name` DEFINED? Every analyzed function with that exact name (path + 1-based line + id). Query only — navigate with open_file {line}. The editor's ⌃⌘J, agent form.", obj(["name": str("function name (exact)")], required: ["name"])) { a in actions.findDefinitions(a["name"] as? String ?? "") },
            tool("find_callers", "Who CALLS `name`? Inbound call-graph edges for the (same-file-preferred) definition — caller name/path/line/id each. Query only. The editor's ⌃⌘K, agent form. Past \(Analyzer.maxCallGraphFiles.formatted()) files there is no whole-repo graph: callers come from the definition's ISLAND once entered (enter_island) — the reply carries `scope` — and otherwise it says why there are none.", obj(["name": str("function name (exact)"), "from": str("repo-relative path that disambiguates same-named definitions (optional)")], required: ["name"])) { a in actions.findCallersOf(a["name"] as? String ?? "", from: a["from"] as? String) },
            tool("set_autosave", "Auto-save code edits after a typing pause (raw writes; explicit save_file/⌘S still runs the formatter). Persisted; on by default.", obj(["on": boolp("true = idle auto-save on")], required: ["on"])) { a in actions.setAutosave((a["on"] as? Bool) ?? true) },
            tool("list_diagnostics", "List the editor's syntax diagnostics (errors + warnings) for the currently-open file — the gutter squiggles / status badge. Each entry: line (1-based), severity (error|warning), message.", obj()) { _ in actions.listDiagnostics() },
            tool("reveal_diagnostic", "Scroll the editor to (and select) its first diagnostic — the status badge's 'click to jump'.", obj()) { _ in actions.revealDiagnostic() },
            tool("set_inspector_visible", "Show or hide the right-hand inspector panel (the toolbar's inspector toggle). Hidden = the 3D board takes the full width.", obj(["visible": boolp("true = show the inspector, false = hide it")])) { a in actions.setInspectorVisible((a["visible"] as? Bool) ?? true) },
            tool("close_repository", "Close the current repository back to the empty/no-repo state (File ▸ Close Repository). Saves any unsaved editor buffer first. Use load_repo/open_project to open another.", obj()) { _ in actions.closeRepository() },
            tool("set_bundles_only", "Islands-only 'bundles only' link declutter (View ▸ Overlays ▸ 'Islands: Bundles Only'). While ON in archipelago mode this collapses inter-island call-arcs into bundled ribbons and OVERRIDES set_link_visibility(calls) — turn it OFF to let individual island call-arcs show again.", obj(["on": boolp("true = bundles only, false = individual arcs")])) { a in actions.setBundlesOnly((a["on"] as? Bool) ?? true) },
            tool("set_view_mode", "Set the board granularity: 'function' (each function is a glyph) or 'file' (each file is one box).", obj(["mode": str("function | file")])) { a in actions.setViewMode(a["mode"] as? String ?? "function") },
            tool("set_panel_tab", "Switch the right panel tab — what the Go menu switches to.", obj(["tab": str("files | code | search | legend | selection | history | bases | slabs | flows")])) { a in actions.setTab(a["tab"] as? String ?? "files") },
            tool("present_code_flow", "EXPLAIN how the code works in ONE call: a temporary view (slabs, colours, links — mode \"ephemeral\", the default: nothing is saved, the person can Keep it or Exit and get their layout back) plus numbered steps the person walks through in the player at the bottom of the board (each frames a node, highlights nodes, opens the code at a line, and draws what travels between nodes). Use this instead of many create_slab/set_*_style calls when the person asks to understand a feature or the repo. Every id is checked first: if any is not on the board, nothing changes and the answer lists them. Ids: file:<path>, fn:<id>, dir:<folder>, slab:<name> (incl. the lens's own slabs), base:<folder>.", obj([
                "title": str("what the walk-through explains, e.g. \"How a repository becomes the board\""),
                "mode": str("ephemeral (default: a temporary view) | persist (the lens's slabs/colours are real changes — a change of Layout & islands, so also pass `why`: one sentence)"),
                "lens": ["type": "object", "description": "the temporary view: {viewMode: file|function, links: flowOnly|all, gitGlow: true|false (show what is changing in git), spotlight: false (by default what a step is not about fades), slabsOnly: true (only the slabs on the board), changes: [{tool, args}] (any layout tools, as apply_changes — place, tag, rules), slabs: [{name, under?, query?, color?, shape?}] — they take the place of the person's slabs while the view is up}"],
                "steps": ["type": "array", "description": "the steps, in order", "items": ["type": "object", "description": "{title, caption?, focus?, highlight?: [ids], openCode?: {path, line?}, flow?: [{from, to, label?, color?}], changes?: [{tool, args}] — this step's own changes, on top of the steps before it}"]],
            ], required: ["title", "steps"])) { a in actions.presentCodeFlow(a) },
            tool("save_code_flow", "Save the walk-through on screen into the repository as .verbinal-code/flows/<slug>.json (slug from its title unless given), so a team can commit it and replay it without an assistant. A file in the repository: a change.", obj(["slug": str("file name, without .json (optional; default from the title)")])) { a in actions.saveCodeFlow(slug: a["slug"] as? String) },
            tool("list_code_flows", "The walk-throughs saved in this repository (.verbinal-code/flows): slug, title, step count.", obj()) { _ in actions.listCodeFlows() },
            tool("play_code_flow", "Show a saved walk-through (by slug, from list_code_flows) in a temporary view — as present_code_flow would.", obj(["slug": str("the saved flow's slug")], required: ["slug"])) { a in actions.playCodeFlow(a["slug"] as? String ?? "") },
            tool("get_git_status", "What is in flight in the working tree — each changed file's state (unstaged | staged | partial | untracked) and how many of its functions the changes touch; what the board's git glow shows.", obj()) { _ in actions.getGitStatus() },
            tool("set_git_glow", "Tune the board's git glow (the person's own setting, as Settings ▸ General ▸ Git glow): on/off, strength, breathing, which states show, each state's colour, or back to defaults.", obj(["on": boolp("show the glow"), "intensity": num("strength 0.3–2.0"), "breathe": boolp("unstaged and new files breathe"), "unstaged": boolp("show unstaged edits"), "staged": boolp("show staged"), "new": boolp("show new (untracked) files"), "skipped": boolp("show skipped files (skip-worktree / assume-unchanged: git ignores changes to them)"), "reset": boolp("back to the defaults (applied first, so reset + colours sets just those)"),
                "colors": ["type": "object", "description": "each state's colour, as Settings sets it: {unstaged?, staged?, new?, skipped?}, each \"#RRGGBB\"",
                           "properties": ["unstaged": ["type": "string"], "staged": ["type": "string"], "new": ["type": "string"], "skipped": ["type": "string"]]]])) { a in actions.setGitGlow(a) },
            tool("code_flow_step", "Move the walk-through on screen to a step: \"next\", \"prev\", or a 1-based number. Each step is seen from its own direction (its `camera`, or the one the walk-through opened with), so it looks the same however it is reached. `use_current_view: true` makes the step on screen keep the camera's current direction as its own (the bar's “Use this view for this step”; save_code_flow keeps it) — alone, without `step`, it doesn't move.", obj(["step": str("next | prev | a step number"), "use_current_view": boolp("store the camera's direction as the step on screen's own view (optional)")])) { a in actions.codeFlowStep(a["step"], useCurrentView: (a["use_current_view"] as? Bool) ?? false) },
            tool("end_code_flow", "Finish the walk-through. keep=false (default) puts the board back exactly as it was; keep=true saves the temporary view as the person's layout (a change).", obj(["keep": boolp("save the temporary view as the person's layout — a change of Layout & islands, so also pass `why`: one sentence")])) { a in actions.endCodeFlow(keep: (a["keep"] as? Bool) ?? false) },
            tool("show_info", "Show a translucent info banner over the board (e.g. to annotate what you're showing).", obj(["text": str("banner text (up to ~3 lines)")], required: ["text"])) { a in actions.showInfo(a["text"] as? String ?? "") },
            tool("hide_info", "Hide the info banner.", obj()) { _ in actions.hideInfo() },
            tool("set_link_visibility", "Declutter the board by showing/hiding links. kind: imports | calls | external | all (all = global on/off).", obj(["kind": str("imports | calls | external | all"), "visible": boolp("true = show, false = hide")])) { a in actions.setLinkVisibility(a["kind"] as? String ?? "all", (a["visible"] as? Bool) ?? true) },
            tool("set_tier_visibility", "Show/hide a spatial tier — sky (channels/beams), surface (files/functions/calls), or underground (packages/imports). A hidden tier isn't drawn or selectable.", obj(["tier": str("sky | surface | underground"), "visible": boolp("true = show, false = hide")], required: ["tier"])) { a in actions.setTierVisibility(a["tier"] as? String ?? "", (a["visible"] as? Bool) ?? true) },
            tool("set_view_3d", "Toggle the 3D angled view (on) vs a top-down flat 2D view (off).", obj(["on": boolp("true = 3D, false = top-down")])) { a in actions.set3D((a["on"] as? Bool) ?? true) },
            tool("set_move_mode", "Toggle MOVE mode (the board's 'Move' button): while on, a human's board drag relocates the active plate/group instead of orbiting. Agents move directly with move_plate/move_group, so this only affects human dragging.", obj(["on": boolp("true = drag moves, false = drag orbits")])) { a in actions.setMoveMode((a["on"] as? Bool) ?? true) },
            tool("set_rotate_mode", "Toggle ROTATE mode (the board's 'Rotate' button): while on, a human's board drag tumbles the active plate. Agents rotate directly with rotate_plate.", obj(["on": boolp("true = drag rotates the active plate")])) { a in actions.setRotateMode((a["on"] as? Bool) ?? true) },
            tool("set_edit_mode", "Toggle SHAPE-EDIT mode (the board's 'Edit' button): while on, clicking a shape opens its style editor instead of selecting it. Agents restyle directly with set_instance_override.", obj(["on": boolp("true = click edits a shape's style")])) { a in actions.setEditMode((a["on"] as? Bool) ?? true) },
            tool("set_watch", "Turn the live repo watcher on/off. When on, the board rebuilds automatically when files change on disk from any app (editor save, git checkout, formatter) — incrementally, only re-parsing what changed. Persisted; on by default.", obj(["on": boolp("true = watch for changes, false = stop")])) { a in actions.setWatch((a["on"] as? Bool) ?? true) },
            tool("set_render_detail", "How CodeWorld draws the repository — the bottom-right cathedral / house under the projection globe (also Settings ▸ General ▸ Render). 'detailed' (default): every file is its own building at any repository size, with full light — soft shadows, contact occlusion, the floor's reflection — at full resolution. 'optimized': a large island shows its folders as shapes (double-click one to open it), only nearby districts are built, and the light is lighter at a lower render resolution — for huge repositories on modest Macs. Either way the GPU skips what is off screen. While an island is the stage (dissect_island) it is always drawn in full detail and the switch is refused until step_out. Persisted; get_current_view reports the choice as `render` and what is drawn now as `renderDrawn`.", obj(["mode": str("detailed | optimized")], required: ["mode"])) { a in actions.setRenderDetail(a["mode"] as? String ?? "") },
            tool("set_folder_map", "Older name for set_render_detail: on = 'optimized' (large islands show their folders as shapes), off = 'detailed' (every file is its own building). Persisted.", obj(["on": boolp("true = optimized, false = detailed")], required: ["on"])) { a in actions.setFolderMap((a["on"] as? Bool) ?? true) },
            tool("set_people", "Turn the playful 'little developer' minifigs on/off. When on, a watcher-detected change pops a tiny developer (holding a glowing laptop) in at each changed file for a few seconds — ~1 per 5 changed files. Purely cosmetic; persisted; on by default.", obj(["on": boolp("true = show the little developers, false = hide")])) { a in actions.setPeople((a["on"] as? Bool) ?? true) },
            tool("set_plates", "Toggle spatial 'plates': when on, files are separated into per-module plates packed in a grid — the 3D scene becomes many distinct regions instead of one board (the file boxes relocate; nothing on disk moves). Layout-only; persisted.", obj(["on": boolp("true = separate into per-module plates, false = single board")])) { a in actions.setPlates((a["on"] as? Bool) ?? true) },
            tool("set_galaxy", "Toggle the Volatility Galaxy layout: modules are placed on concentric rings by volatility band — pure/stable code in the inner core, I/O-heavy code on the outer edge. A layout mode (wins over plates); persisted.", obj(["on": boolp("true = galaxy layout, false = off")])) { a in actions.setGalaxy((a["on"] as? Bool) ?? true) },
            tool("set_noise_display", "How CodeWorld sizes low-signal files (lockfiles, generated code, minified bundles, sourcemaps) — huge by line count but meaningless in the map: 'shrunk' (default — capped small so they don't dwarf real code), 'real' (true LOC-based size), or 'hidden' (removed from the board; still listed in the Files panel). Persisted.", obj(["mode": str("shrunk | real | hidden")])) { a in actions.setNoiseDisplay(a["mode"] as? String ?? "shrunk") },
            tool("set_background", "CodeWorld backdrop the board floats in: 'studio' (clean blue, default), 'light' (bright showroom), 'dark' (deep space), or 'neutral' (even grey). Sets sky gradient + ambient + fog. Persisted.", obj(["style": str("studio | light | dark | neutral")])) { a in actions.setBackground(a["style"] as? String ?? "studio") },
            tool("set_material", "Surface finish for the board's solids: 'matte' (default, flat clean), 'satin' (soft sheen), or 'glossy' (wet product-render highlights). Persisted.", obj(["finish": str("matte | satin | glossy")])) { a in actions.setMaterial(a["finish"] as? String ?? "matte") },
            tool("set_lighting", "Scene key light: 'headlight' (default — rides the camera, so the face you're looking at is always lit; best for inspection), 'studio' (a fixed raking key, more dramatic shadows), or 'flat' (directional light OFF — even, shadowless, everything uniformly visible). Persisted.", obj(["mode": str("headlight | studio | flat")])) { a in actions.setLighting(a["mode"] as? String ?? "headlight") },
            tool("set_light_param", "Adjust a scene light value (all live + persisted, also in the Lights panel): 'key' (key brightness 0–7), 'ambient' (fill 0–3), 'glow' (emissive bloom of beacons + devnion screens, 0–1.5; set 0 to remove all light blobs), 'azimuth' (studio key compass position 0–360°), 'elevation' (studio key height 5–88°).", obj(["param": str("key | ambient | glow | azimuth | elevation"), "value": num("the new value")], required: ["param"])) { a in dbl(a["value"]).map { actions.setLightParam(a["param"] as? String ?? "", $0) } ?? "value must be a finite number" },
            tool("reset_lights", "Restore every scene-light value (key brightness, ambient, glow, azimuth, elevation, label size) to its default — the Lights panel 'Reset' button.", obj()) { _ in actions.resetLights() },
            tool("set_plate_shape", "The base shape of a plate foundation: 'octagon' (the default base), 'rect', or 'circle'. Round plates pack their files into a disc to fit the shape. With `module` (a top-level directory — see list_files) it shapes ONLY that plate; without it, sets the default for every plate that has no per-plate override. Pass `all: true` to force EVERY plate to this shape and clear all per-plate overrides ('All plates → this shape'). Persisted.", obj(["shape": str("octagon | rect | circle"), "module": str("top-level module / directory — optional; omit to set the default"), "all": boolp("true = force every plate to this shape, clearing per-plate overrides")])) { a in actions.setPlateShape(a["shape"] as? String ?? "octagon", module: a["module"] as? String, all: (a["all"] as? Bool) ?? false) },
            tool("move_plate", "(set_island also places islands absolutely.) Move an island in 3D by a relative amount: dx/dz slide it on the ground, dy lifts it (a plate and its files rise together). `module` is an island id — slab:… or base:… in island mode — or a top-level directory in the plates/galaxy layouts. A slab moved this way is PLACED: the layout never moves it again. Answers where the island is now, and names any placed island it now overlaps. Persisted; reset_plates clears all.", obj(["module": str("top-level module / directory"), "dx": num("ground X nudge (optional)"), "dz": num("ground Z nudge (optional)"), "dy": num("elevation nudge (optional)")], required: ["module"])) { a in actions.movePlate(a["module"] as? String ?? "", dbl(a["dx"]) ?? 0, dbl(a["dz"]) ?? 0, dbl(a["dy"]) ?? 0) },
            tool("reset_plates", "Clear all manual plate moves + spins — back to the auto plate/galaxy layout.", obj()) { _ in actions.resetPlates() },
            tool("reanalyze", "Force a fresh analysis of the current repo: re-extract functions / imports / call-graph from source, ignoring the persisted snapshot cache. Use when the board shows stale or wrong functions (e.g. a function on a line that isn't a function) after the source changed or the analyzer was updated.", obj()) { _ in actions.reanalyze() },
            tool("rotate_plate", "Tumble a module's plate (its whole column — boxes, slab, tiers, sky beacons, underground packages — turns together), layered on the auto layout. `degrees` spins about the vertical axis (the classic turntable); optional `pitch_degrees` tips it forward/back and `roll_degrees` rolls it sideways — together they reach any 3-axis orientation. `module` is a top-level directory. Persisted; reset_plates clears.", obj(["module": str("top-level module / directory"), "degrees": num("yaw / vertical-axis spin in degrees (+/-)"), "pitch_degrees": num("tip forward/back in degrees (optional)"), "roll_degrees": num("roll sideways in degrees (optional)")], required: ["module"])) { a in actions.rotatePlate(a["module"] as? String ?? "", dbl(a["degrees"]) ?? 0, pitch: dbl(a["pitch_degrees"]) ?? 0, roll: dbl(a["roll_degrees"]) ?? 0) },
            tool("focus_plate", "Select/focus a module's plate: it pops, the others dim & desaturate, and the camera re-centres its orbit on it. Pass an empty module to deselect (restore all). Needs a plate/galaxy layout active.", obj(["module": str("top-level module / directory; empty = deselect")])) { a in actions.focusPlate(a["module"] as? String ?? "") },
            tool("set_file_limit", "How many of the repository's files the board loads — the banner's “Showing N of M · Show all”. `all: true` lifts the cap and reloads every file (heavy on a giant checkout: the islands start as districts and stream as the camera moves); `limit: n` caps it again (the default is 6,000). The person's own setting: it stays for the next repositories too.", obj([
                "all": boolp("load every file"), "limit": num("cap the load at this many files (> 0)"),
            ])) { a in actions.setFileLimit(a) },
            tool("load_repo", "Load a git repository by absolute path (replaces the current board). The path must be readable; in the sandboxed App Store build, open it once via File ▸ Open Folder to grant access.", obj(["path": str("absolute path to a repo (or any folder inside it)")], required: ["path"])) { a in actions.loadRepo(a["path"] as? String ?? "") },
        ]
    }

    @MainActor private static func capture(_ actions: AppActions) -> [VerbinalTool] {
        [
            imageTool("capture_scene", "Render the current 3D board (current camera pose, selection, and legend) to a PNG and return it inline as an image. Optionally also saves the PNG to disk. NOTE: the board rebuilds OFF the main thread, so after an edit that changes the scene (assign/rule/move/layout) allow ~1s for it to settle before capturing, or the snapshot may show the pre-edit board. (Colour/resize update instantly.)", obj(["width": num("pixels, 16–4096 (default 1600)"), "height": num("pixels, 16–4096 (default: follows the live viewport's aspect at the given/default width — the capture shows the same frustum the user sees)"), "path": str("optional repo-relative path to also save the PNG inside the open repo — saving is a change (New files in the repository, or Overwrite or delete code when the file exists), so give `why` with it")])) { a in actions.captureScene(int(a["width"]), int(a["height"]), a["path"] as? String) },
        ]
    }

    @MainActor private static func legend(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("promote_directory", "Show or hide a top-level directory as a raised 3D module platform that its files sit on.", obj(["dir": str("top-level directory path"), "promoted": boolp("true = show as a 3D module slab, false = hide")], required: ["dir"])) { a in actions.promoteDir(a["dir"] as? String ?? "", (a["promoted"] as? Bool) ?? true) },
            tool("set_category_style", "Restyle a whole primitive category. Any omitted field is left unchanged; this overrides the built-in look for every instance of the category.", obj(["category": str("function | file | module | package"), "shape": str("box | panel | capped | cylinder | frustum | capsule (optional)"), "colorHex": str("#RRGGBB (optional)"), "roughness": num("0..1 (optional)"), "metalness": num("0..1 (optional)"), "height": num("height multiplier, ~0.3..2.5 (optional)")], required: ["category"])) { a in actions.setCategoryStyle(a["category"] as? String ?? "", .init(shape: a["shape"] as? String, colorHex: a["colorHex"] as? String, rough: dbl(a["roughness"]), metal: dbl(a["metalness"]), height: dbl(a["height"]))) },
            tool("clear_category_style", "Drop a primitive category's style override so it inherits the built-in look again (the per-category 'disable' in the Legend panel). reset_legend clears ALL categories + function types at once; this clears just one.", obj(["category": str("function | file | module | package")], required: ["category"])) { a in actions.clearCategoryStyle(a["category"] as? String ?? "") },
            tool("set_category_color", "Toggle a category's COLOUR override on/off (the Legend 'Color' switch), leaving its shape/material alone: on = use the category's seed hue, off = inherit the default colour.", obj(["category": str("function | file | module | package"), "on": boolp("true = category colour, false = inherit")], required: ["category", "on"])) { a in actions.setCategoryColor(a["category"] as? String ?? "", (a["on"] as? Bool) ?? true) },
            tool("set_instance_override", "Restyle a single board element by id, overriding its category. Same fields as set_category_style; omitted fields inherit.", obj(["id": str("function id / file path / pkg:<module>"), "shape": str("box | panel | capped | cylinder | frustum | capsule (optional)"), "colorHex": str("#RRGGBB (optional)"), "roughness": num("0..1 (optional)"), "metalness": num("0..1 (optional)"), "height": num("height multiplier (optional)")], required: ["id"])) { a in actions.setInstanceOverride(a["id"] as? String ?? "", .init(shape: a["shape"] as? String, colorHex: a["colorHex"] as? String, rough: dbl(a["roughness"]), metal: dbl(a["metalness"]), height: dbl(a["height"]))) },
            tool("set_function_type_style", "Restyle every function of a TYPE — a kind (pure|impure|event|component|generator|factory|entry) or a construct role (reducer|valueObject|factory|entity|useCase|port|adapter|handler|entryPoint|godObject|isr|eventLog|actor|component). A tier under the function category; layered most-specific first: instance override > construct > kind > function category > built-in. `factory` and `component` are both a kind and a role — prefix `kind:` or `construct:` to choose. Omitted fields inherit.", obj(["type": str("a kind or construct role name (optionally 'kind:NAME' / 'construct:NAME')"), "shape": str("box | panel | capped | cylinder | frustum | capsule | sphere | octahedron | icosahedron | cone | pyramid | torus | strata | spiked | shard (optional)"), "colorHex": str("#RRGGBB (optional)"), "roughness": num("0..1 (optional)"), "metalness": num("0..1 (optional)"), "height": num("height multiplier (optional)")], required: ["type"])) { a in actions.setFunctionTypeStyle(a["type"] as? String ?? "", .init(shape: a["shape"] as? String, colorHex: a["colorHex"] as? String, rough: dbl(a["roughness"]), metal: dbl(a["metalness"]), height: dbl(a["height"]))) },
            tool("clear_override", "Remove a single element's per-instance override so it returns to its category / built-in style.", obj(["id": str("function id / file path / pkg:<module>")], required: ["id"])) { a in actions.clearOverride(a["id"] as? String ?? "") },
            tool("reset_legend", "Reset the whole shape legend (all category styles, instance overrides, and promoted directories) to defaults.", obj()) { _ in actions.resetLegend() },
        ]
    }

    @MainActor private static func group(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("create_group", "Create a logical group — a saved overlay that NEVER moves files on disk. Members are explicit NodeIDs and/or a rule (kind/query/under/imports, mirroring find_nodes); a group may use either or both. Returns the group id.", obj(["name": str("group name"), "members": ["type": "array", "items": ["type": "string"], "description": "explicit canonical NodeIDs (optional)"], "kind": str("rule: folder|file|function|module|channel (optional)"), "query": str("rule: substring on name/path (optional)"), "under": folders("rule: repo-relative path prefix, or a list of them — a node under any matches (optional)"), "imports": str("rule: module name (optional)"), "color": str("#RRGGBB container tint (optional)")], required: ["name"])) { a in actions.createGroup(a["name"] as? String ?? "", (a["members"] as? [String]) ?? [], a["kind"] as? String, a["query"] as? String, folderList(a["under"]), a["imports"] as? String, a["color"] as? String) },
            tool("create_group_from_selection", "Create a group from the currently-selected elements.", obj(["name": str("group name"), "color": str("#RRGGBB tint (optional)")], required: ["name"])) { a in actions.createGroupFromSelection(a["name"] as? String ?? "", a["color"] as? String) },
            tool("list_groups", "List the overlay's groups: id, name, explicit + effective member counts, rule, color, collapsed.", obj()) { _ in actions.listGroups() },
            tool("select_group", "Select + glow all members of a group (resolves explicit + rule members against the current graph).", obj(["id": str("group id (group:…)")], required: ["id"])) { a in actions.selectGroup(a["id"] as? String ?? "") },
            tool("move_group", "Rearrange a group on the board by setting its XZ offset (world units; board spans ±12) — relocates its files visually WITHOUT moving them on disk. dx,dz are absolute (0,0 = home).", obj(["id": str("group id"), "dx": num("X offset (world units)"), "dz": num("Z offset (world units)")], required: ["id"])) { a in actions.moveGroup(a["id"] as? String ?? "", dbl(a["dx"]) ?? 0, dbl(a["dz"]) ?? 0) },
            tool("apply_onion_layout", "Arrange ALL groups as concentric onion rings — group order is inner→outer (create domain, then application, then infrastructure). Offsets their files into rings WITHOUT moving anything on disk. reset_layout undoes it.", obj(["spacing": num("ring spacing in world units (default 6)")])) { a in actions.applyOnionLayout(dbl(a["spacing"])) },
            tool("reset_layout", "Clear all group rearrange offsets (back to the default treemap layout).", obj()) { _ in actions.resetLayout() },
            tool("scatter_group", "Spread a group's members apart, fanning them out about the group's centre to declutter a dense cluster — files are NOT moved on disk. amount is an absolute spread factor: 0 = packed (default look), ~0.5 = +50% spread, ~1 = double; clamped to 3. reset_layout undoes it.", obj(["id": str("group id (group:…)"), "amount": num("spread factor: 0 packed → ~1 double → max 3")], required: ["id"])) { a in actions.scatterGroup(a["id"] as? String ?? "", dbl(a["amount"]) ?? 0) },
            tool("add_to_group", "Add elements to a group by canonical NodeID.", obj(["id": str("group id"), "ids": ["type": "array", "items": ["type": "string"], "description": "canonical NodeIDs to add"]], required: ["id"])) { a in actions.addToGroup(a["id"] as? String ?? "", (a["ids"] as? [String]) ?? []) },
            tool("remove_from_group", "Remove elements from a group by canonical NodeID.", obj(["id": str("group id"), "ids": ["type": "array", "items": ["type": "string"], "description": "canonical NodeIDs to remove"]], required: ["id"])) { a in actions.removeFromGroup(a["id"] as? String ?? "", (a["ids"] as? [String]) ?? []) },
            tool("rename_group", "Rename a group.", obj(["id": str("group id"), "name": str("new name")], required: ["id", "name"])) { a in actions.renameGroup(a["id"] as? String ?? "", a["name"] as? String ?? "") },
            tool("delete_group", "Delete a group (does not touch files or board geometry).", obj(["id": str("group id")], required: ["id"])) { a in actions.deleteGroup(a["id"] as? String ?? "") },
        ]
    }

    /// User SLABS — place files on their own island by a filter rule and/or by hand, overriding the auto
    /// "base" clustering (unmatched files keep their auto-island). Position/shape reuse the plate tools by id.
    /// Blueprint Mode (dev_info/architecture-builder-dev-plan.md): plan an architecture as parts and wires.
    @MainActor private static func blueprint(_ actions: AppActions) -> [VerbinalTool] {
        let contracts: [String: Any] = ["type": "object", "description": "Design by Contract: {inputs?: [{name, type, constraints?}], outputs?: [same], requires?: [text], ensures?: [text], invariants?: [text], throwsErrors?: [{name, when, handling?}], entityFields?: [{name, type, constraints?}] (a store's entity — mark one primary_key), states?: [text] (a decision's outcomes)}"]
        return [
            tool("get_blueprint", "The repository's planned architecture (.verbinal-code/architecture.json): its parts and wires, what the linter says (errors stop a compile; warnings are gaps to fill), the build order, each part's slab on the board, each wire's kind, and the roles a part can play. Read this first.", obj()) { _ in actions.getBlueprint() },
            tool("add_blueprint_node", "Add ONE planned PART to the blueprint: a role (shapeID — entry △, process ▭, store ⌭, decision ◇, view ▯, external ⬭, or a project shape), a name, and what it must do (intent, in a plain sentence), optionally its architectural `lane` (e.g. read, write, auth, core, hub), exact `x`/`z` coordinates, contracts, and boundPaths. Step-by-step friendly: lands cleanly in its pattern/lane slot without scrambling placed parts (pass autoArrange: true to re-compose the active pattern immediately). Answers with its id and lint line.", obj([
                "shapeID": str("the role: entry | process | store | decision | view | external | a project shape"),
                "name": str("the part's name, e.g. \"Validate & Grant Access\""),
                "id": str("a stable id: lowercase letters, digits and _ (optional; from the name)"),
                "intent": str("what to build, in a sentence (the linter asks for one)"),
                "container": str("parent architectural container id (optional, e.g. frontend | backend | data — add_blueprint_container creates one)"),
                "lane": str("architectural slice or zone name (optional, e.g. read | write | auth | core | hub)"),
                "x": num("explicit world X placement (optional; give with z to pin exactly)"),
                "z": num("explicit world Z placement (optional; give with x to pin exactly)"),
                "autoArrange": boolp("re-compose the whole blueprint under its active pattern after adding this part (default false)"),
                "customSystemPrompt": str("instructions for this part only, added to its role's system prompt (optional)"),
                "contracts": contracts,
                "boundPaths": ["type": "array", "items": ["type": "string"], "description": "repo-relative folders or files its code will live in — files there land on its slab (optional; they need not exist yet)"],
                "exports": ["type": "object", "description": "{interface?, operation?} — the interface it offers callers, e.g. AccountRepository.createAccount (optional; from its id and role)"],
            ], required: ["shapeID", "name"])) { a in actions.addBlueprintNode(a) },
            tool("connect_blueprint_nodes", "Wire one part to another: what travels (label, payloadType — the RECORD), and what happens if the hop fails (errorPolicy). `kind` says what the wire means for the code: call (from uses to's interface: it may depend on it), flow (from hands its result on: to may know from's output), feedback (a meant loop — a retry, a state machine). Omitted: by the tiers — down or level is a call, up is a flow. A wire that would close a loop is refused unless it is feedback. A decision's branches are named with fromPort (granted / denied).", obj([
                "from": str("the part the wire leaves (its id)"),
                "to": str("the part it reaches (its id)"),
                "label": str("what travels, e.g. SignupRequest"),
                "payloadType": str("the RECORD it travels as (its fields: payloadFields if given, else from's outputs)"),
                "payloadFields": ["type": "array", "items": ["type": "object"], "description": "narrow per-wire RECORD fields [{name, type, constraints?}] — optional; overrides from's outputs on fan-out wires"],
                "errorPolicy": str("what happens when this hop fails"),
                "cancelPolicy": str("PSL CANCEL AT behaviour (optional)"),
                "fromPort": str("a port of from, or a decision's branch name (optional)"),
                "toPort": str("a port of to (optional)"),
                "kind": str("call | flow | feedback (optional; from the tiers)"),
                "id": str("the wire's id (optional; e_<from>_<to>)"),
            ], required: ["from", "to"])) { a in actions.connectBlueprintNodes(a) },
            tool("update_blueprint_node", "Change a planned part: its name, role (shapeID), intent, lane (\"\" clears), contracts (each section given REPLACES that section — e.g. {ensures: [...]} leaves the others), boundPaths, customSystemPrompt (\"\" clears), exports (null clears), or `building` — true while you implement it (its ghost breathes on the board), false when you stop. `status` takes planned | building; implemented and verified are worked out from the repository, never set. The id stays.", obj([
                "id": str("the part's id"), "name": str("its name"), "shapeID": str("its role"), "intent": str("what to build, in a sentence"),
                "container": str("parent architectural container id (\"\" unassigns)"),
                "lane": str("architectural slice/zone name (\"\" clears)"),
                "customSystemPrompt": str("instructions for this part only (\"\" clears)"), "contracts": contracts,
                "boundPaths": ["type": "array", "items": ["type": "string"], "description": "repo-relative folders or files its code lives in"],
                "exports": ["type": "object", "description": "{interface?, operation?}"],
                "customShape": str("optional 3D shape override (prism | cylinder | cone | octahedron | torus | pyramid | cappedPrism | sphere…; \"\" resets)"),
                "customColor": str("optional #RRGGBB color override (\"\" resets to role color)"),
                "customScale": num("optional size scale override (0.5…2.5; 1.0 resets)"),
                "building": boolp("an assistant is implementing it now"), "status": str("planned | building"),
            ], required: ["id"])) { a in actions.updateBlueprintNode(a) },
            tool("remove_blueprint_node", "Remove a planned part — with its slab, its wires, and any flow that started at it. One change, one undo.", obj([
                "id": str("the part's id"),
            ], required: ["id"])) { a in actions.removeBlueprintNode(a) },
            tool("update_blueprint_edge", "Change a wire: label, payloadType, errorPolicy, cancelPolicy, fromPort, toPort (\"\" clears any of them), or kind (call | flow | feedback; \"\" = by the tiers). Name it by id, or by from and to. Its ends stay — to move a wire, remove it and connect again.", obj([
                "id": str("the wire's id"), "from": str("…or its from part"), "to": str("…and its to part"),
                "label": str("what travels"), "payloadType": str("the RECORD"),
                "payloadFields": ["type": "array", "items": ["type": "object"], "description": "narrow per-wire RECORD fields [{name, type, constraints?}] ([] clears back to from's outputs)"],
                "errorPolicy": str("what happens when the hop fails"),
                "cancelPolicy": str("PSL CANCEL AT"), "fromPort": str("from's port / a decision's branch"), "toPort": str("to's port"),
                "kind": str("call | flow | feedback, or \"\" for the tiers"),
            ])) { a in actions.updateBlueprintEdge(a) },
            tool("remove_blueprint_edge", "Remove one wire, named by id (or by from and to).", obj([
                "id": str("the wire's id"), "from": str("…or its from part"), "to": str("…and its to part"),
            ])) { a in actions.removeBlueprintEdge(a) },
            tool("update_blueprint", "The project itself: name, summary, pattern (pipeline | vertical_slices | layered | hexagonal | hub_and_spoke), globalInvariants (system-wide truths every part keeps; the list replaces), targetNotes (non-binding notes on the stack), and its named flows — each {id, name, trigger, entry: a part's id}; its steps are the parts reachable from entry, in build order (the list replaces). Starts a blueprint if there is none.", obj([
                "name": str("the project's name"), "summary": str("one line: what it is for"),
                "pattern": str("spatial architecture pattern: pipeline | vertical_slices | layered | hexagonal | hub_and_spoke (\"\" clears)"),
                "globalInvariants": ["type": "array", "items": ["type": "string"], "description": "system-wide invariants"],
                "targetNotes": str("non-binding notes on the stack (\"\" clears)"),
                "flows": ["type": "array", "items": ["type": "object"], "description": "[{id, name, trigger, entry}]"],
            ])) { a in actions.updateBlueprint(a) },
            tool("list_shape_catalog", "Every role a blueprint part can play — built in, yours, the project's (.verbinal-code/shapes) — with its silhouette, colour, tier, PSL constructs, ports, what it must never depend on, and its full system prompt (the discipline you follow when you specify or build a part of that role). A definition file that can't be used is listed with its problem.", obj()) { _ in actions.listShapeCatalog() },
            tool("register_shape_type", "Add a role (or the project's own version of a built-in one) from a JSON definition: {id, displayName, glyph2D, geometry (list_shape_catalog lists them — the renderer's own meshes), color #RRGGBB, defaultElevation (0 | 10 | 20), defaultTag, summary, pslConstructs, ports {in, out, branches}, lintPolicy, neverDependsOn, systemPrompt, pslTemplate?}. scope project (default) writes .verbinal-code/shapes/<id>.json — commit it to share it; global keeps it for you in every project.", obj([
                "definition": ["type": "object", "description": "the shape's definition"],
                "scope": str("project (default) | global"),
            ], required: ["definition"])) { a in actions.registerShapeType(a) },
            tool("compile_blueprint", "Compile the blueprint: PSL specs into spec/ (interfaces/contracts.psl, modules/<part>.psl, flows/<flow>.psl), spec/ARCHITECTURE.md and spec/IMPLEMENTATION_PLAN.md; the dependency rules its roles and wires imply onto the board (ahead of the person's own; check_dependencies judges code by them); a walk-through per named flow into .verbinal-code/flows. Refused while the linter has errors. Byte-deterministic: compiling again without a change writes nothing. A spec file edited by hand is kept unless overwrite: true; one no longer made is removed.", obj([
                "generateCodeFlow": boolp("save a walk-through per flow (default true)"),
                "updateDependencyRules": boolp("put the blueprint's rules on the board (default true)"),
                "overwrite": boolp("replace spec files edited by hand (default false)"),
            ])) { a in actions.compileBlueprint(a) },
            tool("init_architecture_project", "Start a NEW architecture project and open it: a folder with its blueprint (.verbinal-code/architecture.json), its first specs (spec/), and a git repository (committed when git knows the person's name and email; otherwise staged). starter: blank (default) or signup — the sign-up example (△ → ▭ → ⌭ → ◇). In the sandboxed app the person chooses where in the Save panel (path, if given, is where it starts); the development build creates at path. The folder must be new or empty.", obj([
                "name": str("the project's name — also its folder's"), "summary": str("one line: what it is for"),
                "starter": str("blank (default) | signup"), "path": str("the new project folder (absolute; optional)"),
            ], required: ["name"])) { a in actions.initArchitectureProject(a) },
            tool("verify_blueprint", "The blueprint against the live code: each part's lifecycle (planned: no code on its slab; building: you said you are on it; implemented: code is there; verified: code, no gap in its spec, no broken rule), its file count, the dependency rules its code breaks with the file pairs, and the parts with nowhere for code to land (no boundPaths). Run it after building a part.", obj()) { _ in actions.verifyBlueprint() },
            tool("get_build_plan", "Read this before building the blueprint: the order to build its parts in (foundation first — every part after what it may depend on), each part's spec file and dependencies, the shared contracts, the invariants, the lint line.", obj()) { _ in actions.getBuildPlan() },
            tool("get_build_packet", "Everything needed to build one part, in any stack: its role's full system prompt (the discipline to follow), what to build, its PSL spec, the contracts of the wires in and out, what it may and must never depend on, and the acceptance checks it is done by.", obj([
                "nodeId": str("the part's id (get_build_plan lists them in order)"),
            ], required: ["nodeId"])) { a in actions.getBuildPacket(a["nodeId"] as? String ?? "") },
            tool("arrange_blueprint", "Re-compose every blueprint part using an architectural pattern (pipeline | vertical_slices | layered | hexagonal | hub_and_spoke) with sightline anti-eclipse protection and generous spacing, then frame the full composition in the gallery hero view. One undo step.", obj([
                "pattern": str("optional architecture pattern: pipeline | vertical_slices | layered | hexagonal | hub_and_spoke (defaults to the project's pattern)"),
            ])) { a in actions.arrangeBlueprint(a) },
            tool("audit_blueprint_composition", "Audit the blueprint's live 3D visual composition against spatial art & legibility rules: reports visible vs. hidden container headers and component labels, off-screen clipping, screen-space shape sightline occlusions, world XZ clearance collisions, forward wire crossings, active architecture pattern, and actionable fixes. Run after each piece/slice during step-by-step authoring.", obj()) { _ in actions.auditBlueprintComposition() },
            tool("add_blueprint_container", "Add a high-level architectural CONTAINER / BOUNDARY (C4 Level 1 district such as Frontend, Backend, Data & Security). Renders as a tinted 3D architectural platform enclosing its member parts, or as a sleek monolith when collapsed/empty. Start top-down architectures by declaring containers first, then adding parts inside them.", obj([
                "name": str("container title, e.g. \"Frontend\", \"Backend\", \"Data & Security\""),
                "id": str("stable slug (optional, e.g. frontend, backend, data)"),
                "subtitle": str("technology / stack label, e.g. \"React + TypeScript SPA\" or \"ASP.NET Core API\""),
                "color": str("accent tint #RRGGBB (optional, default #3B82F6)"),
                "elevation": num("terrace floor height (optional, e.g. 10 for Frontend, 5 for Backend, 0 for Data)"),
                "order": num("left→right sequence index (optional, 0, 1, 2…)"),
                "collapsed": boolp("start collapsed at C4 Level 1 overview (default false)"),
            ], required: ["name"])) { a in actions.addBlueprintContainer(a) },
            tool("update_blueprint_container", "Update an architectural container's name, subtitle, color, terrace elevation, order, or collapsed (C4 Level 1/2) state.", obj([
                "id": str("the container's id"),
                "name": str("new title"),
                "subtitle": str("new stack subtitle"),
                "color": str("#RRGGBB accent tint"),
                "elevation": num("terrace height"),
                "order": num("left→right order"),
                "shape": str("foundation shape: rect | octagon | circle"),
                "scale": num("foundation size multiplier (0.65…2.0, default 1.0)"),
                "collapsed": boolp("true = C4 Level 1 monolith; false = Level 2 expanded platform"),
            ], required: ["id"])) { a in actions.updateBlueprintContainer(a) },
            tool("remove_blueprint_container", "Remove an architectural container boundary. Its member parts stay on the board, unassigned — or, with removeParts, go with it (their wires and the flows they start too). One change, one undo.", obj([
                "id": str("the container's id"),
                "removeParts": boolp("true: remove its parts as well, with their wires and the flows they start (default false: the parts stay, unassigned)"),
            ], required: ["id"])) { a in actions.removeBlueprintContainer(a) },
            tool("set_blueprint_detail", "Switch C4 abstraction level (`overview` | `detailed`), active layer (`blueprint` | `both` | `code`), or the 3 independent Blueprint label switches (`showContainerLabels`, `showComponentLabels`, `showWireLabels`, or `showAllLabels`).", obj([
                "level": str("overview | detailed (applies to all containers)"),
                "container": str("optional single container id to collapse/expand"),
                "collapsed": boolp("for a single container: true = collapsed, false = expanded (omitted toggles)"),
                "layer": str("blueprint (pure architecture) | both (code + blueprint) | code (pure codebase)"),
                "showAllLabels": boolp("convenience master switch: true turns all 3 label categories on, false turns all 3 off"),
                "showContainerLabels": boolp("true (default) = show high-level C4 container headers"),
                "showComponentLabels": boolp("false (default) = show component pills on hover/select only; true = show all"),
                "showWireLabels": boolp("false (default) = show wire pills on hover/select only; true = show all"),
            ])) { a in actions.setBlueprintDetail(a) },
            tool("register_shape_pack", "Register a curated architectural shape pack into `.verbinal-code/shapes/` in one step. Pack `web_fullstack` adds `route` (React URL Route), `client_state` (Frontend State/API Client), `middleware` (Backend HTTP Middleware), and `endpoint` (Backend HTTP Endpoint Group).", obj([
                "pack": str("shape pack id: web_fullstack (default)"),
            ])) { a in actions.registerShapePack(a) },
        ]
    }

    @MainActor private static func slabs(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("create_slab", "Create a SLAB — a user zone that pulls matching files onto their OWN octagon island, overriding the auto-base clustering for them (everything unmatched keeps its auto-island). Claim files by a rule (kind/query/under/imports — same vocabulary as find_nodes; e.g. query \".test.\" for test files, under \"src/hooks\" for hooks) and/or hand-assign via assign_to_slab. Auto-turns the archipelago layout on. Reposition with move_plate using the returned slab id; reshape with set_plate_shape(module: <slab id>). Returns the slab id.",
                 obj(["name": str("slab name"),
                      "kind": str("rule: folder|file|function|module|channel (optional)"),
                      "query": str("rule: case-insensitive substring on name/path — e.g. \".test.\" (optional)"),
                      "under": folders("rule: repo-relative path prefix — e.g. \"src/hooks\" — or a list of them, e.g. [\"src/scene\", \"src/render\"]: a file under any is claimed. Each must hold files (optional)"),
                      "imports": str("rule: module name → its importers (optional)"),
                      "color": str("#RRGGBB slab tint (optional)"),
                      "shape": str("octagon | rect | circle (optional)")], required: ["name"]))
                { a in actions.createSlab(a["name"] as? String ?? "", a["kind"] as? String, a["query"] as? String, folderList(a["under"]), a["imports"] as? String, a["color"] as? String, a["shape"] as? String) },
            tool("list_slabs", "List the user slabs in priority order: id, name, order, enabled, claimed file count, manual-member count, rule, color.", obj())
                { _ in actions.listSlabs() },
            tool("update_slab", "Update a slab's name / rule / color. Passing ANY rule field (kind/query/under/imports) REPLACES the rule; omit all to leave it. Empty color clears it (back to a hashed colour).",
                 obj(["id": str("slab id"), "name": str("new name (optional)"),
                      "kind": str("rule (optional)"), "query": str("rule (optional)"), "under": folders("rule: a folder or a list of them (optional)"), "imports": str("rule (optional)"),
                      "color": str("#RRGGBB, or empty to clear (optional)")], required: ["id"]))
                { a in actions.updateSlab(a["id"] as? String ?? "", a["name"] as? String, a["kind"] as? String, a["query"] as? String, folderList(a["under"]), a["imports"] as? String, a["color"] as? String) },
            tool("set_slab_color", "Set a slab's fill colour.", obj(["id": str("slab id"), "color": str("#RRGGBB, or empty to clear")], required: ["id", "color"]))
                { a in actions.setSlabColor(a["id"] as? String ?? "", a["color"] as? String ?? "") },
            tool("set_slab_order", "Set a slab's priority (ascending — a file lands on the FIRST enabled slab that claims it). Lower = claims first.", obj(["id": str("slab id"), "order": num("priority integer")], required: ["id", "order"]))
                { a in actions.setSlabOrder(a["id"] as? String ?? "", int(a["order"]) ?? 0) },
            tool("set_slab_geometry", "Set a slab's free-zone GEOMETRY directly (RTS-style): its centre (world x,z) and/or radius (zone size — its files pack inside, and an EMPTY slab still renders at this size). The island sits exactly here regardless of its content. Omit a field to leave it. (move_plate also nudges a slab's centre relatively.)",
                 obj(["id": str("slab id"), "x": num("zone centre X (optional)"), "z": num("zone centre Z (optional)"), "radius": num("zone radius — files pack within (optional)")], required: ["id"]))
                { a in actions.setSlabGeometry(a["id"] as? String ?? "", dbl(a["x"]), dbl(a["z"]), dbl(a["radius"])) },
            tool("assign_to_slab", "Move specific files onto a slab BY HAND (wins over rules; also removes them from any other slab). Pass repo-relative file paths or file: NodeIDs.", obj(["id": str("slab id"), "files": ["type": "array", "items": ["type": "string"], "description": "repo-relative file paths or file: NodeIDs"]], required: ["id"]))
                { a in actions.assignToSlab(a["id"] as? String ?? "", (a["files"] as? [String]) ?? []) },
            tool("unassign_from_slab", "Remove files from a slab (they return to the next claiming slab or their auto-base).", obj(["id": str("slab id"), "files": ["type": "array", "items": ["type": "string"], "description": "file paths or file: NodeIDs"]], required: ["id"]))
                { a in actions.unassignFromSlab(a["id"] as? String ?? "", (a["files"] as? [String]) ?? []) },
            tool("move_to_island", "Move files onto ANY island — a base (base:… from list_bases) or a slab (slab:…) — overriding their auto-cluster. The MCP form of dragging a selection onto a plate: a base target records a per-file pin, a slab target a manual member; a file ends up on exactly one island. Pass repo-relative paths / file: NodeIDs, or omit `files` to move the current selection. Undo with send_to_auto_base.", obj(["island": str("target island: a base id (base:…), a slab id (slab:…), or a UNIQUE island name (e.g. \"engine\" / \"docs\"); unknown targets error instead of pretending"), "files": ["type": "array", "items": ["type": "string"], "description": "file paths or file: NodeIDs; omit to use the current selection"]], required: ["island"]))
                { a in actions.moveToIsland(a["island"] as? String ?? "", (a["files"] as? [String]) ?? []) },
            tool("send_to_auto_base", "UNDO a file's island override (the reverse of move_to_island / a slab claim): clears its base pin and drops it off any slab (excluded, so the slab's rule can't instantly re-claim it) — each file returns to its AUTO-cluster island. The MCP form of the GUI \"Send to auto-base\". Pass repo-relative paths / file: NodeIDs, or omit `files` to use the current selection.", obj(["files": ["type": "array", "items": ["type": "string"], "description": "file paths or file: NodeIDs; omit to use the current selection"]]))
                { a in actions.sendToAutoBase((a["files"] as? [String]) ?? []) },
            tool("delete_slab", "Delete a slab — its files return to their auto-bases.", obj(["id": str("slab id")], required: ["id"]))
                { a in actions.deleteSlab(a["id"] as? String ?? "") },
            tool("layout_storage", "Where the authored CodeWorld layout (slabs, moved-file pins, groups, plate positions, hidden islands) is persisted. on=true writes it to .verbinal-code/overlay.json INSIDE the repo (deterministic pretty JSON — commit it to share the layout; a pulled change applies live); on=false deletes the repo file and keeps the layout in private app storage only. Omit `on` to just report the current location.", obj(["on": boolp("true = store in repo (.verbinal-code/overlay.json), false = private app storage only; omit to report")]))
                { a in actions.layoutStorage(a["on"] as? Bool) },
        ]
    }

    @MainActor private static func bases(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("list_bases", "List the repo split into ISOLATED BASES — cohesive directory clusters, each shown (in the bases/archipelago layout) as an octagon island — plus the bundled dependency links between them. Per base: id, name, file count, LOC, `hub` (a God-module others depend on, placed central). Deterministic; read-only. Use cluster_into_bases to render them.", obj()) { _ in actions.listBases() },
            tool("cluster_into_bases", "Auto-split the repo into isolated bases (deterministic adaptive-depth directory clustering + hub extraction) and materialize them as overlay groups (one per base) so they render, persist, and are manageable via the group tools. Idempotent — replaces a prior run's bases. Never moves files on disk.", obj()) { _ in actions.clusterIntoBases() },
            tool("set_bases", "Turn the BASES / ARCHIPELAGO layout on or off. On: the repo is split into ISOLATED OCTAGON ISLANDS — one per base (see list_bases) — spread across the plane with gaps and joined by the dependency links, instead of one shared board. The octagon is the default island foundation. Inter-base links are colored by the layering diagnostic (cool = toward the core/hub, red = a layering violation). A layout mode (wins over plates); persisted. Pair with cluster_into_bases to also tag the islands as named groups.", obj(["on": boolp("true = archipelago of octagon islands, false = single board")])) { a in actions.setBasesMode((a["on"] as? Bool) ?? true) },
            tool("set_base_collapsed", "LOD: collapse one base to its bare octagon slab — its member file/function glyphs are hidden (its inter-base links stay) — or expand it. `base` is a base id from list_bases. Only affects the bases/archipelago layout.", obj(["base": str("base id (base:…) from list_bases"), "collapsed": boolp("true = collapse to slab, false = expand")], required: ["base"])) { a in actions.setBaseCollapsed(a["base"] as? String ?? "", (a["collapsed"] as? Bool) ?? true) },
            tool("collapse_all_bases", "LOD: collapse EVERY base to a bare octagon slab (a bird's-eye overview of the islands + their links, no internals) or expand them all. Only affects the bases/archipelago layout.", obj(["on": boolp("true = collapse all, false = expand all")])) { a in actions.collapseAllBases((a["on"] as? Bool) ?? true) },
            tool("set_dir_excluded", "Skip (hide) or un-skip a directory: drops its files from the 3D board, the code graph, and the bases clustering — so non-code dirs (docs, generated, vendored, agent transcripts) don't become islands. Non-source dirs are ALREADY hidden by a built-in default skip-list (every dot-dir like .github/.husky, plus node_modules, dist, build, target, vendor, Pods, __pycache__, …); pass excluded=false to SHOW one of those (a per-repo override), or excluded=true on any other dir to hide it. The raw Files tree is unaffected. `dir` is a repo-relative path: a top-level dir, or any base's directory from list_bases. Persisted per-repo.", obj(["dir": str("repo-relative directory"), "excluded": boolp("true = skip, false = un-skip / show")], required: ["dir"])) { a in actions.setDirExcluded(a["dir"] as? String ?? "", (a["excluded"] as? Bool) ?? true) },
            tool("list_skipped", "List the directories currently hidden from the board + bases: `skipped` = the effective set (built-in defaults + your explicit skips), `userSkipped` = your explicit set_dir_excluded entries, `shownDefaults` = defaults you un-hid.", obj()) { _ in actions.listSkipped() },
            tool("focus_base", "Focus an ISLAND (the island click): fly the camera to frame it, dim the others, and enter it in the breadcrumb (World › island; get_current_view `focus`). The island itself is selected, not its files — pass files: true to select its files too (then move_to_island can re-home them). step_out goes back. Accepts a base id (base:… from list_bases) OR a slab id (slab:… from list_slabs). Only meaningful in the bases/archipelago layout (set_bases on).", obj(["base": str("a base id (base:…) or slab id (slab:…)"), "id": str("alias for `base` — every sibling tool takes `id`, so focus_base does too"), "files": boolp("true: also select the island's files (optional)")])) { a in
                // `base` or `id`: the one tool whose param name differed from every sibling was a reliable
                // agent stumble (the -32602 was correct but the guess was natural). Neither → say which.
                guard let key = (a["base"] as? String) ?? (a["id"] as? String), !key.isEmpty
                else { return "pass `base` (or `id`): a base id (base:…) or slab id (slab:…)" }
                return actions.focusBase(key, selectFiles: (a["files"] as? Bool) ?? false) },
            tool("step_out", "Step out one level of the drill-down (the board's Esc, or a breadcrumb segment): from a district back to its island, a dissected island back together, from an island back to the world — the camera flies back to where that level was entered. get_current_view `focus` says where you are.", obj()) { _ in actions.stepOut() },
            tool("list_districts", "An island's districts — the folders below what its files share (descending while one folder holds them all) — biggest first, with their files and lines: what a dissected island's pieces and neighbourhoods are. `path` lists a district's own districts instead.", obj(["island": str("an island id (base:… / slab:…) or its name"), "path": str("a district's folder, to list the districts inside it (optional)")], required: ["island"])) { a in
                actions.listDistricts((a["island"] as? String) ?? "", path: a["path"] as? String) },
            tool("focus_district", "Focus a DISTRICT (a folder) of an island — a click on it once the island is dissected (it is dissected first if it isn't): the camera fits it, its siblings recede with the rest of the world, it is outlined, and the breadcrumb gains it; get_current_view `focus` gives its files, lines, landmarks (biggest files) and git changes. An island too big to read whole reads this district's files now (`reading` until done). dissect: true does what dissect_island does, one level down — as a double-click does: the district becomes the stage (the rest of the island folds away, the camera fits it). explode: true takes it apart into its own folders (dissecting it first), false puts them back — and inside it, the same again, as deep as there are folders. step_out goes back one level.", obj(["path": str("the district's folder (from list_districts)"), "island": str("its island (optional: found from the path)"), "dissect": boolp("make it the stage (optional)"), "explode": boolp("true: its folders apart; false: back together (optional; dissects it)")], required: ["path"])) { a in
                actions.focusDistrict((a["path"] as? String) ?? "", island: a["island"] as? String, dissect: (a["dissect"] as? Bool) ?? false,
                                      explode: a["explode"] as? Bool) },
            tool("dissect_island", "Dissect an ISLAND (the island double-click): it becomes the stage — the rest of the world recedes to grey and its packages and sky beams fold away, the island opens in place (in Optimized its super-shapes give way to its buildings), a federation reads its files on demand (get_current_view `focus` says `reading` until done), and the camera fits it. explode: true takes it apart into its districts — each folder on its own small plate around the island, like an exploded drawing; explode: false puts them back. Layout only: nothing moves on disk. step_out puts it back together.", obj(["island": str("an island id (base:… / slab:…) or its name"), "id": str("alias for `island`"), "explode": boolp("true: its districts apart; false: back together (optional)")])) { a in
                guard let key = (a["island"] as? String) ?? (a["id"] as? String), !key.isEmpty
                else { return "pass `island`: an island id (base:… / slab:…) or its name" }
                return actions.dissectIsland(key, explode: a["explode"] as? Bool) },
            tool("list_islands", "Every island on the board — a slab or an automatic base, the same kind of thing — with where it is (x, z on the ground; y its height), its turn (yaw, pitch, roll in degrees), size, shape, colour, name, caption, tags, file count, whether it is placed and its bounds; and the world's extents. Read this to COMPUTE an arrangement (rows, rings, stacks, a core ringed by ports) before placing islands with set_island. Each island also says how far it reaches below (its packages, or its plate) and above (its tallest building), and the collisions it is in. `ids` lists only those islands (ids or names); `detail: true` adds what the island card shows — why it is an island, its functions and lines, its files by git state, rule breaks out and in, cycles inside it, its three landmark files, and what it depends on and is depended on by.", obj(["ids": ["type": "array", "items": ["type": "string"], "description": "only these islands — ids or names (optional)"], "detail": boolp("each island's summary, as its card shows it (optional)")])) { a in actions.listIslands(ids: a["ids"] as? [String], detail: (a["detail"] as? Bool) ?? false) },
            tool("set_island", "Set any island's properties in one change (one undo step): absolute x, y, z (height), yaw, pitch, roll (degrees), size (slabs); relative dx, dy, dz, dyaw; shape, color (#RRGGBB, \"\" = automatic), name, caption; tags (free words that dependency rules select by); collapsed (bases). Name the island(s) by id (an id or a unique name), ids, or match {kind: slab|base, tag, name}. Every value is checked first — a bad one changes nothing. A slab placed this way stays where it is put. Answers what it did and any placed islands that now overlap.", obj([
                "id": str("an island id (slab:…, base:…) or a unique island name"), "ids": ["type": "array", "items": ["type": "string"], "description": "several islands"],
                "match": ["type": "object", "description": "islands by {kind: slab|base, tag, name}", "properties": ["kind": ["type": "string"], "tag": ["type": "string"], "name": ["type": "string"]]],
                "x": num("ground x (absolute; one island)"), "y": num("height above the water (absolute)"), "z": num("ground z (absolute; one island)"),
                "dx": num("move along x"), "dy": num("raise / lower"), "dz": num("move along z"),
                "yaw": num("turn about the vertical, degrees (absolute)"), "pitch": num("tilt about x, degrees (absolute)"), "roll": num("tilt about z, degrees (absolute)"), "dyaw": num("turn by, degrees"),
                "size": num("a slab's radius"), "shape": str("octagon | rect | circle"), "color": str("#RRGGBB, or \"\" for the automatic colour"),
                "name": str("display name"), "caption": str("second line under the name"),
                "tags": ["type": "array", "items": ["type": "string"], "description": "the island's tags (replaces them)"],
                "collapsed": boolp("a base shown as its bare plate"),
                "hidden": boolp("off the board (laid out still: showing it again moves nothing)"),
            ])) { a in actions.setIsland(a) },
            tool("architecture_recipes", "Worked examples of building an architecture from these tools — layered tiers, hexagonal, MVC, a pipeline, a microkernel — each ONE apply_changes batch to adapt (the folders, names, positions, tags, rules). No architecture is built in: compose your own the same way.", obj(["key": str("one recipe: layered | hexagonal | mvc | pipeline | microkernel (omit for all)")])) { a in ArchitectureRecipes.listing(a["key"] as? String) },
            tool("set_dependency_rules", "Declare which dependencies your architecture allows — no architecture is built in: layered, hexagonal, MVC, a pipeline are each a few rules over island tags (set_island tags). Each rule is {from, to, allow, why?}; from/to select islands by id or name, tag:<word>, kind:slab|base, or *. The FIRST matching rule decides; a dependency no rule names follows `default` (allow: neutral; deny: a break). Replaces the rules. Island links are then coloured by them — a break red, an allowed link cool, an uncovered one neutral — and check_dependencies names the files behind each break. Saved with the layout.", obj([
                "rules": ["type": "array", "items": ["type": "object", "description": "{from, to, allow, why?}"], "description": "the rules, in order"],
                "default": str("allow (default) | deny — for a dependency no rule names"),
            ], required: ["rules"])) { a in actions.setDependencyRules(a) },
            tool("list_dependency_rules", "The dependency rules, their default, and how many island links break them.", obj()) { _ in actions.listDependencyRules() },
            tool("check_dependencies", "Every island link that breaks a dependency rule: the two islands, the rule (and its why), and the files behind it — each file pair once with how many calls (or imports) it carries, heaviest first, at most 50 pairs per break; `pairs` and `calls`/`imports` are the totals.", obj()) { _ in actions.checkDependencies() },
            tool("set_slabs_only", "Show slabs only: every island no slab claims leaves the board — for an architecture view without the scatter of bare default islands. Laid out still, so turning it off puts each back exactly where it was. The board says what is hidden, and one click brings it back.", obj(["on": boolp("true = only slabs on the board")], required: ["on"])) { a in actions.setSlabsOnly((a["on"] as? Bool) ?? true) },
            tool("set_island_style", "(set_island does this and more, in one call.) Style ANY island — a DEFAULT base (base:…) or a user slab (slab:…): its tint colour, its display NAME (shown in the panel/cards and sprayed BIG on the island floor; for a slab this renames it), and/or a CAPTION (a smaller second line sprayed UNDER the name). Empty string clears each back to the automatic look. Persisted per-repo (and in .verbinal-code/overlay.json when repo layout storage is on).", obj(["id": str("island id: base:… or slab:…"), "color": str("#RRGGBB tint, or empty to clear (optional)"), "name": str("display name / rename, or empty to restore (optional)"), "caption": str("floor caption under the name, or empty to clear (optional)")], required: ["id"])) { a in actions.setIslandStyle(a["id"] as? String ?? "", color: a["color"] as? String, name: a["name"] as? String, caption: a["caption"] as? String) },
        ]
    }

    @MainActor private static func history(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("list_commits", "The repo's recent commits (newest first): short SHA, date, author, subject.", obj(["limit": num("max commits (default 100)")])) { a in actions.listCommits(int(a["limit"]) ?? 100) },
            tool("get_commit", "One commit's subject/author/date + the repo-relative paths of the files it changed.", obj(["sha": str("commit SHA (short or full)")], required: ["sha"])) { a in actions.getCommit(a["sha"] as? String ?? "") },
            tool("highlight_commit", "Open the History tab on a commit: list its changed files and make the ones present on the CodeWorld board glow amber.", obj(["sha": str("commit SHA (short or full)")], required: ["sha"])) { a in actions.highlightCommit(a["sha"] as? String ?? "") },
            tool("clear_commit_highlight", "Clear the commit selection + its affected-file outlines.", obj()) { _ in actions.clearCommitHighlight() },
            tool("view_repo_at_commit", "Time-travel: reconstruct the CodeWorld board as the repo was at this commit (pauses the file watcher). Use return_to_live to come back.", obj(["sha": str("commit SHA (short or full)")], required: ["sha"])) { a in actions.viewRepoAt(a["sha"] as? String ?? "") },
            tool("return_to_live", "Leave history time-travel and reload the live working tree (resumes the watcher).", obj()) { _ in actions.returnToLive() },
        ]
    }

    @MainActor private static func spray(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("set_spray", "Paint a short graffiti tag on a file's box. Palette index: 0 red, 1 orange, 2 yellow, 3 green, 4 cyan, 5 pink, 6 white, 7 blue, 8 purple, 9 teal, 10 brown, 11 slate.", obj(["path": str("repo-relative file path"), "text": str("up to 3 characters"), "color": num("palette index 0..11 (default 6 = white)")], required: ["path", "text"])) { a in actions.setSpray(a["path"] as? String ?? "", a["text"] as? String ?? "", int(a["color"])) },
            tool("mark_files", "MARK many files at once — the GUI Selection tab's bulk Mark menu: spray (a named palette colour; initials auto-derived per filename), body COLOUR (#RRGGBB — paints the WHOLE box solid), and/or SHAPE (e.g. Cone, Sphere, Shard — the file renders as that solid glyph). One rebuild for the batch. Empty string clears that mark. Pass repo-relative paths / file: ids, or omit `files` to mark the current selection. Marks persist per-repo (and ride in .verbinal-code/marks.json when repo layout storage is on).", obj(["files": ["type": "array", "items": ["type": "string"], "description": "file paths or file: NodeIDs; omit to use the current selection"], "spray": str("spray colour name: red|orange|yellow|green|cyan|pink|white|blue|purple|teal|brown|slate, or empty to clear (optional)"), "color": str("#RRGGBB solid body colour, or empty to clear (optional)"), "shape": str("glyph shape label (e.g. Cone, Sphere, Shard, Cylinder, Pyramid), or empty to reset to Box (optional)")]))
                { a in actions.markFiles((a["files"] as? [String]) ?? [], spray: a["spray"] as? String, color: a["color"] as? String, shape: a["shape"] as? String) },
            tool("clear_spray", "Remove the graffiti tag from a file's box.", obj(["path": str("repo-relative file path")], required: ["path"])) { a in actions.clearSpray(a["path"] as? String ?? "") },
        ]
    }

    @MainActor private static func edit(_ actions: AppActions) -> [VerbinalTool] {
        [
            tool("apply_edit", "GUARDED: write a repo file's full content on disk — overwrites an existing file, or creates a new one (and any missing folders on its path) inside the repository.", obj(["path": str("repo-relative file path"), "content": str("new full file content")], required: ["path", "content"])) { a in actions.applyEdit(a["path"] as? String ?? "", a["content"] as? String ?? "") },
            tool("save_file", "GUARDED: save the currently-open editor document to disk.", obj()) { _ in actions.saveFile() },
            tool("rename_symbol", "GUARDED: rename a symbol repo-wide — every whole-word occurrence outside strings/comments (per-file tokenization protects literals). apply=false (default) NEVER writes: every flavor (including scope-safe locals) parks as a preview in the app's Search tab with the plan returned as JSON; apply=true performs it (the open file transforms in its buffer, other files write atomically; a preview that outlived edits to its files refuses and must be re-planned). Without path+line context, same-named symbols rename together.", obj(["name": str("current identifier"), "to": str("new identifier"), "apply": boolp("false = preview (default), true = perform"), "path": str("caret context file — with `line`, a Python local/param renames SCOPE-SAFELY inside its function only (optional; `from` is accepted as an alias)"), "from": str("alias for `path` (find_callers/move_function use `from` — both work here)"), "line": num("caret context 1-based line (optional)")], required: ["name", "to"])) { a in actions.renameSymbol(a["name"] as? String ?? "", to: a["to"] as? String ?? "", apply: (a["apply"] as? Bool) ?? false, path: (a["path"] ?? a["from"]) as? String, line: int(a["line"])) },
            tool("move_function", "GUARDED: move a function's source block to ANOTHER FILE — the CodeWorld refactor (its glyph re-homes to the target file's island after re-analysis). Textual and explicit: imports/references are the caller's to reconcile. apply=false (default) previews the landing; apply=true performs (open buffers transform in place; a new target file is created, directories included).", obj(["function": str("function name (exact); `name` is accepted as an alias"), "name": str("alias for `function` (rename_symbol/find_definitions use `name` — both work here)"), "from": str("source path — disambiguates same-named definitions (optional)"), "to": str("target repo-relative path (created if new)"), "after_line": num("insert after this 1-based line (0 = top; omit = end of file)"), "apply": boolp("false = preview (default), true = perform")], required: ["to"])) { a in actions.moveFunction((a["function"] ?? a["name"]) as? String ?? "", from: a["from"] as? String, to: a["to"] as? String ?? "", afterLine: int(a["after_line"]), apply: (a["apply"] as? Bool) ?? false) },
            tool("extract_function", "GUARDED: extract body lines of a PYTHON function into a new sibling function above it — dataflow decides the parameters (names read that were bound earlier) and returns (names bound that are read after); `self` makes it a method. Refuses selections containing return/yield. apply=false previews the inferred signature.", obj(["path": str("repo-relative Python file"), "start": num("first selected line, 1-based (inside ONE function's body)"), "end": num("last selected line, inclusive"), "name": str("the NEW function's name (`new_name` is accepted as an alias)"), "new_name": str("alias for `name`"), "apply": boolp("false = preview (default), true = perform")], required: ["path", "start", "end"])) { a in actions.extractFunction(a["path"] as? String ?? "", int(a["start"]) ?? 0, int(a["end"]) ?? 0, name: (a["name"] ?? a["new_name"]) as? String ?? "", apply: (a["apply"] as? Bool) ?? false) },
            tool("edit_lines", "GUARDED: the Edit menu's structured line operations, agent form — the SAME engine the ⌘/ ⌘] ⌥⌘↑ ⌘D ⌃⇧K keys use. Operates on the open buffer when `path` is the open file (dirty-safe), else on disk. APPLIES IMMEDIATELY — unlike rename/move/extract there is no preview mode. Refuses past-EOF starts and backwards ranges.", obj(["path": str("repo-relative file path"), "op": str("toggle_comment | indent | outdent | move_up | move_down | duplicate | delete"), "start": num("first line, 1-based"), "end": num("last line, inclusive (default = start)")], required: ["path", "op", "start"])) { a in actions.editLines(a["path"] as? String ?? "", a["op"] as? String ?? "", int(a["start"]) ?? 0, int(a["end"])) },
        ]
    }

    /// Showing the person — Verbinal's UI pointer (UIPointerTools.swift). Each waits on the screen (`live`).
    @MainActor private static func showing() -> [VerbinalTool] {
        let ui = UIPointerService.shared
        func live(_ name: String, _ desc: String, _ schema: [String: Any], _ run: @escaping @MainActor ([String: Any]) async -> String) -> VerbinalTool {
            VerbinalTool(name: name, description: desc, inputSchema: schema,
                         invoke: { _ in ToolOutcome.fail("\(name) reads the screen: call it over an MCP connection") }, live: run)
        }
        let all: [String: Any] = ["type": "object", "properties": ["kind": ["type": "string", "enum": ["interactive", "text", "all"]],
                                                                   "screen": ["type": "string"], "contains": ["type": "string"]],
                                  "additionalProperties": false,
                                  "description": "Ring every control on screen — or those of a `kind`, a `screen`, or with words they `contains`."]
        return [
            live("list_ui_targets", "Everything on screen you can point at or hint — every control the person can see, by what it is (`kind`) and what it says (`name`), with its `id`, `screen` and position (`at`: x, y, width, height in its window's points). `stable: true` ids are hand tags that hold across runs; the others hold while the screen stays as listed. By default the controls (`kind: interactive`) in the window in front — Settings or a sheet when one is open; `kind: all` adds text, images and areas, `window: all` every window. A folded section or a menu is listed `closed: true`; a hidden panel in `hiddenPanels` and windows open_ui opens by name in `opensByName`. What is scrolled away comes with `includeScrolled` (`inSight: false`) — a hint on it scrolls it into view. 200 at a time: pass `next` back as `cursor`. These are the app's interface — CodeWorld's glyphs are find_nodes / select_node, and capture_view shows the window.",
                 obj(["kind": ["type": "string", "enum": ["interactive", "text", "all", "menu"], "description": "interactive (default): the controls; text; all: everything the person can see; menu: the menu bar's items, each with its key and whether it is available now."],
                      "screen": str("Only this screen's elements, by prefix (\"main\", \"settings.agent\", \"window.session-logs\")."),
                      "contains": str("Only elements whose id or name holds these words."),
                      "window": ["type": "string", "enum": ["front", "all"], "description": "front (default): the window in front; all: every window."],
                      "includeScrolled": boolp("Also list what is scrolled out of sight (`inSight: false`)."),
                      "limit": ["type": "integer", "minimum": 1, "maximum": 500, "description": "At most this many (default 200)."],
                      "cursor": str("`next` from the last answer.")])) { await ui.listTargets($0) },
            live("point_at_ui", "Show the person where something is: a ring round it and your short `message` beside it — the answer to \"where is that setting?\" being the app pointing at it. Name it by its id or the words on it (list_ui_targets lists what is on screen); scrolled out of sight, it is scrolled into view first. A name matching none — or two equally — points at nothing and returns the candidates, and the closed sections or menus it may be behind, instead of guessing. Each call adds a hint (the same element twice replaces its hint); show_ui_hints puts several up at once. It stays `seconds` (default 8), or with `untilClosed` until the person closes it. It shows; it never clicks or changes anything — pointing at a button is safe, and the person decides.",
                 obj(["target": ["type": "string", "minLength": 1, "description": "An element's id or name."],
                      "message": ["type": "string", "maxLength": 280, "description": "A short sentence shown beside it."],
                      "title": ["type": "string", "maxLength": 60, "description": "A heading over the message."],
                      "seconds": ["type": "number", "minimum": 2, "maximum": 120, "description": "How long the hint stays (default 8)."],
                      "untilClosed": boolp("No countdown: it waits for the person to close it.")], required: ["target"])) { await ui.pointAt($0) },
            live("show_ui_hints", "Show the person several things at once — a ring round each, and for a hint with `text` (and an optional `title`) a bubble with your words beside it. Name each `target` as point_at_ui does; one matching none, or two equally (`several: true`), comes back in `missing` with what there is. `all` rings every control on screen (or every one of a `kind`, `screen`, or with words it `contains`) — a map of the screen; with `hints`, their bubbles go on top. Bubbles never overlap each other or a hinted element; past twelve, or with no room, the words go to a numbered hint list and the element gets a badge (`as: list`). `numbered` numbers them, for a tour; `dim` shades the rest of the window. `mode: add` (default) keeps the hints already up, `replace` clears them first. Hints go after `seconds` (2–120; default 8 with words, 15 for rings), when the person closes one or presses Esc, when their element scrolls out of sight, or when the screen changes; `untilClosed` waits for the person. It shows; it never clicks or changes anything.",
                 obj(["hints": ["type": "array", "maxItems": 100, "description": "What to show, each by its target — with words for a bubble, without for a ring.", "items": ["type": "object", "required": ["target"], "additionalProperties": false,
                                  "properties": ["target": ["type": "string", "minLength": 1, "description": "An id or a name from list_ui_targets."],
                                                 "text": ["type": "string", "maxLength": 280, "description": "Your words beside it."],
                                                 "title": ["type": "string", "maxLength": 60, "description": "A heading over the words."],
                                                 "style": ["type": "string", "enum": ["bubble", "ring"], "description": "bubble (default with text) or ring alone."]]]],
                      "all": all,
                      "mode": ["type": "string", "enum": ["add", "replace"], "description": "add (default) keeps the hints up; replace clears them first."],
                      "numbered": boolp("Number them, for a tour."),
                      "dim": boolp("Shade the rest of the window."),
                      "seconds": ["type": "number", "minimum": 2, "maximum": 120, "description": "How long they stay (default 8 with words, 15 for rings)."],
                      "untilClosed": boolp("Wait for the person to close them.")])) { await ui.showHintsTool($0) },
            tool("clear_ui_hints", "Take hints down: one `set` (as show_ui_hints answered it), the hints on some `targets`, or, with neither, every hint.",
                 obj(["set": str("A set id from show_ui_hints or point_at_ui."),
                      "targets": ["type": "array", "items": ["type": "string"], "description": "Take down the hints on these elements, by id or name."]])) { ui.clearHints($0) },
            live("select_ui", "Select what the person's click would: a list's entry, a tab, a segment or a radio button — by its id or name (list_ui_targets). View state only: it never presses a button that acts, and an entry that does not select says so. Settings' tabs are open_settings; the right panel's are set_panel_tab.",
                 obj(["target": ["type": "string", "minLength": 1, "description": "The entry, tab or segment, by id or name."]], required: ["target"])) { await ui.select($0) },
            live("open_ui", "Open, as the person's click would: a folded section or a menu (listed `closed: true`), a hidden panel (`hiddenPanels`: the Inspector), what a control opens by that control's `opens` (the robot's “AI Agent”, “Lights”, “CodeWorld Controls”, “Connected Assistants”) — pressed once, nothing inside chosen — or a window by its name (`opensByName`: Main Window, Session Logs, Pending Changes, About Verbinal Code). It answers what appeared (`inside`). A menu then waits for the person. A tab is navigated to (set_panel_tab, open_settings), never opened.",
                 obj(["target": ["type": "string", "minLength": 1, "description": "What to open, by id or name."]], required: ["target"])) { await ui.setOpen($0, open: true) },
            live("close_ui", "Close what open_ui opens — a section, a menu, a panel — or what is shown in front (`presented` in list_ui_targets; \"front\" is the front one), as the person's Esc or Cancel would: nothing in it is chosen. \"Settings\" closes Settings.",
                 obj(["target": ["type": "string", "minLength": 1, "description": "What to close, by id or name."]], required: ["target"])) { await ui.setOpen($0, open: false) },
            tool("open_settings", "Open Settings — at a `section` (general | agent | mcpClients | about), or where the person left it — to show where something is set: point_at_ui then points at it. It never changes a setting; that is the person's.",
                 obj(["section": str("general | agent | mcpClients | about")])) { ui.openSettings($0) },
            tool("close_settings", "Close Settings.", obj()) { _ in ui.closeSettings() },
            tool("navigate_to", "Go where the Go menu goes: `home` (the camera's home view, ⌘0) or an area of the right panel — Files, Code, Search, Legend, Selection, History, Bases, Slabs, Flows (⌘1…) — showing the Inspector if it is hidden. Then point_at_ui shows something there.",
                 obj(["area": str("home | files | code | search | legend | selection | history | bases | slabs | flows (or the menu's title)")], required: ["area"])) { ui.navigate($0) },
            tool("copy_to_clipboard", "Put `text` on the person's clipboard — a node id, a path, a snippet, a command — for them to paste. `copied: false` means the clipboard refused it.",
                 obj(["text": ["type": "string", "minLength": 1, "maxLength": 100000, "description": "What to copy."]], required: ["text"])) { ui.copy($0) },
        ]
    }

    /// The activity bar — Verbinal's list_activity and its pause / resume / retry, plus get_job_status.
    @MainActor private static func activity() -> [VerbinalTool] {
        let registry = TaskRegistry.shared
        let id: [String: Any] = ["type": "integer", "description": "The task's `id` from list_activity."]
        let reason = str("Why, in a sentence — the bar shows it.")
        return [
            tool("list_activity", "What the app is doing — the activity bar at the bottom of the window: its slow work (opening a repository through its phases, analysing again), newest first, each with who started it (`startedBy`: the person, an assistant — `agent` names it — or the app), its `id`, its stage while running (\"Resolving call graph\") and, when it counts, how far it has got (`done` of `total`), how long it has taken, and a failure's reason (`message`) — readable here after its alert is gone. A failed one that can be tried again is `retryable` (retry_activity, or Retry on the bar); one that can wait is `pausable`. Finished work stays until the person clears it. For everything that happened while you are connected, with why, read get_session_log.",
                 obj(["limit": ["type": "integer", "minimum": 1, "maximum": 60, "description": "How many (default 20)."]])) { a in
                ActivityTools.list(registry, limit: (a["limit"] as? NSNumber)?.intValue)
            },
            tool("get_job_status", "One task on the activity bar, as it stands now — by its `id` from list_activity: status, stage, how far, how long, why it failed.",
                 obj(["id": id], required: ["id"])) { a in ActivityTools.status(registry, id: (a["id"] as? NSNumber)?.intValue ?? -1) },
            tool("pause_activity", "Pause a task that can wait (`pausable` in list_activity) where it is, as the person's Pause on the bar does; it stays paused until someone resumes it. The bar says your assistant paused it. Answers the task as it now stands.",
                 obj(["id": id, "reason": reason], required: ["id"])) { a in ActivityTools.act(registry, "pause", id: (a["id"] as? NSNumber)?.intValue ?? -1, why: a["reason"] as? String) },
            tool("resume_activity", "Resume a paused task — as the person's Resume does. A task the person paused was their choice: resume it only when they ask.",
                 obj(["id": id, "reason": reason], required: ["id"])) { a in ActivityTools.act(registry, "resume", id: (a["id"] as? NSNumber)?.intValue ?? -1, why: a["reason"] as? String) },
            tool("retry_activity", "Try a failed task again now (`retryable` in list_activity — a repository that failed to open is opened again), as the person's Retry on the bar does. The new attempt is a task of its own.",
                 obj(["id": id], required: ["id"])) { a in ActivityTools.act(registry, "retry", id: (a["id"] as? NSNumber)?.intValue ?? -1, why: nil) },
        ]
    }

    /// The AI Guide — Verbinal's AIGuideManagementTools. Reading is free; every change is "What every assistant is told",
    /// which always waits for the person (it changes what every later assistant reads).
    @MainActor private static func aiGuide() -> [VerbinalTool] {
        let guide = AIGuideService.shared
        func done(_ work: () throws -> String) -> String {
            do { return try work() } catch { return ToolOutcome.fail(error.localizedDescription) }
        }
        func entry(_ g: AIGuideEntry) -> [String: Any] {
            ["id": g.id.uuidString, "name": g.name, "description": g.description, "hasBody": g.body != nil]
        }
        return [
            tool("list_guide_tools", "The person's AI Guide: their guide tools — read-only tools every assistant sees, each answering with the person's standing instructions when called (id, name, description, whether it has a body) — and the tools whose description they rewrote (`described`). Call a guide by its name to read it.",
                 obj()) { _ in
                let json: [String: Any] = ["guides": guide.guides.map(entry), "described": guide.overrides.keys.sorted()]
                return (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            },
            tool("add_guide_tool", "Propose a guide tool — standing instructions for every later assistant session: a `name` (it becomes a tool; it may not be a built-in tool's), a one-line `description`, and the `body` a call answers. Always waits for the person.",
                 obj(["name": str("letters, numbers, spaces or _ — becomes the tool's name"),
                      "description": str("one line: what it is for (≤ 600 characters)"),
                      "body": str("the instructions a call answers (≤ 4000 characters)")], required: ["name", "description"])) { a in
                done { "added the guide " + (try guide.addGuide(name: a["name"] as? String ?? "", description: a["description"] as? String ?? "", body: a["body"] as? String)).name }
            },
            tool("update_guide_tool", "Propose a change to one of the person's guides — by its id or name (`guide`, from list_guide_tools): a new `name`, `description` or `body` (what is left out stays). Always waits for the person.",
                 obj(["guide": str("the guide's id or name"), "name": str("a new name"), "description": str("a new description"), "body": str("new instructions")], required: ["guide"])) { a in
                done {
                    guard let g = guide.guide(a["guide"] as? String ?? "") else { throw AIGuideError.unknownGuide(a["guide"] as? String ?? "") }
                    try guide.updateGuide(id: g.id, name: a["name"] as? String ?? g.name, description: a["description"] as? String ?? g.description,
                                          body: a["body"] as? String ?? g.body)
                    return "updated the guide \(guide.guide(a["name"] as? String ?? g.name)?.name ?? g.name)"
                }
            },
            tool("delete_guide_tool", "Propose deleting one of the person's guides, by its id or name (`guide`). Always waits for the person.",
                 obj(["guide": str("the guide's id or name")], required: ["guide"])) { a in
                done {
                    guard let g = guide.guide(a["guide"] as? String ?? "") else { throw AIGuideError.unknownGuide(a["guide"] as? String ?? "") }
                    guide.deleteGuide(id: g.id)
                    return "deleted the guide \(g.name)"
                }
            },
            tool("set_tool_description", "Propose how a tool is described to every assistant in tools/list — the AI Guide's \"Your description\" for one of these tools (`tool`, its name). Applies on the next tools/list; connected assistants are told the list changed. Always waits for the person.",
                 obj(["tool": str("a tool's name"), "description": str("its new description (≤ 600 characters); empty restores the built-in one")], required: ["tool", "description"])) { a in
                done {
                    try guide.setOverride(tool: a["tool"] as? String ?? "", description: a["description"] as? String ?? "")
                    return "\(a["tool"] as? String ?? "") is now described as the person's AI Guide says"
                }
            },
            tool("clear_tool_description", "Propose restoring a tool's built-in description (removing the AI Guide's \"Your description\"). Always waits for the person.",
                 obj(["tool": str("a tool's name")], required: ["tool"])) { a in
                let name = a["tool"] as? String ?? ""
                guard guide.overrides[name] != nil else { return ToolOutcome.fail("\(name) has no description of the person's to clear") }
                guide.clearOverride(tool: name)
                return "\(name) is described as built in again"
            },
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
    /// One folder or several (QA3-07): a string, or an array of strings — the server checks both.
    private static func folders(_ d: String) -> [String: Any] {
        ["type": ["string", "array"], "items": ["type": "string"], "description": d]
    }
    /// The folders a call gives: a string is one.
    private static func folderList(_ v: Any?) -> [String]? {
        if let s = v as? String { return [s] }
        return (v as? [Any])?.compactMap { $0 as? String }
    }
    private static func num(_ d: String) -> [String: Any] { ["type": "number", "description": d] }
    private static func boolp(_ d: String) -> [String: Any] { ["type": "boolean", "description": d] }
    // Coerce a JSON arg to Int WITHOUT trapping: `Int.init(Double)` crashes on NaN/inf/out-of-Int-range
    // (e.g. an agent passing `limit: 1e300`), so route Doubles through the failable `Int(exactly:)`.
    private static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return d.isFinite ? Int(exactly: d.rounded()) : nil }
        if let s = v as? String { return Int(s) }
        return nil
    }
    /// Numeric ingress is FINITE-ONLY: `Double("nan")`/`"inf"` succeed in Swift, and one such value
    /// through a camera/lighting tool used to persist NaN into @Persisted floats — a black board
    /// that survives restart. Reject at the door.
    private static func dbl(_ v: Any?) -> Double? {
        let raw = (v as? Double) ?? (v as? Int).map(Double.init) ?? (v as? String).flatMap { Double($0) }
        guard let d = raw, d.isFinite else { return nil }
        return d
    }
}

extension Array where Element == VerbinalTool {
    /// These tools, in an area of the tool map.
    func `in`(_ area: String) -> [VerbinalTool] { map { var t = $0; t.area = area; return t } }
}

