# AI-agent transparency + connectivity — parity with Verbinal (canfar-mac)

Goal (user, 2026-12-01): "the same level of transparency and AI agent connectivity here" as canfar-mac's Verbinal.

**Status (2026-12-01): A, B and C shipped** on feat/scene-graph — A1 connections + resilient bridge (7f17ca9), A2
sessions (5ce767d), A3 session logs (3264327), A4 banner / assistants button / sounds (6a206d5), B permissions +
Pending (d3eef73), C tool map + capture_view + diagnostics + other assistants + docs/agent-ui-parity.md (this commit).
Open: the "Later" list below; and tools report many problems as plain text without `isError`, so the session log can
call such a call "done" (e.g. read_file of a missing file) — give AppActions a failure convention.
Reference implementation: `~/projects/canfar-mac` — `Verbinal/AgentSession`, `Verbinal/AssistantConnections`,
`Verbinal/Activity`, `Verbinal/Settings/{Agent,MCPIntegration}`, `Verbinal/MCP/Tools/{ToolMapTools,DescribeAppTool,
CaptureViewTool}`, `shared/VerbinalKit/Sources/MCPCore/{AgentSession,ResilientBridge,RelayIdentity}`,
`docs/agent-ui-parity.md`. Same author and licence (MPL-2.0): concepts and code are ported, adapted to this app.

## What Verbinal Code has today

An on/off switch ("Allow external AI agents"), Claude Desktop registration, the Claude Code command, a self-test, and a
chip that flashes "agent · <tool>" for a second. Any connected client can call every tool at once, nobody is asked,
nothing is recorded, the person can't see who is connected or stop one, and code-editing tools exist only when the app
is launched with `VERBINAL_MCP_ALLOW_EDIT` (impossible for an App Store user). The bridge (`… mcp`) is a plain splice:
when the app quits or restarts, the assistant loses its server until reconnected by hand.

## What Verbinal has, and the plan here

### A. Sessions, the session log, and seeing who is there   (the core)

1. **Connections + a resilient bridge.** Each bridge introduces itself first on every connection
   (`notifications/com.codebg.verbinal/relay`: a secret made once per bridge process, kept by the app only as its
   SHA-256, plus who it is — pid, parent app). While the app is away the bridge answers the handshake itself, lists
   the tools the app listed last, and answers each call with a tool error saying to open Verbinal Code; when the app
   returns it replays the assistant's `initialize` and reports `tools/list_changed`. Requests held when the app quits
   get an answer. The app can close a bridge (`…/relay/close` with a reason the assistant reads).
   App side: one `AgentConnections` registry — client name/version (from `initialize`), MCP version, bridge identity,
   connected-since, call count, last call, session.
2. **`start_session` (agent, model, purpose).** Before it, nothing but `start_session` and `describe_app` works
   (`sessionRequired`, with the instructions). The app shows **"An assistant wants to start a session"**: client,
   connection, when asked, who it says it is and why ("as the assistant describes itself — Verbinal Code cannot check
   it"), and **Instructions for this session** (the person's default from Settings, editable here, ≤ 250 words) —
   **Allow** / **Deny**. Allowed, the assistant gets its session id and the instructions, word for word, to follow.
   A session is its bridge's: it survives app restarts (no second prompt); it ends after the idle time the person
   sets (15 min / 1 h / 4 h / 12 h / 1 day, default 1 h), when the person ends it or closes the connection, or when
   external agents are turned off. A second `start_session` answers `alreadyStarted`.
   `initialize`'s instructions and `describe_app` tell every assistant this first.
   Development harnesses: an UNBUNDLED dev binary honours `VERBINAL_MCP_AUTOAPPROVE=1` (logged as such); the packaged
   app never does.
3. **Session logs.** One JSON Lines file per session in the app's container (`AgentSessions/`): header (who, purpose,
   client, instructions, allowed at) then entries — started, every call (tool, a short summary of its arguments,
   outcome, seconds, the failure's message), changes (with their `why`), proposals decided, app events (ended idle,
   closed by the person, agents turned off, app quit). 2 MB cap (oldest calls go first, changes last; the log says how
   many went); a retention rule. **Settings ▸ AI Agent ▸ Session Logs**: list (agent, purpose, when, calls, open or how
   it ended), the selected log with a filter (all / changes / failures / calls), Export as Text… / JSON Lines…,
   Delete…, Delete All Closed…, **End Session**. Assistant tools: `get_session_log` (its own: `only`, `since`),
   `list_session_logs`.
4. **Seeing it happen.** The chip becomes a banner — "AI agent is working… · Claude · camera_orbit · 12 calls",
   coalesced, fading after the last call. A toolbar **"N assistants"** button while any is connected → Connected
   Assistants (who, session, bridge, calls, last call, warnings, **Close** / **Close All**) — the same list in
   Settings. **Agent sounds**: one cue when an agent starts calling after quiet, one when it goes quiet (Verbinal's
   own `agent-start.wav` / `agent-stop.wav`), with a switch.
5. **Settings ▸ AI Agent** becomes the home for all of it: Connection (switch, status, setup), Sessions (default
   instructions, idle time, sounds), Permissions (B), Connected Assistants, Session Logs.

### B. What an assistant may change, and asking first

1. **Every tool gets a class**: read · view (camera, selection, panels, highlights, appearance — applies at once) ·
   change (by kind) · destructive · session. A parity test fails on any unclassified tool.
2. **Kinds of change** — each **Allowed** or **Ask me** in Settings ▸ AI Agent ▸ "What an assistant may do without
   asking": *Layout & islands* (slabs, groups, moving files between islands, plates, bases) · *Notes & marks* (notes,
   sprays, file marks, legend styles) · *Edit code* (apply_edit, edit_lines, save_file, rename_symbol, move_function,
   extract_function — **Ask me** by default) · *Projects* (open / close a repository). Destructive (delete a note /
   group / slab, reset layout / legend, clear marks) **always asks**, with a second confirmation.
   This replaces `VERBINAL_MCP_ALLOW_EDIT`: the code tools are always listed; the person decides.
3. **Changes carry a `why`** (logged). Allowed → applied, logged with its reason. Ask me → a proposal in **Pending**
   (toolbar badge → sheet: what, which assistant, why, Apply / Reject; destructive asks twice). The call waits for the
   answer up to a short deadline, then answers `pending` with the proposal id; `list_proposals`, `get_proposal`,
   `withdraw_proposal` follow it.

### C. Finding the way, and connecting any assistant

1. `describe_app` grows: version, build, commit, the session rule and idle time, the caller's own connection, what it
   may do without asking, and a tool map by area. New: `list_apps` (areas), `search_tools`, `man` (one tool's
   description, schema, class, and whether it would apply or wait).
2. `capture_view`: the whole window as the person sees it (panels, sheets, Settings) — not only the 3D scene.
3. **Diagnostics** in Settings: each link checked (switch on, server running, socket + sidecar where the bridge
   looks, App Group container, the Claude Desktop entry pointing at THIS app, a live round-trip), with a Fix button.
4. **Other assistants**: copyable setup for Claude Desktop, Claude Code, OpenAI Codex, Cursor, Gemini CLI, Windsurf.
5. Docs: `docs/agent-ui-parity.md` (interaction → tool, and what is intentionally the person's alone), MCP setup.

### Later (not in this pass)
Pointing at the UI (`point_at_ui`, `show_ui_hints`, `list_ui_targets`), an activity bar for long work
(`list_activity`), the AI Guide (the person edits the descriptions assistants read).

## Order of work (each step ships green: tests, pre-push, commit, push)
A1 connections + resilient bridge → A2 sessions + approval window → A3 session logs + Settings view →
A4 banner, Connected Assistants, sounds, Settings ▸ AI Agent → B (classes, permissions, Pending) → C.

Test seams: `MCPServer.handle(_:)` stays the trusted dispatcher (existing tests and in-app callers); the session gate,
logging and proposals live in the per-connection layer `serve` runs, tested through an in-memory transport.
