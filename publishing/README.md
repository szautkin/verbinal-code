# Publishing Verbinal Code: hand-off kit

This kit holds everything the public sees about Verbinal Code outside the app: the web pages on verbinal.com and the
App Store Connect form. The texts here are the **source of truth**. The website copies them; it does not rewrite them.

It is written for two readers:

- **The agent preparing the verbinal.com pages** (repo `~/projects/verbinal-landing`): start at “The task”.
- **The owner filling App Store Connect:** `app-store-connect.md`, plus “Decisions only the owner makes”.

| File | Becomes | Status |
|---|---|---|
| `product-page.md` | `https://verbinal.com/verbinal-code` (+ `/fr/…`), the App Store **Marketing URL** | live |
| `privacy-policy.md` | `https://verbinal.com/verbinal-code/privacy` (+ `/fr/…`), the App Store **Privacy Policy URL** | live |
| `support.md` | `https://verbinal.com/verbinal-code/support` (+ `/fr/…`), the App Store **Support URL** | live |
| `terms-of-use.md` | `https://verbinal.com/verbinal-code/terms` (+ `/fr/…`), and the Terms the app asks people to accept | live |
| `app-store-connect.md` | the App Store Connect fields (not a web page) | ready |

The app links to `/verbinal-code/support` and `/verbinal-code/privacy` itself, through `AppLinks` in
`native/Sources/VerbinalCode/Shell/VerbinalLook.swift`. **Never rename those two paths.**

## The task (for the landing agent)

**Starting state.** In `verbinal-landing`, the local branch `verbinal-code-pages` (commit `5c75a8f`) holds drafts of
the product, privacy and support pages (EN + FR), the sitemap entries and the app icon. The branch has never been
pushed. The drafts were built from Verbinal Thought's page chrome on 2026-11-30, **before** the app gained its
AI-assistant controls: sessions you allow, Pending Changes, session logs, the AI Guide and the on-screen pointer. Their
privacy and support text is now wrong in places. For example, the draft says “the tools that would change files are
not available in normal use”, which is no longer true. `main` has one newer commit (`57dfd37`, a blog post), so rebase
the branch onto `main` first.

**Steps.**

1. Run `git switch verbinal-code-pages && git rebase main`.
2. Replace the body text of `verbinal-code/{index,privacy,support}.html` with this kit's text. Keep the page chrome,
   classes and section structure the drafts already have, which mirror `verbinal-thought/`. In `product-page.md`,
   ⟵ NEW / ⟵ CHANGED marks what differs from the draft.
3. Add `verbinal-code/terms/index.html` and `fr/verbinal-code/terms/index.html`, built from the privacy page's chrome.
   Its single paragraph that depends on Decision 1 must be resolved by the owner first; ask, do not pick.
4. Add **Terms** wherever the Verbinal Code pages link Privacy and Support: the header nav, the footer and the
   closing links, in EN and FR.
5. Write the French mirrors per `TRANSLATING.md`:
   - fr-CA, the app family's terminology (Réglages, bac à sable…), guillemets « » and a non-breaking space before
     `: ; ! ?`;
   - the `LANGSWITCH` sentinels, the hreflang trio and a self-canonical link;
   - on the legal pages (privacy, terms, support), the note that **the English version prevails**.

   The app is English-only, so **on-screen names stay in English** inside the French text, e.g.
   « Allow external AI agents », Settings ▸ AI Agent, Pending Changes.
6. In `sitemap.xml`, add `/verbinal-code/terms` and `/fr/verbinal-code/terms` with their hreflang pair, and update
   `lastmod` on the pages you changed.
7. Use the kit's “Last updated” date (2026-12-02) on the privacy and terms pages, unless the text changes again.
8. Check locally:
   - Run `python3 -m http.server` in the repo and open every page in both languages.
   - Every internal link must resolve, including the new Terms links.
   - The EN and FR switches must point at each other.
   - Nothing must refer to a page that does not exist.
9. Commit on the branch, ending the message with the repository's usual co-author line. **Do not push.** Pushing
   deploys verbinal.com through Netlify, and only the owner approves that.

**Rules.**

- **Add no claim the kit does not make.** If a sentence must change, change it in this repo first, with the code that
  makes it true (see the ledger below), then copy it.
- **App Store wording.** Until the app is live, say “Coming soon to the Mac App Store” as plain text. Once it is live,
  use Apple's official “Download on the Mac App Store” badge from Apple's marketing resources, linked to the app's
  `apps.apple.com` URL. Never use a home-made badge.
- **Contact:** `support@verbinal.com` only. Use no personal addresses.
- **Analytics.** Every verbinal.com page carries the site's Google tag (gtag.js), and so do these drafts. The privacy
  policy says so in one line (“This website”). Keep that line as long as the tag is on the page.

## Decisions only the owner makes

Status 2026-12-02: the pages are **live** on verbinal.com (EN + FR: product, privacy, support, terms), and the app
asks every person to accept the same Terms on first launch (Verbinal's gate, `native/Sources/VerbinalCode/Legal/`).

1. ~~Is the source code public?~~ **Decided: yes (paragraph A)** — the live Terms say the source is available under
   MPL-2.0 at github.com/szautkin/verbinal-code, and so do the app's About and its accepted Terms. **Open:** the
   repository is still private, so that link answers 404 until it is made public (GitHub ▸ Settings ▸ General ▸
   Danger Zone ▸ Change visibility). A history scan on 2026-12-02 found no keys, tokens or credential files in any
   commit; commit metadata will show the author addresses used (a hostname-based one and a personal one).
2. ~~Push `verbinal-landing`~~ **Done** — published 2026-12-02.
3. **Price:** free or paid. App Store Connect ▸ Pricing; nothing in the kit depends on it.
4. **The home page link:** whether, and when, verbinal.com's home page links to Verbinal Code.
5. **Apple silicon only, or universal.** The pages say Apple silicon. A universal build means testing on an Intel Mac
   first, then changing the requirement lines. `PublishedClaimsTests` fails until the pages say so.
6. **Optional: a lawyer's read** of the terms and privacy policy. They are written plainly and checked against the
   code, but they are not legal advice.

**Changing the Terms later:** edit `terms-of-use.md`, then the same words in `LegalText.swift` (`LegalTextTests`
fails until they match), and raise `LegalText.version` if the change is material: everyone is asked to accept again
on their next launch.

## Claims and where they are true

Every factual sentence in the kit rests on the code below. `native/Tests/VerbinalCodeTests/PublishedClaimsTests.swift`
pins the ones a later change could quietly break. When it fails, change the app back, or change the published text in
the same commit.

| Claim | Where it is true | Pinned |
|---|---|---|
| No internet access: no network entitlement, no networking code | `native/VerbinalCode.entitlements`. The Sources have no URLSession, NWConnection or URLRequest | ✓ |
| Privacy manifest: no tracking, no collected data | `native/Packaging/PrivacyInfo.xcprivacy` | ✓ |
| Assistants are off until “Allow external AI agents” is turned on | `App/AppModel.swift:668` (`mcpEnabled = false`), `Shell/SettingsWindow.swift:129` | ✓ |
| Each session is allowed by the person; it ends after an hour without calls by default | `MCP/SessionApprovals.swift:143` | ✓ |
| What goes ahead without asking: layout, notes and marks, new files, removing what an assistant made; code edits ask | `MCP/ToolClass.swift:37` (`allowedByDefault`) | ✓ |
| Every change carries its reason (`why`) | `MCP/MCPServer.swift`, the change path; `ToolClassTests` | — |
| An assistant writes into the repository only as a change: an edit, or a picture saved with `capture_scene`'s `path` | `MCP/ToolClass.swift` (`resolve`), `SessionGateTests.testACaptureSavedIntoTheRepositoryIsAChangeOfItsFiles` | ✓ |
| Session logs: 10 days and 10 MB, 2 MB per log, open sessions kept | `MCP/SessionLog.swift:101` (`SessionLogStore`) | ✓ |
| An assistant reads its own session's log and lists the others without their content | `MCP/VerbinalTools.swift` (`get_session_log`, `list_session_logs`) | — |
| Activity History holds at most 200 entries and has a Clear button | `MCP/AgentActivityHistory.swift:49`, `Shell/AgentSessionsSettings.swift:162` | ✓ |
| The system-log line has a hash of the arguments, never the arguments | `MCP/AgentAudit.swift:24` | — |
| Viewing, pointing at controls and putting text on the clipboard are not changes (no approval during a session) | `MCP/ToolClass.swift` (the `.view` set: `point_at_ui`, `copy_to_clipboard`, camera and panel tools) | — |
| Pictures of the app's own windows only | `Shell/WindowCapture.swift:21` (`cacheDisplay` of the app's window) | — |
| The pointer reads only the app's own accessibility tree | `UIPointer/Elements/AXElementSource.swift:77` (`AXUIElementCreateApplication(getpid())`) | — |
| Claude Desktop: written only after a folder grant, with a backup first | `MCP/MCPIntegrationService.swift:140` | — |
| Other assistants get a snippet to copy; their files are never edited | `Shell/MCPClientsExtras.swift:6` (`AssistantRecipes`) | — |
| Help, Privacy and Report an Issue (mailto) are links the browser or mail app opens | `Shell/VerbinalLook.swift:5`, `MCP/MCPIntegrationService.swift:229` | ✓ |
| git: the installed one only, read-only commands, a repository's own commands never run | `Git/GitRunner.swift:47` (`core.fsmonitor=false`), `AppStoreHardeningTests` | — |
| In-repository layout only with “Store layout in repo”, or when the folder already exists | `Shell/SlabsPanel.swift`, `MetaRepo/RepoOverlayStore.swift` | — |
| Past 60,000 files, folders become islands | `App/AppModel.swift:890` (`aggregateAboveFiles`) | — |
| macOS 14 or later, Apple silicon | `native/VerbinalCode.xcodeproj` (`MACOSX_DEPLOYMENT_TARGET = 14.0`, `ARCHS = arm64`) | ✓ |
| The Support and Privacy URLs are the ones the app opens | `Shell/VerbinalLook.swift:5` (`AppLinks`) | ✓ |

Paths in the table are relative to `native/Sources/VerbinalCode/` unless they start with `native/`.

**Still to confirm on the signed App Store build** (with the device checks in `../dev_info/appstore-readiness.md`):
launch the app from Finder, not a terminal, and let an assistant point at a control. The hint must draw without macOS
asking for Accessibility permission. Verbinal ships the same reader, sandboxed, in its App Store release 1.4.3, but this
app's on-screen check ran from a terminal, which may already hold that permission.
