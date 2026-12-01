# App Store Connect listing kit

Everything the listing form asks for, drafted and ready to paste. Pair with
`appstore-readiness.md` (the technical submission checklist).

## Name / subtitle

- **Name**: Verbinal Code
- **Subtitle** (30 chars): `See your codebase as a world`

## Category

Primary: **Developer Tools**. Secondary: none.

## Description

> **Your repository, as a living 3D world.**
>
> Verbinal Code turns any folder of source code into CodeWorld — an archipelago of islands where
> every file is a building, every function a citizen, and the architecture you can usually only
> imagine is something you can fly through. Open a repo (or any folder — git optional) and watch it
> assemble.
>
> **Understand structure at a glance.** Modules cluster into islands connected by import ribbons;
> shared hubs, sky channels, and underground package basements show how everything hangs together.
> Marquee-select, orbit, and fly — the camera works like a strategy game.
>
> **Built for huge repositories.** Open a half-million-file checkout and see its shape in seconds —
> the islands are drawn from git's own index before a single file is read, and the app never freezes
> while the rest loads. Large repositories map folders to islands: open one to see the calls inside
> it, and drill into its sub-folders as deep as you need. Smaller projects get islands inferred from
> how the code actually depends on itself.
>
> **A real code editor, built in.** Syntax highlighting and diagnostics for the major languages,
> project-wide search, jump-to-definition and callers, smart pairs, multi-caret editing, and honest
> refactoring: scope-aware rename, extract function (dataflow decides the signature), and — the one
> only a world can offer — move a function to another file and watch its glyph emigrate to the
> right island.
>
> **Time travel.** With git, scrub the History timeline and watch the world rebuild at any commit.
>
> **Made for AI-assisted work.** Every interaction is also exposed over a local MCP interface, so
> your coding agent can see and drive the same world you do — locally, on your machine, with edits
> gated behind an explicit opt-in.
>
> **Private by design.** No account, no telemetry, no network access at all. Your code never
> leaves your Mac.

## Keywords (100 chars)

`code,visualization,3d,repository,git,editor,refactor,architecture,mcp,ai,developer,source,map`

## Privacy questionnaire

- Data collection: **No data collected** (no tracking, no identifiers, no analytics).
- Privacy manifest ships in-bundle (`PrivacyInfo.xcprivacy`).
- Export compliance: **no encryption** (`ITSAppUsesNonExemptEncryption=false` already in Info.plist).

## App Review notes (paste into the Review Notes field)

> Verbinal Code is a local-only developer tool. Notes for review:
>
> 1. **No network.** The app itself makes no network connections (no networking code at all; the
>    single browser hand-off is an NSWorkspace link the user clicks). The "MCP" feature is a local
>    inter-process interface over a unix socket inside the app's App Group container, used by
>    developer tools on the same Mac (e.g. AI coding assistants). Nothing is transmitted off-device.
> 2. **File access** is exclusively via the user-selected folder (NSOpenPanel / drag-and-drop /
>    Open With), retained with security-scoped bookmarks. The app reads the folder to draw the
>    visualization; the built-in editor writes only within that same user grant, and only on
>    explicit user action (or its opt-in auto-save).
> 3. **git is optional.** When Apple's command-line git is present the app uses it (read-only
>    commands) for exact repository semantics and the History timeline; without it, the app opens
>    folders via a filesystem walk. No git binaries are bundled.
> 3b. **Optional assistant registration (user-initiated only).** If the user explicitly chooses
>    "Connect to Claude Desktop", the app asks for that app's config folder via the standard open
>    panel (powerbox) and merges ONE entry into `claude_desktop_config.json` (a `.bak` backup is
>    kept; every other key is preserved; the write is atomic). The entry points at this app's own
>    signed binary in `mcp` mode — no code is downloaded or installed. Nothing is written anywhere
>    without the user's explicit folder grant.
> 4. To test: launch, click "Open Folder…", select any source-code folder (e.g. a sample project),
>    and the 3D board assembles. Right-panel tabs show the editor, search, and history.
> 5. Very large folders (tens of thousands of files) open in stages: a structural preview first, then
>    the full map; islands can be opened to explore their contents. All of this is local computation.

## Screenshots plan (capture on the signed build, 2880×1800)

1. Hero: archipelago overview of a mid-size repo (bases mode, labels visible).
2. Editor split: CodeWorld left, Code tab with diagnostics + occurrence highlight right.
3. Refactor moment: "Move function to file" preview / Search-tab rename preview bar.
4. History timeline scrub with the world mid-rebuild.
5. Search tab with grouped project-wide results.
   (Use `testHeroShotOffscreen` → /tmp/verbinal-hero.png as the framing reference; capture real
   windows for submission — App Store screenshots must show actual UI.)

## Required URLs (App Store Connect will not submit without these)

They must be PUBLICLY reachable — this repo is private, so neither its issues page nor `PRIVACY.md`
qualifies. They live on verbinal.com, next to Verbinal Thought's (repo `verbinal-landing`, EN + FR):

- **Support URL**: `https://verbinal.com/verbinal-code/support` (contact: support@verbinal.com)
- **Privacy Policy URL**: `https://verbinal.com/verbinal-code/privacy`
- **Marketing URL** (optional): `https://verbinal.com/verbinal-code`

## Version

0.0.1 — set in ONE place, `AppInfo.marketingVersion`. The build number is automatic (`make-app.sh` stamps the git
commit count, so each upload is higher; `BUILD_NUMBER=` overrides) and About shows "Version 0.0.1 (build)" + the commit.
