# Privacy Policy for Verbinal Code

**Last updated: 2026-12-02**

<!-- Source of truth for https://verbinal.com/verbinal-code/privacy (EN) and its /fr/ mirror. Every statement here is
     checked against the app's code: see "Claims and where they are true" in publishing/README.md before changing one. -->

Verbinal Code is a native macOS app that turns a folder of source code into an interactive 3D world, with a built-in
code editor and an optional, local connection for AI coding assistants. It runs on your Mac and keeps your code on
your Mac. This policy explains, in plain English, what happens to your data and what does not.

**The short version:** Verbinal Code makes no internet connections, and the developer collects no data about you.
What the app stores stays on your device. If you connect an AI coding assistant, that assistant can read the project
you have open. If the assistant uses an online service, it can send what it reads to that service, under the
assistant's own terms. Verbinal Code never sends your code anywhere itself.

## What the developer collects

Nothing. There is no developer-operated server and no account. Nothing about your code, your files or how you use
the app ever reaches us.

- **No internet access.** The app does not request the macOS sandbox permission to make network connections, so it
  cannot reach the internet.
- **No analytics, telemetry or usage tracking** of any kind.
- **No advertising** and no advertising identifiers.
- **No third-party analytics, attribution or crash-reporting SDKs.**
- **No cross-app or cross-site tracking.**

The app's privacy manifest says the same: it declares no tracking and no collected data types.

## Your files

Verbinal Code works on the folder you choose, through File ▸ Open Folder…, drag-and-drop or Open With. The macOS App
Sandbox lets the app read and write only inside that folder and inside the app's own container. The app remembers
your choice so it can reopen the folder next time.

- The app reads the folder to draw the 3D world and to show files in the editor.
- It writes to your files only:
  - when you save an edit, or when auto-save is on;
  - when you apply a refactoring you have previewed;
  - when an AI coding assistant you connected makes a change your settings allow, or one you approve (see below).
- If git is installed on your Mac (it comes with Xcode or Apple's Command Line Tools), the app runs it with read-only
  commands to read the repository's file list and history. The app neither bundles nor downloads git or any other
  program.

## Data stored on your device

- **Per-project data** stays in the app's sandbox container (under `~/Library/Containers/`). It covers your island
  layout, notes, marks, a cache of the analysis, and a record of which items an AI coding assistant made.
- **Optional in-repository layout.** If you turn on **Store layout in repo**, the app writes a small `.verbinal-code`
  folder into the project with your layout and file marks, so you can commit and share them. This is off until you
  turn it on. If the project already contains that folder (for example, a teammate committed it), the app keeps it up
  to date.
- **Preferences**, such as appearance and panel settings, are stored as standard macOS app settings.
- **Exports** you make are written only where you choose in the save dialog. A session log an assistant exports
  stays in the app's container.

None of this leaves your device on its own. There is no sync, no cloud backup and no upload.

## AI coding assistants (optional, on your Mac)

Verbinal Code can let an AI coding assistant on the same Mac, such as Claude Desktop, Claude Code, Codex or Cursor,
connect to it through the Model Context Protocol (MCP). The connection is a local channel inside the app's shared
container (a Unix-domain socket). It is not a network connection.

- **Off by default.** Nothing can connect until you turn on **Allow external AI agents** in Settings ▸ AI Agent.
- **You allow each session.** Every assistant has to ask for a session first, and you choose Allow or Deny. A session
  lasts until you end it or until it has made no calls for a set time (one hour unless you change it).
- **What a connected assistant can do.** It can:
  - see the 3D world and the app's controls;
  - read the files of the project you have open;
  - take pictures of the app's own windows (never anything else on your screen);
  - change the view as a click would (move the camera, open panels, change the lighting) and point at controls;
  - put text on your clipboard for you to paste, such as a path or a command;
  - make changes, within the limits you set.

  Viewing, pointing and copying to the clipboard are not changes, so they need no approval during a session.

  Some kinds of change apply at once by default: layout and islands; notes, marks and legend; new files in the
  repository; and removing what an assistant made. Every other kind waits in **Pending Changes** until you apply or
  reject it, including editing code, overwriting or deleting code, switching projects and changing Verbinal Code's
  settings (such as auto-save or which folders are skipped). You
  choose which kinds may go ahead without asking in Settings ▸ AI Agent. Every change carries the assistant's stated
  reason, and assistant-made items are marked as such in the app.
- **Where your code can go.** The connection itself never leaves your Mac. But an assistant that runs on an online
  service may send what it reads to that service: code, file names, pictures of the app's windows and its session
  log. That data is handled under the assistant's own terms and privacy policy, not this one. Verbinal Code cannot
  see or control what an assistant does with what it reads.
- **Text you write for assistants.** The app gives every connected assistant:
  - your AI Guide (the guides and standing instructions you write in Settings ▸ AI Agent ▸ Show AI Guide…);
  - any instructions you set for a session.

### Records of what assistants did, kept on your Mac

So you can always see what an assistant did, the app keeps the following in its container:

- **Session logs.** There is one log per session. It holds:
  - the name and purpose the assistant gave, and the app that connected it;
  - the instructions the session was given;
  - each call, each change and its reason, and your decisions.

  Logs are kept for 10 days and 10 MB in total. A session that is still open keeps its log. Read, export or delete
  logs in Settings ▸ AI Agent ▸ Show Session Logs…. An assistant can read the log of its own session. It can list the
  other logs (who, when, how many calls), but it cannot read what is in them.
- **Activity History.** This is a short list of what assistants changed, newest first, at most 200 entries. You can
  clear it in Settings ▸ AI Agent.
- **Pending Changes.** These are changes waiting for your decision, which may include proposed code. Each one stays
  until you apply or reject it.
- **Allowed sessions**, so that an assistant you allowed can carry on after the app restarts, until the session ends.
- **The macOS system log.** For each assistant call, the app writes one line: the tool, the outcome, how long it took
  and a fingerprint (hash) of the arguments. The line never includes the arguments or any file contents. The system
  log stays on your Mac under macOS's own rules.

### Registering Verbinal Code with an assistant

- **Claude Desktop.** If you click **Register with Claude Desktop**, the app asks you to grant access to Claude's
  configuration folder. It then adds one entry to that folder's configuration file, after saving a backup of the
  file. Nothing is written there without your grant.
- **Other assistants** (Claude Code, OpenAI Codex, Cursor, Gemini CLI, Windsurf, VS Code). The app shows you a
  command or settings snippet to copy. It does not edit their files.

## Links, email and crash reports

- **Help, Privacy Policy and the Claude download page** open in your web browser, and **Report an Issue** opens a new
  email in your mail app with the app's version in the subject. The browser or mail app makes those connections, not
  Verbinal Code.
- **If you email us**, we receive your email address and what you write. We use them only to answer you.
- **Crash reports.** If you chose in macOS to share crash data with app developers (System Settings ▸ Privacy &
  Security ▸ Analytics & Improvements), Apple may give the developer crash reports for this app. They come from
  Apple, under Apple's privacy policy. The app contains no crash reporter of its own.
- **This website.** This policy covers the app. The verbinal.com website, including this page, uses Google Analytics
  to count visits. That is separate from the app, which contains no analytics.

## Your choices

- **Stop assistants.** Turn off **Allow external AI agents** at any time, end a session, or deny one that asks.
- **Choose what needs your approval** in Settings ▸ AI Agent. Code edits ask by default.
- **Delete the records.** Delete one session log or all closed logs, and clear Activity History.
- **Delete everything.** Deleting the app and its container (`~/Library/Containers/`) removes everything it stored,
  including the folder permissions it remembered. A `.verbinal-code` folder in a repository is an ordinary folder you
  can delete. To undo a Claude Desktop registration, remove the Verbinal Code entry from Claude's configuration, or
  restore the backup next to it.

## Children

Verbinal Code is a developer tool for general audiences and is not directed at children. The developer collects no
personal information from anyone, including children.

## Changes to this policy

If this policy changes, we will update this page and its "Last updated" date. Material changes will appear here
before they take effect.

## Contact

Questions about this policy or the app's privacy practices: **support@verbinal.com**.
