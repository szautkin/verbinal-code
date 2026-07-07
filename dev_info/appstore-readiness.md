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
4. **On a signed sandboxed build, verify end-to-end** (NOTE 2026-07-07: every earlier "sandboxed
   local test" was unsandboxed — the missing CFBundleExecutable made codesign sign around the plist,
   so entitlements never attached; fixed + self-checked in make-app.sh, but the items below need a
   RETEST on the now-actually-sandboxed build): open repo → git listing works (child git inherits
   the parent's scope — the one design bet needing device proof), overlay/marks write, FSEvents fire,
   relaunch reopens the last repo, `VerbinalCode mcp` launched by an MCP client reaches the App Group
   socket, export panel works, Claude-config grant flow works.
5. ~~**No-CLT machine**~~ **SOLVED IN CODE (2026-07-07), beyond the ask**: the app now WORKS without
   git entirely — `RepoLoader.loadOutcome` falls back to a junk-skipping filesystem walk (dot-dirs +
   node_modules/build/… pruned, symlinked-temp-safe, deterministic order), so any folder of code
   opens on a clean Mac; drops/relaunch/watcher all ride the same choke point (`workingPaths`).
   Walk-mode and >6000-file truncation are ANNOUNCED via flashInfo instead of silently showing a
   partial world; only the History timeline degrades (and says why + how to get git). An all-ignored
   real git repo still refuses the walk (it would show exactly the ignored files). GitlessModeTests
   pins all of it with an injected no-git runner.

## Packaging kit (2026-07-07)

- **`native/Packaging/PrivacyInfo.xcprivacy`** — the REQUIRED privacy manifest: no tracking, no data
  collection, no network; accessed-API reasons declared for UserDefaults (CA92.1), file timestamps
  (C617.1 + 3B52.1 user-granted files), system boot time (35F9.1, mach time for animation).
- **`native/Packaging/make-app.sh`** — SPM release binary → signable `Verbinal Code.app` (Info.plist
  template + icns + privacy manifest + entitlements), ad-hoc by default for local sandboxed testing;
  `--mas` with IDENTITY/INSTALLER_IDENTITY/PROFILE produces the App Store .pkg for Transporter.

## THE remaining user-only items (need the Apple Developer account; nothing else is left)

1. Register the real bundle id + team; replace `A4ABW5VD88.com.codebg.VerbinalCode` IN LOCKSTEP in:
   `native/VerbinalCode.entitlements`, `native/Packaging/Info.plist.template`,
   `MetaRepo/AppContainer.swift` (appGroupID), `MCP/MCPServer.swift` (appBundleID).
2. Create the App Group + MAS provisioning profile in the portal; pass them to `make-app.sh --mas`.
3. App Store Connect listing (name, screenshots, category developer-tools, privacy questionnaire =
   "no data collected", export compliance = no encryption) and the on-device verification pass of
   checklist item 4 on the signed sandboxed build.
