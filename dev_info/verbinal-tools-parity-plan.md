# Every Verbinal agent tool — what Verbinal Code still needs (2026-12-01)

User: "we need all tools" — parity with Verbinal (canfar-mac) for the AI-agent layer. Done so far: sessions, logs,
permissions + Pending, the tool map, capture_view, diagnostics, recipes, Settings / menus / toolbar / robot
(dev_info/agent-transparency-plan.md, dev_info/verbinal-ui-parity-plan.md, docs/agent-ui-parity.md).

**Progress.** J1 ✅ (failure convention) · L ✅ (Verbinal's kinds, two lists, per-call resolution, why it waits; who made it, undo, Pending across relaunch, the person never gated) · K ✅ (entry model: who, links, codes, retry; decisions; explain / export / delete; filters; the person's changes and other assistants'; app events; Activity History; audit stream + bridge trace) · D-a ✅ (Verbinal's pointer ported: list_ui_targets, point_at_ui, show/clear_ui_hints, select_ui, open/close_ui, open/close_settings; verified on screen 2026-12-02 — `qa_test/run_pointer_onscreen.py`, green ×3 — which found and fixed: open_ui never pressed a control's `opens`, toolbar controls named by their icons, a tooltip read as the front window, and a hang reading from inside the app's own press) · D-b ✅ (list_events, navigate_to, copy_to_clipboard, hand tags, the robot's popover by name) · E ✅ (the activity bar: TaskRegistry, loads fed from the app's own reports, Retry, list_activity / get_job_status / pause / resume / retry_activity; N assistants beside it) · I1 ✅ (MCP versions as Verbinal: four legacy negotiated, stateless 2026-07-28 + server/discover, -32022 — app and closed-app bridge alike) · H ✅ (robot badges from the made-by record; Follow agent activity) · G ✅ (the AI Guide: guides as read-only tools, the person's tool descriptions, standing rules first, proposals always wait, tools/list_changed) · J2 ✅ (every interaction mapped — menu bar, toolbar, board, cards, panel, windows — pinned by InteractionMatrixTests; set_folder_map added) · I2 ✅ (another copy running: Diagnostics, Settings, describe_app) · I3 ✅ (the setup wizard: Help ▸ Connect an AI Agent…, the empty window) — **plan complete**, the pointer verified on screen.

**Method.** Verbinal registers 287 tools; most are CANFAR's own domain (Portal sessions, VOSpace storage, FITS / cube /
spectra, archive search, sign-in, endpoints) and have no Verbinal Code counterpart — this app has its own domain tools
(144 today). What is listed here is Verbinal's GENERIC agent layer that Verbinal Code lacks: **26 tools**, the features
behind them, and the non-tool pieces around them — plus Verbinal's logging (K) and permissions (L) models. Sizes: S (an afternoon) · M (a day) · L (several days).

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

## F. (folded into K — logging, as Verbinal)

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
- (Activity History moved to K4.)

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

## K. Logging, as Verbinal  · M–L

User (2026-12-01): "we also need logging and permissions as Verbinal has". What Verbinal Code has: one JSON Lines log
per session (started / declined / call / change / decision / app / ended), filters, export, delete, retention,
`get_session_log`, `list_session_logs`. What Verbinal has on top (canfar-mac plan 23 — `AgentSession/`,
`VerbinalKit/Agents/{ChangeLog,DecisionLog,AuditSink}`, `Services/AgentActivityStore`, `AppEventHub`):

- **K1 One entry model, Verbinal's.** Kinds opened · closed · started · action (a change) · call · task (work that is
  not a change) · proposal (rejected, withdrawn, expired) · decision · request · app. **Who**: this assistant,
  another assistant, the person, the app. **Links** (session, call, proposal, task) and **codes** (a failure's tag, a
  decision's rule) on each entry, and a `retry` hint (now · later · no). The Session Logs window gets Verbinal's
  Decisions filter and opens an entry to its links and codes.
- **K2 The Change Log** — every change to the person's work recorded ONCE, by whoever makes it (assistant, or the
  person while a session is open — "who: person"), with what, why and how it ended; each open session's log hears
  it. An assistant's change and the person's are told apart; the person's never counts as the assistant's.
- **K3 The Decision Log** — each rule the app applies, in words, by the policy that takes it: a change applied at
  once "because you allow Layout & islands", held "because Edit code asks", a call refused (sessionRequired), a
  session ended idle, a malformed call stopped before Pending.
- **K4 Activity History** (Verbinal's AgentActivityStore) — a persistent 200-entry feed of what assistants did that
  matters to the person (applies, rejections, live operations), surviving relaunch; Settings ▸ AI Agent ▸ Activity
  History (with Clear) and Recent Activity ("hashes and outcomes only — call arguments are never logged").
- **K5 The audit stream** — every routed call into the unified log, `subsystem == "com.codebg.Verbinal.apps.code.agent"`,
  arguments never logged; the bridge's concise per-frame trace on demand (`VERBINAL_MCP_TRACE=1`); Settings ▸
  Diagnostics shows the `log show` command (Verbinal's "Watching live activity").
- **K6 App events into every open session's log** (Verbinal's AppEventHub): a repository opened / closed / switched,
  an analysis finished or failed, files changed on disk while the assistant works, the person editing the file the
  assistant is on, git unavailable, agents turned off.
- **K7 The tools**: `explain_log_entry` (one entry with its causes and effects, following its links),
  `export_session_log` (writes a file, answers its path), `delete_session_logs` (destructive — never an open
  session's; the person confirms), `get_session_log` gains `who`, `about`, `text`, `from` / `to` filters.

## L. Permissions, as Verbinal  · M

What Verbinal Code has: four kinds (Layout & islands, Notes / marks & legend — allowed; Edit code, Projects &
settings — ask), destructive always asks, a `why` on every change, Pending with Apply / Reject. What Verbinal has
(`VerbinalKit/Agents/{ChangeKind,VerbClass}`, `ProposalStore`, `Settings/Agent/ChangePermissionsSection`):

- **L1 Verbinal's two lists, every row settable** — "What an assistant may do without asking" (adds and changes) and
  "What removes, replaces or stops", each kind **Allowed** or **Ask me**; only "What every assistant is told" (the AI
  Guide's standing instructions) can never be allowed. Verbinal Code's kinds:
  - adds & changes: Layout & islands (allowed) · Notes, marks & legend (allowed) · Edit code (asks) · New files in
    the repository — as new files, never over one (asks) · Open or switch projects (asks) · **Verbinal Code's
    settings** — the watcher, auto-save, skipped folders, layout storage (asks) · What every assistant is told
    (always waits);
  - removes, replaces or stops: **Remove what an assistant made** — as the log records it, never yours (allowed) ·
    Remove notes, marks, groups, slabs (asks) · Reset the layout, plates or legend (asks) · Overwrite or delete code
    (asks) · Close the repository or stop work in progress (asks) · **Clear or delete everything at once** (asks).
- **L2 Who made it** — every assistant change stamped with its maker (session, assistant, when, why) on the
  overlay, notes, marks and slabs: what "Remove what an assistant made" and the robot badges (H1) both need.
- **L3 Pending survives a restart** (Verbinal's ProposalJournal): held changes, their ids and recent decisions are
  kept on disk; an apply that failed keeps its reason; `get_proposal` answers after a relaunch.
- **L4 Undo** (Verbinal's `undo` class): `undo_last_change` — an assistant takes back its own last change where the
  app can (layout, notes, marks, styles), logged as such; never the person's.
- **L5 The person's actions are never gated** — the origin × class rule stated and tested: only calls over MCP go
  through permissions; the same action from a menu or a click applies at once.
- **L6 Pending says why it waits** — each held change names the setting that held it ("Edit code: Ask me" /
  "always asks"), as Verbinal's Pending rows do; Settings ▸ AI Agent mirrors Verbinal's section titles and footers.

## Recommended order

1. **J1** failure convention — small, and every later tool and log entry depends on it being truthful.
2. **L** permissions as Verbinal (with **L2** who-made-it) — every later tool needs its kind.
3. **K** logging as Verbinal — every later tool writes Verbinal's entries.
4. **D** showing the person — Verbinal's headline transparency feature; also what an assistant needs to teach the app.
5. **E** activity bar — long work and failures in view; "N assistants" where Verbinal has it.
6. **I1** MCP versions, **H** attribution badges + follow, **G** AI Guide (its standing-instruction kind is in L1).
7. **J2** the full matrix (closes every remaining gap), **I2–I3** polish.

Each step ships as before: tests, the coverage harness (now 144 tools), renders of anything visible, a foreground gate,
commit, push.
