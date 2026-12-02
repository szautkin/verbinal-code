# Look, structure and menus — parity with Verbinal (canfar-mac)

Goal (user, 2026-12-01): "copy and reuse icons that Verbinal (canfar-macos) is using, structures, menu, so users can
have the same feeling and do not need to relearn a lot of things." Reference: `~/projects/canfar-mac/Verbinal/
VerbinalApp.swift` (scenes + menus), `Views/SettingsView.swift` (Settings tabs), `Assets.xcassets/robot.symbolset`,
`AgentSession/`, `AssistantConnections/`, `Views/Components/AgentActivitySnackbar.swift`, `Activity/Views/ActivityBar.swift`.
Runs alongside dev_info/agent-transparency-plan.md: Settings ▸ AI Agent is where both meet.

## Menus (Verbinal is a SwiftUI app, so it gets macOS's standard items; this app builds its menu by hand)

| Menu | Verbinal | Verbinal Code now | Change |
|---|---|---|---|
| App | About Verbinal · Settings… ⌘, · Services · Hide ⌘H · Hide Others ⌥⌘H · Show All · Quit | About · Settings… · Quit | add Services, Hide, Hide Others, Show All |
| File | … Export All… ⇧⌘E | Open Folder… · Open Recent · Close Repository · Save · Export Board Image… ⇧⌘E · Re-analyze | keep (same ⇧⌘E export) |
| **Go** | Landing ⌘0 · areas ⌘1…⌘9 · AI Guide | "Navigate": Back ⌃⌘← · Frame Selection ⌘J · Home ⌥⌘H | rename **Go**; **Home ⌘0** (⌥⌘H kept as a hidden alias); the panel's areas **⌘1…⌘8** (Files, Code, Search, Legend, Selection, History, Bases, Slabs) |
| View | toolbar items · Enter Full Screen · zoom | the toolbar's toggles | add Show/Hide Toolbar, Customize Toolbar…, Enter Full Screen |
| Window | Minimize · Zoom · Bring All to Front · window list | Minimize · Zoom | add Bring All to Front; register as the windows menu |
| Help | What Verbinal Can Do… · **Connect an AI Agent…** · Verbinal Help ⌘? · Report an Issue · (search) | Verbinal Code Controls ⌘? | same four: What Verbinal Code Can Do… (the controls sheet) · Connect an AI Agent… (Settings ▸ MCP Clients) · Verbinal Code Help ⌘? (verbinal.com/verbinal-code/support) · Report an Issue (support@verbinal.com); register as the help menu |

## Settings — the same window

Verbinal's is a toolbar-tabbed Settings window, each tab a grouped Form. Verbinal Code's is one scrolling page titled
"Settings — AI Integration". Same tabs, same icons, same section names where the meaning is the same:

- **General** (`gear`): Repositories (watch for changes, map huge repositories by folder), Editor (auto-save code edits),
  Help (show the control hints again).
- **AI Agent** (`robot`, Verbinal's own symbol): MCP Server (Allow external AI agents + status), Connected Assistants,
  [What an assistant may do without asking — plan B], Autonomy (activity banner, sounds — A4), Sessions (end an idle
  session after), Session Instructions, [Session Logs — A3], Diagnostics (the log command; tools served).
- **MCP Clients** (`network`): Claude Desktop (grant, register, snippet, reveal, open), Claude Code (the command),
  Verify (self-test) — [other assistants and the diagnostics chain — plan C].
- **About** (`info.circle`): icon, name, "Version 0.0.1 (build)", commit, what it is, licence, Help / Privacy /
  Report an Issue.

`showSettings(section:)` opens it at a tab, as Verbinal's `settingsSection` does (Help ▸ Connect an AI Agent… →
MCP Clients).

## Icons

- **robot** — Verbinal's custom symbol (`robot.symbolset`, parity with the Windows client's Robot glyph): copied into
  `Packaging/Assets.xcassets`. Used where Verbinal uses it: the AI Agent tab, the connected-assistants button, the
  agent activity banner. A `swift run` binary has no asset catalog, so it falls back to an SF Symbol there.
- Session window: `person.badge.key` (done in A2). Agent sounds: Verbinal's `agent-start.wav` / `agent-stop.wav` (A4).

## Structure (with the agent plan, A4)
- The agent banner becomes Verbinal's snackbar ("AI agent is working…", robot, call count) instead of the small chip.
- "N assistants" button with the robot beside the status area, opening Connected Assistants — as in Verbinal.

## Order
U1 menus → U2 Settings window (tabs + Forms; current sections move in) → U3 robot icon → then agent A3/A4 build
into the new structure.

**Status (2026-12-01):** U1–U3 shipped (c75f22f); the snackbar, the robot "N assistants" button, the agent sounds,
Session Logs, Pending Changes and Settings ▸ AI Agent / MCP Clients now follow Verbinal (A3–C). Next candidates:
Verbinal's bottom activity bar (long work, failures) and its Landing ("Home") structure.
