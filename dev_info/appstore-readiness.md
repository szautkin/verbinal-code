# Mac App Store readiness — audit results + submission checklist (2026-07-02)

Full-source audit (agent-swept, findings verified). Code fixes for everything fixable in-repo landed
the same day; what remains is account/packaging work and on-device verification.

## Fixed in code (this audit)

- **W1** Relaunch ran git BEFORE holding the repo's security scope → last repo silently never reopened
  sandboxed. `lastSavedRoot()` now holds the persisted bookmark scope first (AppModel).
- **W2** Picking a SUBFOLDER granted only the subfolder while git/watcher/`.verbinal-code` writes hit the
  toplevel. The picker now re-prompts once, pre-targeted at the git toplevel (RepoPicker).
- **W4** Dropped `com.apple.security.network.client` — the app has no network code (verified: no
  URLSession/NWConnection); the MCP unix socket needs no network entitlement.
- Plus 10 code-quality findings from the same sweep (flash/selection flag interplay, repo-store write
  ordering, marks-debounce toggle race, stale orbit pivot on Q/E, base-recolor rebuild-per-tick,
  no-op flights polluting camera history, ghost pinned-file, card draft leakage across islands,
  `.verbinal-code/*` watcher noise, island-drag vs whole-island selection).

## Verified clean (no action)

- Security-scoped bookmarks: created `.withSecurityScope`, persisted, resolved + held process-wide;
  watcher holds independently. In-repo `.verbinal-code` writes are inside the user-selected RW grant.
- Exports via NSSavePanel/powerbox; MCP disk captures confined to the open repo (prompt-injection
  guard); all temp = container tmp; zero literal `/tmp` at runtime.
- No private/risky API (dlopen/mach/AX/IOKit/`/bin/sh` all clean); Metal compiled from source via the
  supported `makeLibrary(source:)`.
- git invocations are exhaustively read-only (`rev-parse`, `log`, `ls-files`, `diff-tree`, `archive`).
- Crash hygiene: SIGPIPE ignored first; alerts on main; no force-unwraps in startup; Metal-less
  hosts degrade; container path fallbacks are total.
- Privacy: no telemetry, no network — App Store privacy questionnaire = "no data collected";
  export compliance = no encryption.

## Remaining submission checklist (account / packaging / on-device)

1. **Identifiers (BLOCKER)**: register the real bundle ID + team; replace the placeholder
   `A4ABW5VD88.com.codebg.VerbinalCode` in `native/VerbinalCode.entitlements`,
   `MetaRepo/AppContainer.swift` (`appGroupID`), and `MCP/MCPServer.swift` (`appBundleID` + legacy
   container probe) IN LOCKSTEP.
2. **App Group + profile (BLOCKER)**: create the App Group in the developer portal; MAS provisioning
   profile embedding it; codesign the .app with these entitlements (the binary is BOTH the GUI and the
   `mcp` bridge).
3. **Info.plist / bundle (BLOCKER)**: the repo builds a bare SPM binary — the Xcode app target takes
   its bundle keys from **`native/Packaging/Info.plist.template`** (identifier placeholder, versions,
   `LSMinimumSystemVersion 14.0`, `LSApplicationCategoryType public.app-category.developer-tools`,
   copyright, `ITSAppUsesNonExemptEncryption=false`, `NSPrincipalClass=NSApplication`, and
   `CFBundleDocumentTypes` claiming `public.folder` as Viewer/Alternate so a repo folder can be
   dropped on the **Dock icon** — `AppDelegate.application(_:open:)` already routes it). NO
   usage-description strings are needed (no camera/mic/AppleEvents).
4. **On a signed sandboxed build, verify end-to-end**: open repo → git listing works (child git inherits
   the parent's scope — the one design bet needing device proof), overlay/marks write, FSEvents fire,
   relaunch reopens the last repo, `VerbinalCode mcp` launched by an MCP client reaches the App Group
   socket, export panel works, Claude-config grant flow works.
5. **No-CLT machine**: `/usr/bin/git` is the Xcode CLT shim — verify the failure message on a Mac
   without CLT and consider a friendlier "install Command Line Tools" alert.
