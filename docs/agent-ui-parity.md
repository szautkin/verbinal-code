# AI agents in Verbinal Code — transparency, control, connectivity

Verbinal Code lets an AI assistant (Claude Desktop, Claude Code, Codex, Cursor, Gemini CLI, Windsurf, VS Code…) drive
CodeWorld and the editor over MCP — on the same terms as **Verbinal** (canfar-mac): the person sees who is connected,
decides what an assistant may change, and can read everything it did. This page is the contract: what an assistant
does, what stays the person's alone, and how to connect a client. (Design notes: `dev_info/agent-transparency-plan.md`.)

## How an assistant works here

1. **Connect.** The client launches Verbinal Code's bridge — `…/Verbinal Code.app/Contents/MacOS/Verbinal Code mcp` —
   which relays to the running app. While the app is closed the bridge still answers (the tools it listed last; a call
   says what to open); when the app comes back the assistant's connection resumes by itself.
2. **Start a session.** Before anything else: `start_session` with `agent`, `model`, `purpose`. The person sees
   *An assistant wants to start a session* — the client, how the assistant presents itself, and the **instructions for
   this session** — and allows or denies it. Until then only `start_session` and `describe_app` work (`sessionRequired`).
   A session belongs to the assistant's bridge: it survives restarts of the app; it ends after the person's idle time,
   when they end it or close the connection, or when they turn agents off — the next call says which.
3. **Change things with a `why`.** Every change takes a one-sentence `why`. Whether it applies at once or waits for the
   person is **their** setting, per kind (below). Anything that removes or resets always waits.
4. **Read the person's standing rules.** Their AI Guide comes first in the handshake and in `describe_app`; each
   guide is a read-only tool — call it by name for their whole instructions.
5. **Read your own log.** `get_session_log` — every call with its outcome, every change and why, the app's decisions
   with their rule, the person's answers — and what happened around you: the person's own changes ("You changed the
   layout — added group:…"), other assistants' changes, a repository opened or closed, files changed on disk, a file
   the person saved, a layout or marks file adopted from git. Filtered (`only`, `who`, `about`, `text`, `from` / `to`),
   incremental (`since`); `explain_log_entry` follows an entry's links.

## Finding your way

| Need | Tool | Class |
|---|---|---|
| The app's areas and how many tools each has | `list_apps` | read |
| One area's tools, one line each | `describe_app` `app` | read |
| The overview, this build, your session and connection, what you may change now | `describe_app` | read |
| A tool by what it does | `search_tools` | read |
| One tool in full: schema (with `why`), class, whether a call applies or waits right now | `man` | read |
| The window as the person sees it (main, Settings, Session Logs, Pending Changes…) | `capture_view` | read |
| CodeWorld (the 3D board) rendered at any size | `capture_scene` | read; with `path`, a new or existing file (below) |
| Every control on screen — kind, words, id, screen, position; hidden panels; windows to open | `list_ui_targets` | read |
| Show the person where something is: a ring and your words beside it | `point_at_ui` | view |
| Several hints at once — a tour (`numbered`), a map of the screen (`all`), the rest dimmed (`dim`) | `show_ui_hints` · `clear_ui_hints` | view |
| Select a tab, a segment or a list's entry, as a click would — never a button that acts | `select_ui` | view |
| Open / close a folded section, a menu, the Inspector, a popover by its control's `opens` (the robot's AI Agent, Lights, CodeWorld Controls, Connected Assistants), or a window by name (Main Window, Session Logs, Pending Changes, About) | `open_ui` · `close_ui` | view |
| Settings at a tab, to show where something is set (never changes a setting) | `open_settings` · `close_settings` | view |
| The Go menu's areas — Home, Files, Code, Search, Legend, Selection, History, Bases, Slabs, Flows | `navigate_to` | view |
| What you may be waiting on — your proposals arriving, applied (by the person or at once), rejected, withdrawn; your hints dismissed; a session ending; the repository opened, closed, changed on disk | `list_events` (`since_token`) | read |
| Put a node id, a path or a snippet on the person's clipboard | `copy_to_clipboard` | view |

The pointer is Verbinal's (accessibility read of the app's own windows, the hint overlay): it shows and navigates, and
never presses a button that acts. Hand tags (`stable: true`) hold across runs: every toolbar control — `toolbar.project`, `toolbar.back`,
`toolbar.frame`, `toolbar.tool.<select|moveFiles|move|rotate|resize>`, `toolbar.arrange`, `toolbar.snapshot`,
`toolbar.lights` (opens "Lights"), `toolbar.edit`, `toolbar.view`, `toolbar.help` (opens "CodeWorld Controls"),
`toolbar.agent` (opens "AI Agent"), `toolbar.inspector`, `toolbar.settings`, `toolbar.about`, each called by what it
does, never by its icon (`ToolbarTargetsTests`) — `panel.tabs` (an area: listed with `kind: all`), `settings.agent.allow`, `settings.agent.permission.<kind>`,
`settings.agent.snackbar`, `settings.agent.sounds`, `settings.agent.activity.clear`,
`settings.clients.claudeDesktop.register`. The *Assistant Session* window is never a target. While the screen is locked macOS's
accessibility service does not answer, and the tools say so. The system's tooltip is never read as a window, and
nothing reads the screen from inside the app's own press (AppKit runs one inline — a read there waits on the press's
lock for good): hints stop following and a read answers with the last one until the press is over
(`NoReadInsideAnActionTests`). On screen, end to end: `qa_test/run_pointer_onscreen.py --bin … --runs 3`.

Every tool has a class (`ToolClass`, enforced by `ToolClassTests`): **read** · **view** (camera, selection, panels,
highlights, appearance — applies at once, like a click) · **a change of a kind** (below) · **session**.

## What an assistant may change — the person's setting

Settings ▸ AI Agent — Verbinal's two lists, each kind **Allowed** (applies at once, logged with its why) or **Ask me**
(waits in **Pending Changes**, which says why it waits). Some calls are classed by what they touch: writing a path that
does not exist is *New files*, over an existing file *Overwrite or delete code*; removing something an assistant made
is *Remove what an assistant made*, removing the person's is *Remove notes, marks, groups, slabs and logs*.

| What adds or changes | Default | Tools |
|---|---|---|
| Layout & islands | Allowed | slabs, groups, moving files between islands, plates, island styles |
| Notes, marks & legend | Allowed | notes, sprays and marks, legend styles and overrides, pinned shapes |
| Edit code | Ask me | `save_file`, `edit_lines`, `rename_symbol`, `move_function`, `extract_function` |
| New files in the repository | Allowed | `apply_edit` or `capture_scene` (`path`) to a new path — never over a file |
| Open or switch projects | Ask me | `open_project`, `load_repo` |
| Verbinal Code's settings | Ask me | `set_watch`, `set_render_detail`, `set_folder_map`, `set_autosave`, `set_dir_excluded`, `layout_storage` |
| What every assistant is told | Always asks | `add_guide_tool`, `update_guide_tool`, `delete_guide_tool`, `set_tool_description`, `clear_tool_description` |

| What removes, replaces or stops | Default | Tools |
|---|---|---|
| Remove what an assistant made | Allowed | a removal of something an assistant made, as its record shows — never the person's |
| Remove notes, marks, groups, slabs and logs | Ask me | `delete_note`, `delete_group`, `delete_slab`, `clear_spray`, `clear_override`, `clear_category_style`, `delete_session_logs` |
| Overwrite or delete code | Ask me | `apply_edit` or `capture_scene` (`path`) over an existing file |
| Close the repository | Ask me | `close_repository` |
| Clear or reset everything at once | Ask me | `reset_layout`, `reset_plates`, `reset_legend` |

Everything an assistant makes (a note, a group, a slab, a spray, a style) is stamped with who made it — its session,
name, tool, time and why — in the project's `made-by` record, and shows a small robot beside it (slab rows, notes, the
file card's SPRAY, legend categories) with all of that on hover; removing such a thing is *Remove what an assistant
made*. With **Follow agent activity** on (Settings ▸ AI Agent ▸ Autonomy), the window goes where an assistant's change
shows.
`undo_last_change` takes back the assistant's own last change exactly — only if nothing changed after it (the person's
later work is never discarded); code edits, project switches and settings are undone in the editor, git or Settings.
Pending Changes survives a relaunch: Apply then replays the kept call.

A held call waits up to two minutes for the person: applied → the tool's own answer; rejected / withdrawn → a tool
error saying so; no answer yet → `pending` with the proposal id. `list_proposals`, `get_proposal`, `withdraw_proposal`
follow them; a session that ends withdraws what it was waiting on.

## The person's side — and the matching tools

| Where | What the person sees / does | Assistant's tool |
|---|---|---|
| *Assistant Session* window | who asks, the instructions; Allow / Deny | `start_session` asks; the answer is the person's alone |
| Board, top | "AI agent is working…" — the robot, N tool calls · last tool | — (every call shows) |
| Window, bottom: the activity bar | what the app is doing in one line (Opening x — Resolving call graph, 120 of 288), how many failed; a click lists them, newest first, who started each, a failure's reason, **Retry**, **Pause** / **Resume**, Clear Finished | `list_activity`, `get_job_status`, `retry_activity`, `pause_activity`, `resume_activity` |
| Activity bar, right | "N assistants" (robot) → Connected Assistants: client, bridge, calls; **Close** | `describe_app` → your own connection |
| Board, bottom-right | "N pending" → *Pending Changes*: Apply / Reject | `list_proposals`, `get_proposal`, `withdraw_proposal` |
| Settings ▸ AI Agent ▸ MCP Server | Allow external AI agents | — the person's alone |
| Settings ▸ AI Agent ▸ What an assistant may do without asking | Allowed / Ask me per kind; Restore Defaults | `man` / `describe_app` say what applies now |
| Settings ▸ AI Agent ▸ Autonomy | Follow agent activity; the activity snackbar; agent sounds (start / stop) | — the person's alone |
| Settings ▸ AI Agent ▸ Activity History | what assistants changed — applied, rejected, withdrawn, failed, undone — kept across relaunches (200); **Clear** | — the person's alone |
| Settings ▸ AI Agent ▸ Recent Activity | the last calls: tool, outcome, client, time — hashes and outcomes only, never arguments | — |
| Settings ▸ AI Agent ▸ Sessions | idle time; the allowed sessions; **End Session** | `describe_app` says the idle time |
| Settings ▸ AI Agent ▸ Session Instructions | the default every session window starts from | the session's instructions come with `start_session` |
| Settings ▸ AI Agent ▸ Session Logs | every session's log: All · Changes · Decisions · Failures · Calls, who / why / rule / retry on each entry, export (text / JSON Lines), delete, End Session | `get_session_log` (yours; `only`, `who`, `about`, `text`, `from`, `to`, `since`), `explain_log_entry` (causes and effects through the entry's call and proposal links), `export_session_log`, `delete_session_logs` (a change — never an open session's), `list_session_logs` |
| Settings ▸ AI Agent ▸ Diagnostics | the socket; the audit stream's command (`/usr/bin/log stream … com.codebg.Verbinal.apps.code.agent`, Copy) — every routed call: tool, class code, outcome, ms, argument hash | — |
| Settings ▸ AI Agent ▸ AI Guide ▸ Show AI Guide… | your guides — tools every assistant sees, answering with your instructions — and your description of any tool, by area, searchable | `list_guide_tools`; a guide is called by its name; changes are proposals that always wait |
| Settings ▸ MCP Clients | Diagnostics (each link, with a fix), Claude Desktop, Claude Code, other assistants, a setup prompt | — |
| Help ▸ Connect an AI Agent… · the empty window's "Set up an AI assistant…" | the setup wizard: Allow AI agents → pick your client → configure (register Claude Desktop, the Claude Code command, other clients' lines or a prompt) → verify (Diagnostics) | — |

## Every interaction — its tool, or why it is the person's alone

Every control in Verbinal Code, and what an assistant uses for it. `InteractionMatrixTests` keeps this true: every
registered tool is here, every tool named here is registered, and every item of the menu bar is here. "The person's"
means no tool does it, on purpose — the reason is given.

### Menu bar

| Menu ▸ item | Tool | Kind |
|---|---|---|
| Verbinal Code ▸ About Verbinal Code | `open_ui` "About Verbinal Code" | view |
| Verbinal Code ▸ Settings… | `open_settings` (`section`), `close_settings` | view |
| Verbinal Code ▸ Services, Hide Verbinal Code, Hide Others, Show All, Quit Verbinal Code | — the person's: macOS's own, and quitting ends every assistant's connection | — |
| File ▸ Open Folder… | `open_project`, `load_repo` (a path; the folder panel is the person's) | change: Open or switch projects |
| File ▸ New Architecture Project… (⇧⌘N) | `init_architecture_project` (in the sandboxed app the person picks the folder in the Save panel) | change: Open or switch projects |
| File ▸ Add Architecture to This Repository… | `update_blueprint` (it starts the blueprint when the repository has none, as `add_blueprint_node` and `add_blueprint_container` do) | change: Layout & islands |
| File ▸ Clear Architecture… (asks first), and the same in the Blueprint pill (`blueprint.clear`) | `remove_blueprint_container(removeParts: true)` for each foundation and `remove_blueprint_node` for each part left, in one `apply_changes` (wires and flows go with their parts) | removal |
| File ▸ Open Recent | `list_projects`, `get_current_project`, `open_project` | read; change |
| File ▸ Close Repository | `close_repository` | change: Close the repository |
| File ▸ Close Window | — the person's (`close_ui` closes what is presented over a window) | — |
| File ▸ Save | `save_file` | change: Edit code |
| File ▸ Save As… | — the person's: where a copy goes is their choice; `apply_edit` writes inside the repository | — |
| File ▸ Export Board Image… | `capture_scene` (`path`: a .png in the repository; the save panel is the person's) | change: New files, or Overwrite when the file exists |
| File ▸ Re-analyze Repo | `reanalyze` | view |
| File ▸ Auto-Save Code Edits | `set_autosave` | change: Verbinal Code's settings |
| Edit ▸ Undo, Redo | — on the board, ONE history of the layout, legend, notes and marks — the person's steps and the assistants', each named with who made it (⌘Z / ⇧⌘Z while the board has focus; the code keeps its own text undo). An assistant takes back its own last change with `undo_last_change` | — |
| Edit ▸ Delete | `delete_slab` — on the board, the slab in focus leaves the layout (an undoable step); a file glyph is never deleted | layout |
| Edit ▸ Cut, Copy, Paste, Select All | — the person's clipboard and selection; `copy_to_clipboard` puts text there | — |
| Edit ▸ Find in Project… | `search_text`; the Search tab: `navigate_to` "search" | read; view |
| Edit ▸ Find…, Find Next, Find Previous, Find and Replace…, Use Selection for Find | `search_text` (the whole project); the editor's find bar is the person's | read |
| Edit ▸ Toggle Comment, Shift Right, Shift Left, Move Line Up, Move Line Down, Duplicate Line, Delete Line | `edit_lines` (`op`: toggle_comment, indent, outdent, move_up, move_down, duplicate, delete) | change: Edit code |
| Edit ▸ Go to Line… | `open_file` (`line`) | view |
| Edit ▸ Expand Selection, Shrink Selection, Add Next Occurrence, Select All Occurrences, Complete | — the person's typing aids at their caret; an assistant edits with `edit_lines`, `apply_edit` | — |
| Edit ▸ Jump to Definition | `find_definitions` | read |
| Edit ▸ Find Callers | `find_callers` | read |
| Edit ▸ Rename Symbol… | `rename_symbol` (preview, then `apply`) | change: Edit code |
| Edit ▸ Extract Function… | `extract_function`; moving one to another file: `move_function` | change: Edit code |
| View ▸ Files View, Functions View | `set_view_mode` | view |
| View ▸ Isolated Islands (Archipelago) | `set_bases`, `cluster_into_bases` | view |
| View ▸ Spatial Plates | `set_plates` | view |
| View ▸ Volatility Galaxy | `set_galaxy` | view |
| View ▸ 3D View | `set_view_3d`, `camera_set_projection` | view |
| View ▸ Paradigm Hue | `set_paradigm_hue`, `list_paradigms` | view |
| View ▸ Little Developers ✨ · the little-developer button under the render pair (bottom right; on the Blueprint layer it shows the architect) | `set_people` | view |
| View ▸ Watch Repo for Changes | `set_watch` | change: Verbinal Code's settings |
| View ▸ Faster Git for This Repository | — the person's: it changes the repository's own git (an untracked cache in its index, git's file-watcher daemon); the app offers it when git is slow, never turns it on itself | — |
| View ▸ Show Inspector | `set_inspector_visible`, `open_ui` "Inspector" | view |
| View ▸ Show Toolbar, Customize Toolbar…, Enter Full Screen | — the person's window chrome | — |
| Go ▸ Center & Fit (⌘0) · the board's Center & Fit button (bottom right) · F with nothing selected | `camera_reset`, `navigate_to` "home" | view |
| Go ▸ Files, Code, Search, Legend, Selection, Bases, Slabs, History, Flows | `navigate_to`, `set_panel_tab` | view |
| Go ▸ Back | `camera_back` | view |
| Go ▸ Zoom In, Zoom Out | `camera_zoom` | view |
| Go ▸ Frame Selection | `frame_selection`, `camera_frame` | view |
| Window ▸ Minimize, Zoom, Bring All to Front | — the person's window management; `open_ui` "Main Window" brings it back | — |
| Help ▸ What Verbinal Code Can Do… | `describe_app`, `list_apps`, `search_tools`, `man` | read |
| Help ▸ Connect an AI Agent… (the setup wizard: allow → pick the client → configure → verify) | `open_ui` "Connect an AI Agent"; setting a client up is the person's; `open_settings` `mcpClients` | view |
| Help ▸ Verbinal Code Help, Report an Issue | — the person's: they open the website and Mail, other apps | — |

### Toolbar

| Control | Tool | Kind |
|---|---|---|
| Project (switcher) | `list_projects`, `open_project` | read; change |
| Navigate (Back · Frame) | `camera_back`, `frame_selection` | view |
| Granularity (Files · Functions) | `set_view_mode` | view |
| Tool (select · move plates · rotate · move files) | `set_move_mode`, `set_rotate_mode`; files: `move_to_island` | view; change |
| Arrange ▸ Group from Selection, Gather Group, Spread Group More, Onion Layout (All Groups), Reset Layout, Reset Plates, Re-analyze Repo | `create_group_from_selection`, `move_group`, `scatter_group`, `apply_onion_layout`, `reset_layout`, `reset_plates`, `reanalyze` | change: Layout & islands; resets: Clear or reset everything at once |
| Snapshot | `capture_scene`; the window as the person sees it: `capture_view` | read |
| Lights (mode, key position and brightness, ambient, glow) | `set_lighting`, `set_light_param`, `reset_lights` | view |
| Edit (restyle shapes on the board) | `set_edit_mode`, `set_instance_override`, `set_plate_shape` | view; change: Notes, marks & legend |
| View ▸ Layout | `set_bases`, `set_plates`, `set_galaxy`, `set_view_3d` | view |
| View ▸ Overlays (Imports, Calls, External I/O, All Links, Islands: Bundles Only) | `set_link_visibility`, `set_bundles_only` | view |
| View ▸ Overlays (Sky, Surface, Underground) | `set_tier_visibility` | view |
| View ▸ Appearance (background, material) | `set_background`, `set_material` | view |
| View ▸ Data (low-signal files: Real Size, Shrink, Hide) | `set_noise_display` | view |
| View ▸ Skip Directories | `set_dir_excluded`, `list_skipped` | change: Verbinal Code's settings |
| Inspector | `set_inspector_visible` | view |
| Help | `describe_app` | read |
| AI Agent (robot) | `open_ui` "AI Agent"; what waits: `list_proposals`, `get_proposal`, `withdraw_proposal` | view; read |
| Settings (gear) | `open_settings` | view |
| About | `open_ui` "About Verbinal Code" | view |

### CodeWorld (the board)

| Interaction | Tool | Kind |
|---|---|---|
| Drag to orbit, scroll to zoom, ⌥-drag / two-finger pan | `camera_orbit`, `camera_zoom`, `camera_pan` | view |
| Click a glyph — select it | `select_node`, `select_function`, `select_file`; `get_node` | view; read |
| ⇧ / ⌘-drag — select several | `select_nodes`, `deselect_node`, `clear_selection` | view |
| Hover — the info card | `get_node`, `classify_node`, `get_dependencies` | read |
| Fly to a node | `reveal_node` | view |
| Drag a plate · rotate it | `move_plate`, `rotate_plate`, `focus_plate` | change: Layout & islands; view |
| Read where every island is (position, height, turn, size, look, tags, bounds, its reach below and above, the collisions it is in — the amber rings) | `list_islands` | read |
| The board's status pills: “N selected” opens the list (click a row: frame it, open its code; Clear) · the git pill opens its files by state (click: fly to it, open it) · “Slabs only · N slabs (files) · N hidden (files) · Show all” | `get_current_view` (selection), `get_git_status`, `list_islands`, `set_slabs_only`; the lists themselves: `open_ui` / `close_ui` "Selection", "Git Changes" | read; view |
| The board's key (top right, folds to a chip): what its marks mean now — heights in use, link colours, a walk-through's hop and fade, collision rings | `get_current_view` (`key`) | read |
| The island card (hover an island or its name pill; click to pin): why it is an island, files · functions · lines, its files by git state, rule breaks, cycles inside, its landmark files, what it depends on and is depended on by; Explain ▸ “Copy for an assistant” | `list_islands(ids:, detail: true)` — the same summary; pinning it for the person: `open_ui island.<id>`, `close_ui` "Island Card" | read; view |
| Place / raise / turn / resize / restyle / tag any island — one or several, as one change | `set_island` (the drag, ⇧-drag, ⌥-drag, arrow keys and the island card's fields reach the same model functions) | change: Layout & islands |
| Slabs ▸ Show slabs only · the board's “N islands hidden — Show all” pill | `set_slabs_only`, `set_island` (hidden) | change: Layout & islands |
| The board's “Showing N of M files · Show all” banner (and its way back, Limit) | `set_file_limit` (`all: true`, or `limit`) | change: Settings |
| Slabs ▸ Dependency rules (add / remove a rule, the default, “N rule breaks” selects their files) · the island card's breaks | `set_dependency_rules`, `list_dependency_rules`, `check_dependencies` | change: Layout & islands; read |
| docs/architecture-recipes.md — five worked architectures, each one batch | `architecture_recipes` | read |
| Build a whole arrangement in one go — slabs, places, tags, rules — as ONE change with one undo (the person: drags and panel edits, each its own step; ⌘Z walks them) | `apply_changes` | change: by its steps — it waits unless the person allows every kind in it |
| Drag selected files onto an island · right-click an island ▸ Move here | `move_to_island`, `send_to_auto_base` | change: Layout & islands |
| Double-click a folder island — open it | `enter_island`, `close_folder` | view |
| Edit popover on a shape | `set_instance_override`, `clear_override`, `set_plate_shape` | change: Notes, marks & legend |
| Cycles highlighted | `find_cycles`, `highlight_cycles` | read; view |
| The info strip over the board | `show_info`, `hide_info` | view |
| Minimap — click or drag to move | `camera_pan`, `camera_frame` | view |
| Names on the board (View ▸ Overlays ▸ Names on the Board) — channels, packages, landmark files | `get_current_view`, `list_ui_targets` | read |
| The walk-through bar — a temporary view: Keep · Exit | `present_code_flow`, `end_code_flow` | view (temporary); change: Layout & islands for `mode: persist` and `keep: true` |
| The walk-through bar — ◀ · Play · ▶ (⌥⌘← / ⌥⌘→); each step seen from its own direction, turned clear of what would block it | `code_flow_step` (its answer says where the step is seen from; `get_current_view.codeFlow.view` how much it sees) | view |
| The walk-through bar — the camera button, “Use this view for this step” | `code_flow_step(use_current_view: true)`; a flow's `steps[].camera {azimuth, elevation}` | view |
| The walk-through bar — Save (into .verbinal-code/flows) | `save_code_flow` | change: New files (an existing flow named by `slug`: Overwrite) |
| Flows tab — the saved walk-throughs, Play | `list_code_flows`, `play_code_flow` | read; view |
| The git glow on changed files and functions, its legend pill, the file card's state line | `get_git_status` | read |
| Settings ▸ General ▸ Git glow — on/off, colours, strength, breathing, Reset | `set_git_glow` | view |
| The structure behind the board | `get_structure`, `find_nodes`, `get_repo_summary`, `get_current_view`, `list_files`, `list_functions` | read |

### Cards

| Card ▸ control | Tool | Kind |
|---|---|---|
| File card ▸ MARK (colour, shape) | `mark_files` | change: Notes, marks & legend |
| File card ▸ SPRAY (words, colour, clear) | `set_spray`, `clear_spray` | change: Notes, marks & legend; removal |
| Function card ▸ open, callers, definition | `open_file`, `find_callers`, `find_definitions` | view; read |
| Plate card ▸ focus, shape | `focus_plate`, `set_plate_shape` | view |

### Blueprint (planning an architecture before its code)

A blueprint is `.verbinal-code/architecture.json`, committed with the code it plans. Each planned part is shown as a
slab of its own, with its role's silhouette standing on it as a ghost until code stands there. So a part moves, is
selected and framed with the island tools (`set_island`, `move_plate`, `camera_frame`), and its name pill opens its card
(`open_ui island.slab:bp-<id>`). Every control below edits through the same tool an assistant calls.

| Interaction | Tool | Kind |
|---|---|---|
| The blueprint — its parts, wires, lint, build order, roles | `get_blueprint` | read |
| Add a planned part (its ghost appears on its own slab, on its role's tier) | `add_blueprint_node` | change: Layout & islands |
| Wire two parts (an arc, beads running the way the data goes, what travels named on it) | `connect_blueprint_nodes` | change: Layout & islands |
| Change a part — name, role, intent, contracts, where its code lives, its prompt, “building” | `update_blueprint_node` | change: Layout & islands |
| Remove a part (its slab, its wires, a flow it started) | `remove_blueprint_node` | removal (an assistant's own part: Remove what an assistant made) |
| Change a wire — what travels, failure and cancel policy, ports, kind | `update_blueprint_edge` | change: Layout & islands |
| Remove a wire | `remove_blueprint_edge` | removal |
| The project — name, summary, system-wide invariants, stack notes, named flows | `update_blueprint` | change: Layout & islands |
| The roles a part can play, with their system prompts; a broken shape file and why | `list_shape_catalog` | read |
| Add a role (the project's, committed; or the person's own) | `register_shape_type` | change: New files (an existing project shape: Overwrite; global: Settings) |
| Build a whole chain in one change, one undo | `apply_changes` with the tools above | change: Layout & islands |
| Compile — PSL specs, ARCHITECTURE.md, IMPLEMENTATION_PLAN.md into spec/; the blueprint's dependency rules; a walk-through per flow | `compile_blueprint` | change: New files (once spec/ exists: Overwrite) |
| The dock (`blueprint.dock.<role>`) — add a part of that role; its card opens | `add_blueprint_node` | change: Layout & islands |
| The dock — Blueprint · Both · Code (`blueprint.dock.layer`) | — the person's view (`get_current_view` shows the board as it is) | — |
| The dock — Compile, with the lint's count (`blueprint.dock.compile`) | `compile_blueprint` | change: New files |
| The part's card (`board.blueprintCard`) — name, what to build, contracts, the part's own prompt | `update_blueprint_node` | change: Layout & islands |
| The part's card — Connect →, then a click on the next part; what travels on it (`blueprint.wireLabel`) | `connect_blueprint_nodes`, `update_blueprint_edge` | change: Layout & islands |
| The part's card — Open .psl · Delete | `open_file` · `remove_blueprint_node` | view · removal |
| The Blueprint pill (`board.blueprint`) — its gaps and its parts; a row opens that part | `get_blueprint`; `open_ui` "board.blueprint" | read; view |
| An empty blueprint's cue — Load the sign-up example (`blueprint.example`) | `init_architecture_project(starter: signup)`, or `apply_changes` | change |
| An empty blueprint's cue — Suggest from This Repository's Code… (`blueprint.suggest`), and its review window (`blueprint.suggest.parts`, `blueprint.suggest.grouped`, `blueprint.suggest.add`) | `list_bases` for the islands and their links, then `add_blueprint_container` for the foundations, `add_blueprint_node` (with `boundPaths` and `container`) and `connect_blueprint_nodes`: an assistant drafts its own | change: Layout & islands |
| What to build, in what order; one part's build packet | `get_build_plan`, `get_build_packet` | read |
| Containers (C4 level 1 districts: a tinted platform round its parts; a monolith when collapsed) — add, change, remove | `add_blueprint_container`, `update_blueprint_container`, `remove_blueprint_container` | change: Layout & islands; removal (the parts stay) |
| A foundation's right-click menu and its Customize panel — Remove (Keep Pieces) (`blueprint.foundation.remove`) · Delete with its pieces (`blueprint.foundation.deleteWithParts`) | `remove_blueprint_container` · `remove_blueprint_container(removeParts: true)` | removal · removal |
| Re-compose the parts by a pattern (pipeline, vertical slices, layered, hexagonal, hub and spoke), then frame them | `arrange_blueprint` | change: Layout & islands (one undo step) |
| The 3-D composition checked for legibility — labels hidden or clipped, shapes occluding each other, islands colliding | `audit_blueprint_composition` | read |
| A curated shape pack into the project (e.g. the web full-stack pack) | `register_shape_pack` | change: New files |
| Level of detail (overview · detailed), the layer (Blueprint · Both · Code), the label switches (containers, parts, wires) | `set_blueprint_detail` | view |
| Each part's lifecycle on the board (ghost · breathing ghost · its code), its card's file and test counts and broken rules, the pill's “built” and “broken rules” | `verify_blueprint` | read |
| The part's card — Play (the walk-through it is in) | `play_code_flow` (a compiled flow), `present_code_flow` | view |

### Right panel

| Tab ▸ control | Tool | Kind |
|---|---|---|
| Files ▸ the tree, a file | `list_files`, `select_file`, `open_file` | read; view |
| Code ▸ the editor (read, edit, save) | `read_file`, `apply_edit`, `edit_lines`, `save_file` | read; change: Edit code |
| Code ▸ diagnostics | `list_diagnostics`, `reveal_diagnostic` | read; view |
| Code ▸ Auto-save | `set_autosave` | change: Verbinal Code's settings |
| Search ▸ the project search | `search_text` | read |
| Search ▸ a rename's preview, Apply | `rename_symbol` | change: Edit code |
| Legend ▸ a category's style, colour, on/off | `set_category_style`, `set_category_color`, `clear_category_style` | change: Notes, marks & legend |
| Legend ▸ function types, roles | `set_function_type_style`, `set_construct` | change: Notes, marks & legend |
| Legend ▸ modules (promote a folder) | `promote_directory` | change: Layout & islands |
| Legend ▸ Reset legend to defaults | `reset_legend` | change: Clear or reset everything at once |
| Selection ▸ marks, sprays, shapes | `mark_files`, `set_spray`, `set_instance_override` | change: Notes, marks & legend |
| Selection ▸ slab, island | `assign_to_slab`, `unassign_from_slab`, `move_to_island`, `send_to_auto_base` | change: Layout & islands |
| Selection ▸ groups | `create_group`, `add_to_group`, `remove_from_group`, `rename_group`, `delete_group`, `list_groups`, `select_group` | change; read |
| Selection ▸ notes (add, delete) | `add_note`, `update_note`, `delete_note`, `list_notes` | change: Notes, marks & legend; removal |
| Bases ▸ the islands, collapse, focus, hide | `list_bases`, `set_base_collapsed`, `collapse_all_bases`, `focus_base`, `set_dir_excluded` | read; view; change |
| Click an island — focus it (camera fits, others dim, the breadcrumb “World › island”) · the breadcrumb's segments · Esc steps out | `focus_base` (files: true selects its files), `step_out`, `get_current_view` (`focus`) | view; read |
| Double-click an island / its card's Dissect / right-click ▸ Dissect / Return on a focused island — the island becomes the stage; the breadcrumb's Explode (card, right-click) sets its districts apart | `dissect_island` (explode), `step_out` puts it back together | view |
| On a dissected island: hover a district (outlined, its card), click it — focus (the breadcrumb gains it, with its numbers and landmarks), double-click / right-click ▸ Dissect — its own folders apart | `list_districts`, `focus_district` (dissect), `step_out`, `get_current_view` (`focus`) | read; view |
| Bases ▸ island style | `set_island_style` | change: Layout & islands |
| Slabs ▸ + Add, a slab's filter (`under`: one folder or several, each a token — ↵ adds, × removes), colour, order, shape and size, delete | `create_slab`, `update_slab`, `set_slab_color`, `set_slab_order`, `set_slab_geometry`, `delete_slab`, `list_slabs` | change: Layout & islands; removal |
| Slabs ▸ Store layout in repo | `layout_storage` | change: Verbinal Code's settings |
| History ▸ commits, one highlighted, the repository at it, back to live | `list_commits`, `get_commit`, `highlight_commit`, `clear_commit_highlight`, `view_repo_at_commit`, `return_to_live` | read; view |

### Windows and Settings

| Where ▸ control | Tool | Kind |
|---|---|---|
| Activity bar ▸ the line, the list, Retry, Pause, Resume | `list_activity`, `get_job_status`, `retry_activity`, `pause_activity`, `resume_activity` | read; view |
| Activity bar ▸ N assistants | `describe_app` (your own connection) | read |
| Settings ▸ General ▸ Watch, Render (Detailed · Optimized), Auto-save | `set_watch`, `set_render_detail` (older name: `set_folder_map`), `set_autosave` | change: Verbinal Code's settings |
| The board's render buttons under the projection globe: the cathedral (Detailed — every file, full light) and the house (Optimized — folders as shapes, lighter light) | `set_render_detail` (`mode`), `get_current_view` (`render`) | change: Verbinal Code's settings |
| Settings ▸ General ▸ Show the Control Hints Again | — the person's: hints for their first minutes | — |
| Settings ▸ AI Agent ▸ every section | see *The person's side* above — the switch, permissions, sessions and autonomy are the person's; logs: `get_session_log`, `explain_log_entry`, `export_session_log`, `delete_session_logs`, `list_session_logs`; the AI Guide: `list_guide_tools`, `add_guide_tool`, `update_guide_tool`, `delete_guide_tool`, `set_tool_description`, `clear_tool_description` | read; change |
| Settings ▸ MCP Clients | — the person's: setting up a client is done from outside an assistant's session | — |
| Assistant Session window ▸ Allow, Deny | `start_session` asks; the answer is the person's alone | — |
| The Terms of Use gate (first launch, and whenever the Terms change) ▸ the agree box, I Agree, Quit | — the person's alone: no tool ticks the box (`select_ui` selects tabs, segments, rows — never a toggle) | — |
| Settings ▸ About ▸ Terms of Use (the Terms the person accepted, read-only) | `open_ui` / `close_ui` "Terms of Use" | view |
| Pending Changes ▸ Apply, Reject | `list_proposals`, `get_proposal`, `withdraw_proposal`; `list_events` says when it is decided | read |
| Your own change, taken back | `undo_last_change` | change: Remove what an assistant made |
| Where the person is, shown | `list_ui_targets`, `point_at_ui`, `show_ui_hints`, `clear_ui_hints`, `select_ui`, `open_ui`, `close_ui`, `copy_to_clipboard` | read; view |
| The person's code, changed by an assistant | `apply_edit`, `save_file`, `move_function`, `edit_lines` | change: Edit code / New files / Overwrite |
| A session | `start_session` | session |

## Intentionally not exposed

- **Approving a session, Apply / Reject, End Session, Close** — the person's decisions; an assistant asks, never answers.
- **Permissions, the agent switch, the banner and sounds** — what an assistant may do stays a person's choice; tools
  report the settings, never set them.
- **Clearing Activity History** — the person's record; an assistant may ask to delete session logs
  (`delete_session_logs`, which asks by default and never touches an open session's).

## Connecting a client

Every client launches the same bridge: command `/Applications/Verbinal Code.app/Contents/MacOS/Verbinal Code`, args
`["mcp"]`, name `verbinal-code` (Settings ▸ MCP Clients shows the exact path on this Mac, with Copy buttons).

| Client | Where | Entry |
|---|---|---|
| Claude Desktop | `~/Library/Application Support/Claude/claude_desktop_config.json` | Settings ▸ MCP Clients ▸ Register with Claude Desktop (writes it, keeps a backup) |
| Claude Code | command | `claude mcp add --transport stdio --scope user verbinal-code -- '<path>' 'mcp'` |
| OpenAI Codex | `~/.codex/config.toml` | `[mcp_servers.verbinal-code]` · `command = "<path>"` · `args = ["mcp"]` |
| Cursor | `~/.cursor/mcp.json` | `{ "mcpServers": { "verbinal-code": { "command": "<path>", "args": ["mcp"] } } }` |
| Gemini CLI | `~/.gemini/settings.json` | as Cursor |
| Windsurf | `~/.codeium/windsurf/mcp_config.json` | as Cursor |
| VS Code (GitHub Copilot) | `mcp.json` | `{ "servers": { "verbinal-code": { "type": "stdio", "command": "<path>", "args": ["mcp"] } } }` |

Then restart the client, and turn on **Allow external AI agents** in Verbinal Code. Settings ▸ MCP Clients ▸
Diagnostics checks each link — agents allowed, server running, a bridge can find it, the Claude Desktop entry, leftover
sockets, a live round trip — and fixes what it can.

**MCP versions** (as Verbinal speaks them): 2024-11-05, 2025-03-26, 2025-06-18 and 2025-11-25, negotiated at
`initialize` (an unknown one is answered with 2025-11-25); and the stateless 2026-07-28 — each request declares its
version in `_meta`, `server/discover` stands in for the handshake, results carry `resultType`, the server's identity and
(for lists) `ttlMs`. A declared version not spoken is refused with -32022, naming those that are. The bridge answers
the same while the app is closed.

**Tracing a bridge.** `VERBINAL_MCP_TRACE=1` in the client's environment traces each frame the bridge relays to the
client's log — direction, method, id, size; never the content.

**Development.** A `swift run` binary (never the packaged app) honours `VERBINAL_MCP_AUTOAPPROVE=1`: sessions are
allowed and changes applied without asking, and every log entry says so — for the QA harnesses in `qa_test/`.
