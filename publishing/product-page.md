# Verbinal Code — product page copy

<!-- Source of truth for https://verbinal.com/verbinal-code (EN) and its /fr/ mirror — the App Store "Marketing URL".
     Laid out for the page drafted on verbinal-landing's branch verbinal-code-pages (hero · How it works · pillars ·
     closing). Changes from that draft are marked ⟵ NEW / ⟵ CHANGED. -->

## Hero

- **Title:** Verbinal Code
- **Tagline:** See your codebase as a world
- **Lead:** A native Mac app that turns any folder of source code into CodeWorld, a living 3D archipelago. The
  architecture you usually only imagine becomes something you can fly through, read and edit. Your coding assistant
  can work in it beside you, on your terms. ⟵ CHANGED (last sentence)
- **Call to action:** “Coming soon to the Mac App Store”. Once the app is live, use the App Store link with Apple's
  official “Download on the Mac App Store” badge (see publishing/README.md).
- **Meta line:** macOS 14 or later · Apple silicon · Help & FAQ · Privacy ⟵ CHANGED (adds Apple silicon)

## How it works

1. **Open any folder of code:** a git repository or a plain folder. git is optional.
2. **Watch it assemble** into an archipelago. Modules become islands, their files stand on them, and links show what
   depends on what.
3. **Open an island** to see the calls inside it, or select files to read and edit them side by side.
4. **Scrub through history** (with git) and watch the world rebuild at any commit.
5. **Bring your coding assistant.** Claude, Codex, Cursor or any MCP client can see what you see, point things out to
   you, and propose changes that you approve. ⟵ CHANGED

## Pillars

### Structure at a glance

Modules become islands, and imports become the links between them. Shared hubs, external packages and outside-world
channels show how everything hangs together. Orbit, select and fly like in a strategy game.

### Built for huge repositories

A half-million-file checkout shows its shape in seconds, drawn from git's own index before a single file is read.
Large repositories map folders to islands: open one to see the calls inside it, and drill into its sub-folders as deep
as you need. Smaller projects get islands inferred from how the code depends on itself.

### A real editor, built in

Syntax highlighting and syntax-error marks for many languages, project-wide search, and jump to a definition or its
callers. Refactorings show a preview before they apply: scope-aware rename, extract function, and moving a function
to another file.

### AI assistants, on your terms ⟵ NEW

Turn it on, and your coding assistant connects over a local MCP channel on your Mac:

- **You allow each session.** Nothing connects until you say so.
- **You set the rules.** Code edits wait for you in Pending Changes until you apply them. You decide which kinds of
  change may go ahead without asking.
- **Every step is logged.** Each call and each change is recorded with the assistant's reason, in session logs you
  can read, export or delete.
- **It shows you, too.** The assistant can point to controls on screen as it explains them.
- **It follows your AI Guide,** the standing instructions you write for every assistant.

### Private by design ⟵ CHANGED (the last sentence — an online assistant can send what it reads to its service)

No account, no telemetry, and no internet access at all. The app reads only the folder you choose, inside the macOS
sandbox. Verbinal Code never sends your code anywhere.

### A native Mac app

Built in Swift, SwiftUI and Metal, with no Electron and no web wrapper. Requires macOS 14 or later on Apple silicon.
⟵ CHANGED (Apple silicon)

## Closing

- “Coming soon to the Mac App Store” (later: the badge)
- Help & FAQ · Privacy policy · Terms of use · support@verbinal.com ⟵ CHANGED (adds Terms of use)

## Footer (all three or four Verbinal Code pages)

© 2026 Serhii Zautkin · Privacy · Terms · Support · verbinal.com ⟵ CHANGED (adds Terms)
