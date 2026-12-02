# Mac App Store readiness — audit results + submission checklist (updated 2026-11-30)

## 2026-11-30 re-review — 28 commits since the July audit (4fea4cd..HEAD), proven on the signed sandboxed .app

An independent read-only compliance pass over the diff found no new sandbox violation, entitlement, private API,
subprocess or undeclared required-reason API. Building and running the real signed sandboxed bundle found more:

- **BLOCKER (functional) — git never ran in the App Store build.** `/usr/bin/git` is the Xcode shim; it hands off
  to `xcrun`, which refuses inside an App Sandbox (`xcrun: error: cannot be used within an App Sandbox`, logged by
  the signed build). Every repo would have opened as a plain folder with no History. The app now runs the
  INSTALLED git directly (`SystemGitRunner.installedGit`); on the signed sandboxed .app: `git available` +
  `opened …: 2 files via git` (a repo inside the container, opened with `--repo`).
- **SECURITY — opening a repo could run a program it named.** Index-reading git commands honour a repo's
  `core.fsmonitor`; demonstrated with Apple git 2.54 (a plain `ls-files` executed the configured script). Every
  git invocation now carries `-c core.fsmonitor=false` (`AppStoreHardeningTests` replays the attack).
- **UPLOAD BLOCKER — the icon had no 1024 px image** (ITMS-90236). The source PNGs were 2048 px (the generator
  rendered at Retina scale), so `iconutil` silently dropped them. Sources fixed (1024 px, Display P3 kept), the
  generator now draws at exact pixel size, and `make-app.sh` builds the .icns AND `Assets.car` from
  `AppIcon.appiconset` on every run — and refuses to finish without `ic10`.
- **Upload risks** — `make-app.sh` now stamps the full `DT*` toolchain set from the real Xcode (a `--mas` build
  fails rather than invent one), and `--mas` adds `com.apple.application-identifier` +
  `com.apple.developer.team-identifier` (from `TEAM_ID` or the identity's "(TEAMID)"), requires `PROFILE`, and
  checks the App Group carries the team prefix.
- **App Review UX** — on a Mac without the Command Line Tools, RUNNING the shim pops "Install Command Line
  Developer Tools?". Availability is now decided by looking for an installed git; nothing is executed otherwise.
- **Privacy manifest** — the MCP build stamp read the executable's mtime (outside the declared C617.1/3B52.1);
  the packaged app now reports its version instead (mtime only for bare dev binaries).
- **Robustness** — the git-less walk no longer resolves symlinks per file (root via `realpath`, which keeps the
  `/private/var` prefix Foundation strips) and stops when superseded; "Show all" no longer carries over to other
  repos or a relaunch; a headless `NSApp` can no longer trap the failed-load path.
- **Universal binary** — `UNIVERSAL=1 ./make-app.sh` builds arm64 + x86_64 (both slices `minos 14.0`). The Intel
  slice is UNTESTED here (this Mac has no Rosetta); prove it on an Intel Mac before shipping universal.
- Noted, not changed: the Tier 0 `ls-files --debug` output is buffered whole (~100 MB on Chromium; only after
  "Show all" on a huge repo).
- Diagnostics: the app logs `git available|not available (installed: …)` at launch and `opened …: N files via
  git|walk` per load — read them with `/usr/bin/log show --predicate 'subsystem == "com.codebg.Verbinal.apps.code"'`
  (in zsh, a bare `log` is a shell builtin and silently shows nothing).

### 2026-12-01 — the release path is Xcode

`native/VerbinalCode.xcodeproj` (target + scheme **VerbinalCode**) builds, signs and archives the app; `make-app.sh`
now builds that same target ad-hoc for local/CI checks (no more `--mas`/Transporter path).

- **Identity** (fixed, from the `com.codebg.Verbinal.apps.*` family): bundle id `com.codebg.Verbinal.apps.code`,
  team `A4ABW5VD88` (the team Verbinal and Verbinal Thought ship under — never a placeholder), App Group
  `A4ABW5VD88.com.codebg.Verbinal.apps.code`. Set in the target's settings; the entitlements + the two Swift
  constants are pinned to them by `XcodeProjectTests`.
- **Version**: General ▸ Version (MARKETING_VERSION, 0.0.1). The build number is automatic — the target's
  "Stamp build number + commit" phase writes the git commit count + the commit into the built Info.plist (the
  General ▸ Build field is not used). About reads them back: "Version 0.0.1 (539)", "Built from commit …".
- **Signing**: Automatic, team A4ABW5VD88. Xcode creates the Mac App Store profile (and registers the bundle id)
  when you Distribute; App Store Connect's New App ▸ Bundle ID list shows the id once it is registered.
- **Architectures**: arm64 (Release `ARCHS`). For Intel too: Build Settings ▸ Architectures ▸ Standard — after
  testing on an Intel Mac.
- Verified on 2026-12-01: the Xcode-built, sandboxed app runs as "Verbinal Code", finds git and opens a repo
  via git; the Assets.car icon carries every size to 1024 px (actool's small AppIcon.icns is normal — the shipped
  Verbinal app's Xcode archives are identical).

### What is left — all needs your Apple account or a real device

1. **Register the bundle id** `com.codebg.Verbinal.apps.code` (Xcode does it on the first Distribute, or
   developer.apple.com ▸ Identifiers ▸ + ▸ App IDs), then create the app record in App Store Connect with it.
2. **Archive + upload**: Xcode ▸ Product ▸ Archive → Distribute App → App Store Connect → Upload (automatic
   signing creates the distribution certificate/profile if missing). Archive from a clean commit (the build
   phase warns otherwise). Then TestFlight.
4. **On the signed build, on a device** (the part no automation here can do):
   a. Open Folder… → pick a git repo OUTSIDE the container → the History tab lists commits. This proves the git
      child process can read a folder granted through the Open panel — the one remaining unproven sandbox bet.
   b. Edit a file in another editor → the board updates (watcher). c. Quit + relaunch → the repo reopens.
   d. MCP bridge reaches the App Group socket. e. Export panel. f. "Connect to Claude Desktop" grant flow.
   g. On a Mac WITHOUT the Command Line Tools: opening a folder shows no install dialog and the walk opens it.
   h. Launched from Finder (not a terminal), an assistant's point_at_ui draws its hint and macOS asks for no
      Accessibility permission (the pointer reads only the app's own windows).
5. **App Store Connect**: the app record; publish verbinal.com/verbinal-code (product, support, privacy, terms; EN +
   FR). The texts and the hand-off brief are in `../publishing/` (README.md); the pages are drafted in
   `verbinal-landing`, not pushed. Screenshots (2880×1800); every form field in `../publishing/app-store-connect.md`;
   privacy = no data collected; age rating; price.
6. **Decide**: Apple-silicon-only (default) or universal (test on an Intel Mac first).

(Item 3 was the `make-app.sh --mas` upload; Xcode's Archive/Distribute replaced it.)

---

# Previous audit (2026-07-02)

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
