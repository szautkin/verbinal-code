# Every Verbinal agent tool — what Verbinal Code still needs (2026-12-01)

User: "we need all tools" — parity with Verbinal (canfar-mac) for the AI-agent layer. Done so far: sessions, logs,
permissions + Pending, the tool map, capture_view, diagnostics, recipes, Settings / menus / toolbar / robot
(dev_info/agent-transparency-plan.md, dev_info/verbinal-ui-parity-plan.md, docs/agent-ui-parity.md).

**Method.** Verbinal registers 287 tools; most are CANFAR's own domain (Portal sessions, VOSpace storage, FITS / cube /
spectra, archive search, sign-in, endpoints) and have no Verbinal Code counterpart — this app has its own domain tools
(144 today). What is listed here is Verbinal's GENERIC agent layer that Verbinal Code lacks: **26 tools**, the features
behind them, and the non-tool pieces around them. Sizes: S (an afternoon) · M (a day) · L (several days).

## D. Showing the person — point at, hint, open, select (the biggest gap)  · L

Verbinal's answer to "where is that setting?" is the app pointing at it. Reference: `Verbinal/UIPointer/` (~3,000
lines: an accessibility walk of its own windows, the hint overlay, 199 hand-tagged controls) and
`MCP/Tools/UIPointerTools.swift`.

| Tool | What it does |
|---|---|
| `list_ui_targets` | everything on screen the person can see — kind, words, id, window, position; what is scrolled away; filters |
| `point_at_ui` | a ring round one control and a short message beside it (scrolled into view first) |
| `show_ui_hints` · `clear_ui_hints` | several rings / bubbles at once — a numbered tour, the window dimmed; Esc closes them |
| `select_ui` | choose a list row, tab or segment, as the person's click would |
| `open_ui` · `close_ui` | open / close a folded section, a hidden panel, a menu, a popover or sheet by its name |
| `open_settings` · `close_settings` | Settings at a tab, to show where something is set (never changes a setting) |
| `navigate_to` | the Go menu's areas (Home, Files … Slabs) — and `set_panel_tab` learns all eight (it lists three today) |
| `list_events` | the event log an assistant polls (`since` token): hints dismissed, proposals applied by the person, session ended, repo changed |
| `copy_to_clipboard` | put text on the clipboard (a node id, a path, a snippet) |

Plus: hand tags (`.pointable(id)`) on the controls tours name — toolbar items, panel tabs, Settings rows, the
Pending and Session windows — so ids hold across runs. The person's decisions (Allow / Deny, Apply / Reject, End
Session) stay never-pointable-for-clicking, as in Verbinal.

## E. Long work, visible and controllable — Verbinal's activity bar  · M

Reference: `Verbinal/Activity/` (TaskRegistry, ActivityBar, ListActivityTool, PauseActivityTools).

- The **bottom activity bar**: what the app is doing in one line (loading 120 of 288 files, analysing, building the
  call graph, reading history, a watcher rebuild, Show all), how many things went wrong; a click lists them, newest
  first, each with its stage or reason — a failure from a dismissed alert stays readable. "N assistants" moves beside
  it, where Verbinal has it.
- Tools: `list_activity` (who started it — person or which assistant —, stage, done / total, why it failed),
  `pause_activity` / `resume_activity` (what can wait: a long load, history extraction), `retry_activity`
  (a failed load or analysis), `get_job_status`.

## F. The session log, complete  · M

Reference: `Verbinal/AgentSession/` (SessionLogReadTools, SessionLogWriteTools, AppEventHub).

- `explain_log_entry` — one entry in full: its causes and effects (the call that held a change → the person's
  answer → the change).
- `export_session_log` (writes a file, answers its path) · `delete_session_logs` (destructive — never an open
  session's; the person confirms).
- **App events** into every open session's log: a repository opened / closed, an analysis finished or failed, files
  changed on disk while the assistant works, git unavailable, the person editing the same file — what Verbinal's
  AppEventHub tells its logs.

## G. The AI Guide — the person edits what assistants read  · M–L

Reference: `Verbinal/AIGuide/` (AIGuideView, AIGuideCatalog, AIGuideManagementTools).

- An **AI Guide** screen (Settings ▸ AI Agent ▸ Show AI Guide…, as Verbinal's launchpad tile): every tool an assistant
  sees, by area, its description; the person re-tunes a description or writes a **guide tool** — a read-only
  instruction an assistant can call ("how we name slabs here").
- Tools: `list_guide_tools`, `add_guide_tool`, `update_guide_tool`, `delete_guide_tool`, `set_tool_description`,
  `clear_tool_description` — a new class, **standing instruction**: it changes what every later assistant is told,
  so it always waits for the person (like destructive). `tools/list_changed` goes out when the guide changes.

## H. Who made it, and following the assistant  · M

- **Attribution badges** (Verbinal's AgentAttributionBadge): a small robot beside what an assistant made — a note, a
  slab, a group, marks, an edit — with who, which session, when and why on hover. Needs the maker stamped on the
  project's overlay / notes / marks when a change applies.
- **Follow agent activity** (Settings ▸ AI Agent ▸ Autonomy): the window goes where an assistant's change shows —
  selects and frames the node, switches the panel.
- **Activity History** in Settings ▸ AI Agent: the recent applies, rejections and live operations, kept briefly.

## I. Protocol and connection polish  · M

- **MCP versions as Verbinal speaks them**: 2024-11-05, 2025-03-26, 2025-06-18, 2025-11-25 and the stateless
  2026-07-28 (`server/discover`, its request shape), negotiated properly — an unsupported version refused clearly —
  by the app AND by the bridge while the app is closed. Today the server echoes whatever the client asks.
- **Other copies running** (a dev `swift run` app beside the installed one fight over the socket): a warning in
  Settings and `describe_app`.
- **Setup wizard**: Help ▸ Connect an AI Agent… opens Verbinal's guided sheet (turn on → pick the client → configure →
  self-test) instead of the Settings tab; the first-run sheet offers "Set up the AI assistant".

## J. Truthful tools — the foundation  · S–M, then L

- **J1 A failure convention** (S–M): many of the 144 tools answer a failure as ordinary text ("no such file", "unknown
  tab"), so an assistant and the session log see "done". Give AppActions one way to fail (`isError`), sweep the
  tools, and add a test that a bad input to each tool is an error.
- **J2 The full interaction matrix** (L): Verbinal's docs/agent-ui-parity.md maps EVERY UI interaction to its tool, or
  says why it is the person's alone, and AgentToolCatalogParityTests keeps it true. Audit Verbinal Code's UI (Search
  tab, Lights panel, minimap, Files tree, file card MARK / SPRAY, Export Board Image, Selection tab, the Go menu…),
  add the missing tools, and pin the matrix with a test.

## Recommended order

1. **J1** failure convention — small, and every later tool and log entry depends on it being truthful.
2. **D** showing the person — Verbinal's headline transparency feature; also what an assistant needs to teach the app.
3. **E** activity bar — the person sees long work and failures; puts "N assistants" where Verbinal has it.
4. **F** session log complete, **I1** MCP versions.
5. **H** attribution + follow, **G** AI Guide.
6. **J2** the full matrix (closes every remaining gap), **I2–I3** polish.

Each step ships as before: tests, the coverage harness (now 144 tools), renders of anything visible, a foreground gate,
commit, push.
