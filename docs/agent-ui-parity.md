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
4. **Read your own log.** `get_session_log` — every call with its outcome, every change and why, the person's
   decisions — filtered (`only`) and incremental (`since`).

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

Every tool has a class (`ToolClass`, enforced by `ToolClassTests`): **read** · **view** (camera, selection, panels,
highlights, appearance — applies at once, like a click) · **a change of a kind** · **removes or resets** · **session**.

## What an assistant may change — the person's setting

Settings ▸ AI Agent ▸ *What an assistant may do without asking* — each kind **Allowed** (applies at once, logged with
its why) or **Ask me** (waits in **Pending Changes**: who asked, what it would do, why — Apply / Reject).

| Kind | Default | Tools |
|---|---|---|
| Layout & islands | Allowed | slabs, groups, moving files between islands, plates, hidden folders, layout storage |
| Notes, marks & legend | Allowed | notes, sprays and marks, legend styles and overrides, pinned shapes |
| Edit code | **Ask me** | `apply_edit`, `save_file`, `edit_lines`, `rename_symbol`, `move_function`, `extract_function` |
| Projects & settings | **Ask me** | `open_project`, `load_repo`, `close_repository`, `set_watch`, `set_autosave` |
| Removes or resets | **Always asks** (confirmed twice) | `delete_note`, `delete_group`, `delete_slab`, `reset_layout`, `reset_plates`, `reset_legend` |

A held call waits up to two minutes for the person: applied → the tool's own answer; rejected / withdrawn → a tool
error saying so; no answer yet → `pending` with the proposal id. `list_proposals`, `get_proposal`, `withdraw_proposal`
follow them; a session that ends withdraws what it was waiting on.

## The person's side — and the matching tools

| Where | What the person sees / does | Assistant's tool |
|---|---|---|
| *Assistant Session* window | who asks, the instructions; Allow / Deny | `start_session` asks; the answer is the person's alone |
| Board, top | "AI agent is working…" — the robot, N tool calls · last tool | — (every call shows) |
| Board, bottom-right | "N assistants" (robot) → Connected Assistants: client, bridge, calls; **Close** | `describe_app` → your own connection |
| Board, bottom-right | "N pending" → *Pending Changes*: Apply / Reject | `list_proposals`, `get_proposal`, `withdraw_proposal` |
| Settings ▸ AI Agent ▸ MCP Server | Allow external AI agents | — the person's alone |
| Settings ▸ AI Agent ▸ What an assistant may do without asking | Allowed / Ask me per kind; Restore Defaults | `man` / `describe_app` say what applies now |
| Settings ▸ AI Agent ▸ Autonomy | the activity snackbar; agent sounds (start / stop) | — the person's alone |
| Settings ▸ AI Agent ▸ Sessions | idle time; the allowed sessions; **End Session** | `describe_app` says the idle time |
| Settings ▸ AI Agent ▸ Session Instructions | the default every session window starts from | the session's instructions come with `start_session` |
| Settings ▸ AI Agent ▸ Session Logs | every session's log: filter, export (text / JSON Lines), delete, End Session | `get_session_log` (yours), `list_session_logs` |
| Settings ▸ MCP Clients | Diagnostics (each link, with a fix), Claude Desktop, Claude Code, other assistants, a setup prompt | — |
| Help ▸ Connect an AI Agent… | opens Settings ▸ MCP Clients | — |

## Intentionally not exposed

- **Approving a session, Apply / Reject, End Session, Close** — the person's decisions; an assistant asks, never answers.
- **Permissions, the agent switch, the banner and sounds** — what an assistant may do stays a person's choice; tools
  report the settings, never set them.
- **Deleting session logs** — the record of what assistants did is the person's to keep or delete.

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

**Development.** A `swift run` binary (never the packaged app) honours `VERBINAL_MCP_AUTOAPPROVE=1`: sessions are
allowed and changes applied without asking, and every log entry says so — for the QA harnesses in `qa_test/`.
