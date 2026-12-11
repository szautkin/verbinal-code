<p align="center">
  <img src="native/Packaging/app-icon-1024.png" width="128" height="128" alt="Verbinal Code icon">
</p>

<h1 align="center">Verbinal Code</h1>

<p align="center"><strong>See your codebase as a world</strong></p>

<p align="center">
  <a href="https://verbinal.com/verbinal-code">Website</a> ·
  <a href="https://verbinal.com/verbinal-code/support">Help &amp; FAQ</a> ·
  <a href="https://verbinal.com/verbinal-code/privacy">Privacy policy</a> ·
  <a href="https://verbinal.com/verbinal-code/terms">Terms of use</a> ·
  <a href="https://verbinal.com/fr/verbinal-code">Français</a>
</p>

A native Mac app that turns any folder of source code into CodeWorld, a living 3D archipelago. The architecture you
usually only imagine becomes something you can fly through, read and edit. Your coding assistant can work in it beside
you, on your terms.

**Coming soon to the Mac App Store** · macOS 14 or later · Apple silicon

## How it works

1. **Open any folder of code:** a git repository or a plain folder. git is optional.
2. **Watch it assemble** into an archipelago. Modules become islands, their files stand on them, and links show what
   depends on what.
3. **Open an island** to see the calls inside it, or select files to read and edit them side by side.
4. **Scrub through history** (with git) and watch the world rebuild at any commit.
5. **Bring your coding assistant.** Claude, Codex, Cursor or any MCP client can see what you see, point things out to
   you, and propose changes that you approve.

## What's in it

- **Structure at a glance.** Modules become islands, and imports become the links between them. Shared hubs, external
  packages and outside-world channels show how everything hangs together. Orbit, select and fly like in a strategy
  game.
- **Built for huge repositories.** A half-million-file checkout shows its shape in seconds, drawn from git's own index
  before a single file is read. Large repositories map folders to islands: open one to see the calls inside it, and
  drill into its sub-folders as deep as you need. Smaller projects get islands inferred from how the code depends on
  itself.
- **A real editor, built in.** Syntax highlighting and syntax-error marks for many languages, project-wide search, and
  jump to a definition or its callers. Refactorings show a preview before they apply: scope-aware rename, extract
  function, and moving a function to another file.
- **A native Mac app.** Built in Swift, SwiftUI and Metal, with no Electron and no web wrapper.

## AI assistants, on your terms

Turn it on, and your coding assistant connects over a local MCP channel on your Mac:

- **You allow each session.** Nothing connects until you say so.
- **You set the rules.** Code edits wait for you in Pending Changes until you apply them. You decide which kinds of
  change may go ahead without asking.
- **Every step is logged.** Each call and each change is recorded with the assistant's reason, in session logs you can
  read, export or delete.
- **It shows you, too.** The assistant can point to controls on screen as it explains them.
- **It follows your AI Guide,** the standing instructions you write for every assistant.

How to connect Claude Desktop, Claude Code, Codex, Cursor and others, and what an assistant may change without asking:
[Help & FAQ](https://verbinal.com/verbinal-code/support).

## Private by design

No account, no telemetry, and no internet access at all. The app reads only the folder you choose, inside the macOS
sandbox. Verbinal Code never sends your code anywhere.

What the app stores, and where: [Privacy policy](https://verbinal.com/verbinal-code/privacy).

## Build from source

You need a Mac with Apple silicon, macOS 14 or later, and Xcode with Swift 6 or later.

```bash
cd native
swift build                      # development build (unsandboxed)
swift run VerbinalCode           # launch it
swift test                       # the app's tests
(cd ParserKit && swift test)     # the syntax package's tests
```

The sandboxed Mac app is built in Xcode from `native/VerbinalCode.xcodeproj` (scheme **VerbinalCode**). Choose your own
team under Signing & Capabilities. `native/Packaging/make-app.sh` builds the same app ad-hoc signed, for local checks.

To run the same test gate as CI before each push, enable the repository's hooks once per clone:

```bash
git config core.hooksPath .githooks
```

The code's layout, persistence and the MCP bridge are described in [`native/README.md`](native/README.md).

## Repository layout

| Path | What it holds |
|---|---|
| [`native/`](native/) | The Mac app (Swift, SwiftUI, Metal) and ParserKit, its pure-Swift syntax package |
| [`publishing/`](publishing/) | The source text of the [verbinal.com pages](https://verbinal.com/verbinal-code) and the App Store listing |
| [`docs/`](docs/) | Guides: AI agents in the app, building an architecture on the board, Blueprint Mode |
| [`dev_info/`](dev_info/), [`next_dev_info/`](next_dev_info/) | Development plans, the App Store readiness checklist and QA reports |
| [`qa_test/`](qa_test/) | QA and MCP test harnesses |
| [`arc-dec/`](arc-dec/), [`SESSION.md`](SESSION.md) | The original design record, June 2026 |

## Support

- **Help & FAQ:** [verbinal.com/verbinal-code/support](https://verbinal.com/verbinal-code/support)
- **Email:** [support@verbinal.com](mailto:support@verbinal.com). In the app, **Help ▸ Report an Issue** starts an email
  that already includes your version.

## License

The source code is available under the [Mozilla Public License 2.0](LICENSE). The app includes swift-syntax under the
Apache License 2.0 with the Runtime Library Exception; see [`THIRD-PARTY.md`](THIRD-PARTY.md). Using the app is covered by its
[Terms of use](https://verbinal.com/verbinal-code/terms).

© 2026 Serhii Zautkin · [verbinal.com](https://verbinal.com)
