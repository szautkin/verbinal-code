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
| CodeWorld (the 3D board) rendered at any size | `capture_scene` | read |
| Every control on screen — kind, words, id, screen, position; hidden panels; windows to open | `list_ui_targets` | read |
| Show the person where something is: a ring and your words beside it | `point_at_ui` | view |
| Several hints at once — a tour (`numbered`), a map of the screen (`all`), the rest dimmed (`dim`) | `show_ui_hints` · `clear_ui_hints` | view |
| Select a tab, a segment or a list's entry, as a click would — never a button that acts | `select_ui` | view |
| Open / close a folded section, a menu, the Inspector, or a window by name (Main Window, Session Logs, Pending Changes, About) | `open_ui` · `close_ui` | view |
| Settings at a tab, to show where something is set (never changes a setting) | `open_settings` · `close_settings` | view |
| The Go menu's areas — Home, Files, Code, Search, Legend, Selection, History, Bases, Slabs | `navigate_to` | view |
| What you may be waiting on — your proposals arriving, applied (by the person or at once), rejected, withdrawn; your hints dismissed; a session ending; the repository opened, closed, changed on disk | `list_events` (`since_token`) | read |
| Put a node id, a path or a snippet on the person's clipboard | `copy_to_clipboard` | view |

The pointer is Verbinal's (accessibility read of the app's own windows, the hint overlay): it shows and navigates, and
never presses a button that acts. Hand tags (`stable: true`) hold across runs: `toolbar.agent` (opens the "AI Agent"
popover), `toolbar.settings`, `toolbar.about`, `panel.tabs`, `settings.agent.allow`, `settings.agent.permission.<kind>`,
`settings.agent.snackbar`, `settings.agent.sounds`, `settings.agent.activity.clear`,
`settings.clients.claudeDesktop.register`. The *Assistant Session* window is never a target. While the screen is locked macOS's
accessibility service does not answer, and the tools say so.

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
| New files in the repository | Allowed | `apply_edit` to a new path — never over a file |
| Open or switch projects | Ask me | `open_project`, `load_repo` |
| Verbinal Code's settings | Ask me | `set_watch`, `set_autosave`, `set_dir_excluded`, `layout_storage` |
| What every assistant is told | Always asks | `add_guide_tool`, `update_guide_tool`, `delete_guide_tool`, `set_tool_description`, `clear_tool_description` |

| What removes, replaces or stops | Default | Tools |
|---|---|---|
| Remove what an assistant made | Allowed | a removal of something an assistant made, as its record shows — never the person's |
| Remove notes, marks, groups, slabs and logs | Ask me | `delete_note`, `delete_group`, `delete_slab`, `clear_spray`, `clear_override`, `clear_category_style`, `delete_session_logs` |
| Overwrite or delete code | Ask me | `apply_edit` over an existing file |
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
| Help ▸ Connect an AI Agent… | opens Settings ▸ MCP Clients | — |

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
