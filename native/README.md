# Verbinal Code — native macOS

> Status: **Shipping-quality, pre-submission** · pure **Swift + Metal** · macOS 14+ · MPL-2.0
> (This README describes the code as it IS. The original planning docs live beside it —
> `01-architecture.md` … `06-pure-swift-parsers.md` — and in `../arc-dec/`; treat those as history.)

**Verbinal Code renders a repository as a living 3-D world — the CodeWorld**: the repo splits
into an archipelago of octagon islands (deterministic directory clustering + hub extraction), files
are boxes sized by √LOC, functions are kind-shaped glyphs, dependencies are link beams, and the whole
scene is an RTS: orbit around what you grab, box-select, drag files between islands, spray graffiti
tags, recolor and reshape. A built-in code editor (syntax highlighting + diagnostics via the local
ParserKit package, project search, defs/callers, multi-caret, and real refactors — scope-aware
rename, extract function, move-function-to-file) and a commit time-travel view ride along.
Every user-driven interaction is also exposed to AI agents over a **131-tool MCP surface**
(`VerbinalCode mcp` bridges stdio to the running app's App Group socket).

**git is optional.** With Apple's git present the loader uses exact working-tree semantics and the
History timeline lights up; on a clean Mac (no Command Line Tools) any folder of code still opens
via a junk-skipping filesystem walk — the app says which mode you're in.

## Layout

```
Sources/VerbinalCode/
  Core/       repo model, scene overlay (slabs/groups/pins/marks), watchers, access
  Analysis/   function extraction, call graph, base clustering, classifiers
  Scene/      BoardScene build (layout plan → GPU instances + picks), plate transforms
  Render/     Metal renderer + passes (HDR, bloom, DoF, shadows…), camera, picking
  Shell/      SwiftUI panels (slabs, selection, legend…), cards, editor, minimap
  App/        AppModel (state), ContentView, toolbar, menus, delegate
  MCP/        the agent surface: tools, actions, sockets, sidecar
  MetaRepo/   per-project persistence + the committable .verbinal-code repo store
  Git/        read-only git shell-outs + parsers, commit timeline
ParserKit/    sibling package: pure-Swift lexers/highlighting/diagnostics (12+ languages)
Packaging/    Info.plist, Assets.xcassets (app icon) + its generator, privacy manifest, make-app.sh
VerbinalCode.xcodeproj   the Mac app target (signing, version, archive); entitlements at ./VerbinalCode.entitlements
```

## Build · run · test

```bash
swift build                    # bare dev binary (unsandboxed; Dock icon set at runtime)
swift run VerbinalCode         # launch the app
swift test                     # 550+ tests, incl. offscreen GPU render + editor snapshots
python3 ../qa_test/run_mcp_tools.py --bin .build/debug/VerbinalCode   # MCP coverage harness
```

The Mac app is built in Xcode: open `VerbinalCode.xcodeproj` (scheme **VerbinalCode**). Its source folder is
synced with `Sources/VerbinalCode`, so files added for `swift build` join the Xcode build automatically. Bundle ID,
team and version live in the target's settings (General / Signing & Capabilities); the build number + commit are
stamped automatically. It runs sandboxed with `VerbinalCode.entitlements` (user-selected repo access via
security-scoped bookmarks; App Group socket for the MCP bridge). Ship with Product ▸ Archive → Distribute App.
`Packaging/make-app.sh` builds the same target ad-hoc signed for local/CI checks. Checklist:
`../dev_info/appstore-readiness.md`.

## Persistence

- Per-project authored state (layout overlay, legend, sprays, notes) lives in the app container.
- **Committable, team-shareable**: toggling "Store layout in repo" writes deterministic
  `.verbinal-code/overlay.json` + `marks.json` inside the repository — repo wins on load, saves
  dual-write, external edits (git pull) apply live.

## License

MPL-2.0 (see `../LICENSE`); provided AS IS, no warranty (`../publishing/terms-of-use.md`). No telemetry, no network.
