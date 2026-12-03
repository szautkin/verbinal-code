# App Store Connect — what each field gets

Everything the App Store Connect forms ask for, ready to paste. The web pages behind the three URLs are in this
folder (see `README.md`); the technical submission checklist is `../dev_info/appstore-readiness.md`.

## App information

| Field | Value |
|---|---|
| Name | Verbinal Code |
| Subtitle (30) | `See your codebase as a world` |
| Bundle ID | `com.codebg.Verbinal.apps.code` (team A4ABW5VD88) |
| SKU | your choice, e.g. `verbinal-code-mac` |
| Primary language | English (U.S.). The app's interface is English-only. |
| Category | Primary **Developer Tools**; no secondary category |
| Content rights | No third-party content shown or sold. Answer “does not contain” |
| Age rating | Answer None / No to every question. The app has no web browsing, no content shared between users, no messaging and no ads. Expected: 4+ |
| Copyright | `2026 Serhii Zautkin` |
| License agreement | Apple's standard EULA. The website's Terms of Use add to it; see `terms-of-use.md` |
| Price | **Your decision** (see README, Decision 3) |

## URLs (required; they must be public)

This repository is private, so the pages live on verbinal.com (repo `verbinal-landing`, EN + FR):

- **Support URL:** `https://verbinal.com/verbinal-code/support`
- **Privacy Policy URL:** `https://verbinal.com/verbinal-code/privacy`
- **Marketing URL** (optional): `https://verbinal.com/verbinal-code`

The app already opens the first two from Help ▸ Verbinal Code Help and Settings ▸ About ▸ Privacy Policy
(`AppLinks`, `Shell/VerbinalLook.swift`). Their paths must stay exactly as written.

## Promotional text (170, can change without a review)

> Your repository as a living 3D world, with a real code editor built in, and a local channel your AI assistant
> uses on your terms: sessions you allow, changes you approve.

## Description (4000)

> **Your repository, as a living 3D world.**
>
> Verbinal Code turns any folder of source code into CodeWorld, an archipelago of islands. Every file is a building
> and every function a figure inside it. The architecture you can usually only imagine becomes something you can fly
> through. Open a repository, or any folder (git is optional), and watch it assemble.
>
> **Understand structure at a glance.** Modules cluster into islands connected by import links, and shared hubs and
> external packages show how everything hangs together. Select, orbit and fly; the camera works like a strategy game.
>
> **Built for huge repositories.** Open a half-million-file checkout and see its shape in seconds. The islands are
> drawn from git's own index before a single file is read, and the app never freezes while the rest loads. Large
> repositories map folders to islands: open one to see the calls inside it, and drill into its sub-folders as deep as
> you need. Smaller projects get islands inferred from how the code depends on itself.
>
> **A real code editor, built in.** You get:
> • syntax highlighting and error marks for many languages;
> • project-wide search;
> • jump to a definition or its callers;
> • multi-caret editing;
> • refactorings you preview before they apply: scope-aware rename, extract function, and moving a function to
> another file, where you watch it move to the right island.
>
> **Time travel.** With git, scrub the History timeline and watch the world rebuild at any commit.
>
> **AI coding assistants, on your terms.** Turn it on, and Claude, Codex, Cursor or any other MCP client connects
> over a local channel on your Mac. The assistant can:
> • see and navigate the same world you do;
> • point to controls on screen as it explains them;
> • propose changes.
> You stay in control:
> • you allow each session;
> • code edits wait in Pending Changes until you apply them;
> • you decide which kinds of change may go ahead without asking;
> • every call and change is logged with the assistant's reason, in session logs you can read, export or delete.
> Your AI Guide sets standing instructions for every assistant.
>
> **Private by design.** No account, no telemetry, no internet access. Verbinal Code never sends your code anywhere.

## Keywords (100)

`code,visualization,3d,repository,git,editor,refactor,architecture,mcp,ai,agent,developer,source,map`

## App Privacy (the “nutrition label”)

- **Data collection: “No, we do not collect data from this app.”** The app has no network entitlement and no
  analytics, advertising or crash-reporting SDK, and it sends nothing to the developer.
- These do not change that answer:
  - Session logs, Activity History and Pending Changes stay in the app's container on the person's Mac; the developer
    never receives them.
  - An AI assistant the person connects is a separate app, under its own policy.
  - Support email is written in the person's own mail app.
  - Crash reports come from Apple, if the person opted in.
- The privacy manifest ships in the bundle (`native/Packaging/PrivacyInfo.xcprivacy`). It declares no tracking, no
  collected data and the required-reason APIs: UserDefaults CA92.1, file timestamps C617.1 + 3B52.1, and system boot
  time 35F9.1.

## Export compliance

`ITSAppUsesNonExemptEncryption = false` is already in Info.plist, so the upload asks nothing. The only cryptography is
CryptoKit SHA-256, which fingerprints a connection's secret and audit arguments. That is hashing, not encryption.
There is no TLS, because the app has no networking code.

## App Review notes (paste into the Review Notes field)

> Verbinal Code is a local-only developer tool. Notes for review:
>
> 1. **No network.** The app makes no network connections; it has no networking code and no network entitlement.
>    Help ▸ Verbinal Code Help and Privacy Policy open verbinal.com in the user's browser. Report an Issue opens a new
>    email in the user's mail app.
> 2. **File access** is only through the folder the user selects (Open panel, drag-and-drop, Open With), kept with
>    security-scoped bookmarks. The app reads the folder to draw the visualization. The built-in editor writes only
>    inside that grant, and only on an explicit user action or the opt-in auto-save.
> 3. **git is optional.** When Apple's git is installed, the app runs it with read-only commands for the file list
>    and the History timeline. Without git, it opens folders by walking them. No git binary is bundled.
> 4. **Optional AI-assistant connection (MCP), off by default.** It is a local inter-process interface over a Unix
>    socket in the app's App Group container, used by developer tools on the same Mac, such as AI coding
>    assistants. It is enabled only by the user's switch in Settings ▸ AI Agent (“Allow external AI agents”).
>    Every assistant session must be allowed by the user in a window. Changes the user has not allowed wait in a
>    Pending Changes window for the user's decision, and every call is logged locally. An assistant can show the
>    user where a control is by drawing a highlight over the app's own window. To do this, the app reads its own
>    accessibility tree; it never reads other apps or the screen, and it asks for no Accessibility or Screen
>    Recording permission.
> 5. **Optional registration with Claude Desktop (user-initiated).** If the user clicks “Register with Claude
>    Desktop” (Settings ▸ MCP Clients), the app asks for that app's configuration folder through the standard Open
>    panel. It then merges one entry into `claude_desktop_config.json`: a `.bak` backup is kept first, other keys are
>    preserved, and the write is atomic. The entry points at this app's own signed binary in `mcp` mode. Nothing is
>    downloaded or installed. For other assistants, the app only shows a snippet for the user to copy.
> 6. **To test:** launch the app and accept the Terms of Use it shows on first launch (tick the box, then I Agree;
>    the same Terms are published at verbinal.com/verbinal-code/terms). Then choose File ▸ Open Folder…, and select
>    any folder of source code. The 3D board assembles. The right-panel tabs show the editor, search and history. Settings ▸ AI Agent shows the assistant
>    controls; using them needs a separate MCP client app, which is not required to review the app.
> 7. Very large folders (tens of thousands of files) open in stages: a structural preview first, then the full map.
>    All of this is computed locally.

## Screenshots (capture on the signed build; 2880×1800, or another accepted Mac size)

1. Hero: an archipelago overview of a mid-size repository (bases mode, labels visible).
2. Editor split: CodeWorld on the left; the Code tab on the right with diagnostics and occurrence highlights.
3. A refactor: the “Move function to file” preview, or the rename preview bar.
4. The History timeline mid-scrub, with the world rebuilding.
5. An assistant at work: a pointer hint ringing a control, with Pending Changes or the robot's AI Agent popover open.
   Use a real session from a real MCP client.

Use `testHeroShotOffscreen` (→ /tmp/verbinal-hero.png) only as a framing reference. App Store screenshots must show
the real UI.

## Version

0.0.1 is set in one place: Xcode ▸ VerbinalCode target ▸ General ▸ Version. The build number is automatic (the git
commit count), and About shows “Version 0.0.1 (build)” and the commit.
