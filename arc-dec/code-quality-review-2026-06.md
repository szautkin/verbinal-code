# Code-quality review — verbinal-code (2026-06-23, branch `feat/scene-graph`)

**Scope:** DRY, SOLID, robustness, testability, general quality across the whole tree (~25.5K LOC Swift +
ParserKit). **Method:** 8 parallel subsystem review agents (App, Render, Scene, MCP, Analysis/Core,
ParserKit, Shell, Tests), each scoring all five dimensions with `file:line` evidence, plus cross-cutting
probes (coupling, robustness heatmap, concurrency surface, layering). The highest-severity findings were
re-verified by hand. Supersedes the older `codeworld-quality-review` memory.

---

## Verdict

Well-engineered code with a few specific, nameable debts — not diffuse sloppiness. Strong at the
language/algorithm level (disciplined error handling, careful concurrency, real golden tests); weak in two
predictable places: **one god object (`AppModel`)** and **several invariants enforced by convention rather
than construction**. Robustness is excellent *in-language* but thin *at the I/O boundaries*, where the only
genuine crash/UB/security risks live.

## Genuine strengths (do not regress)

- **Force-unwrap discipline:** only **5** `try!`/`as!`/`fatalError` sites in 25.5K LOC; every Metal `make*`
  is guard-and-throw (zero `try!` in Render).
- **Layering rule holds:** `Core/`/`Analysis/`/`Git/` import no Metal/SwiftUI (the load-bearing rule of
  `native/01-architecture.md §1`). Only crack: `MetaRepo/ProjectStore.swift:25` → `AppModel.isRunningTests`.
- **Concurrency thought-through:** the `loadGen` supersede protocol, coalesced `renderTick`, and the **MCP
  serve loop genuinely off `@MainActor`** (the "layout hangs MCP" fix *holds* — verified).
- **Uniform layout drift compiler-enforced** via `ShaderCommon.sharedUniformsMSL` + `static_assert` (the old
  "stride 368" hazard is solved).
- **ParserKit robustness:** recursion depth-capped and *proven* by an 8000-deep fuzz test; differential
  tree-sitter oracle.
- **Pure-logic core well-tested:** Analysis pipeline, `ChangeBatcher` (fake clock), `MetaRepoStore`
  (corruption/`.bak` recovery), `GPULayoutTests` (exact MSL offsets), `BoardScene.build()` golden tests.
  The custom editor had logic deliberately extracted to be testable.

---

## Priority 1 — small, high-value fixes

| # | Finding | Location | Dim |
|---|---|---|---|
| B1 | `SIGPIPE` from a client disconnecting mid-reply crashes the whole GUI — bare `Darwin.write`, no `SO_NOSIGPIPE`/`SIG_IGN` anywhere | `MCPSockets.swift:93` | Robust |
| B2 | `GrowBuffer` CPU↔GPU torn write — the only dynamic buffer not ring-buffered, overwritten every drag-frame while the triple-buffered GPU may still read it | `GrowBuffer.swift` | Robust |
| B3 | The quality gate never runs the quality bar — ParserKit tests (incl. the FP-free oracle) are a path dependency `swift test` skips; real-repo soundness is `XCTSkip` unless `REPO_CORPUS` is set | `.githooks/pre-push:11`, `native/Package.swift:15` | Test |
| B4 | FP-free bar leaks: `CallGraph`/`ExternalClassifier` scan **raw** source while the extractor scans **masked** source → false edges/effects from strings/comments feed role/cycle classification | `CodeGraph.swift:64-69,207`; `FunctionExtractor.swift:403` | Robust |
| B5 | `capture_scene` writes a PNG to a caller-supplied absolute path with no confinement (unlike `read_file`/`apply_edit`) — arbitrary write via prompt injection | `AppActions.swift:494-507` | Robust |
| B6 | MCP `tools/call` never validates args against `inputSchema`; missing/mistyped args are silently coerced to sentinels (`""`, `[]`) instead of `-32602 Invalid params` | `MCPServer.swift:176`; `VerbinalTools.swift:212` | Robust |
| B7 | `setThreeD` never resets `isOrthographic=false` going back to 3D; `is3D` is the only View toggle not persisted | `AppModel.swift:138-143` | Robust |

(Remediation status of these at the bottom.)

## Priority 2 — structural themes

**T1 · `AppModel` god object + `.shared` singleton — the root debt.** *(SOLID/DIP/testability)* 1340 LOC,
~13 responsibilities (selection, analysis caches, render coalescing, build-progress state machine, ~20
persisted view prefs, MCP lifecycle, FSEvents watcher, security-scoped resources, git/time-travel, editor
doc, the off-main analysis pipeline, incremental apply, ~30 layout statics). Reached globally:
`AppActions`' ~80 `static func`s bind to `AppModel.shared`; `BoardViewport` reaches it from ~30 sites; 13
test files poke-and-restore the one process-wide instance. Persistence is ~19 raw `UserDefaults` calls + ~20
near-identical setters; `isRunningTests` branches production flow in 3 places. **Highest-leverage move in the
codebase:** a `@Persisted` property wrapper (collapses the setters, centralizes keys) + inject collaborators
(`UserDefaults`, `ProjectStore`, MCP/Watcher factories) through `init`. That deletes the `isRunningTests`
smell, makes analyze/MCP/watch unit-testable, and makes the subsequent
`AnalysisCoordinator`/`HistoryController`/`WatchController` extraction mechanical.

**T2 · Invariants kept by convention, not structure.** *(robustness/DRY)* The plate **rubber-band** invariant
lives in **3 disjoint paths** (build-time rotation over 7 collections in `BoardScene.swift:261-308`, renderer
instance preview in `Renderer.swift:415`, viewport overlay preview in `BoardViewport.swift:300-322`) with
duplicated footprint tests and a duplicated `margin=3` literal — and the git log is a trail of "X detaches on
drag" fixes proving each new overlay is a fresh foot-gun. Same shape as B4 (masked-vs-raw) and the
`analyzerVersion` "remember to bump it" comment. **Fix:** one `PlateTransformer` (footprint + transform →
maps instances, segments, decals, glows, faces, picks) that every plate-moving site routes through, so a new
overlay is opt-in by construction.

**T3 · ParserKit ~70% duplication.** *(DRY/OCP)* `isScreamingCase` copy-pasted **9×**; the `add`/`lineOf`/`diag`
triplet, the identifier-classification cascade, `scanChar`, and the nested-block-comment scanner are
byte-identical across C/C#/Kotlin/Rust — adding a C-family language means copying a ~220-line file.
`SyntaxCore` was meant to be the shared core but holds only data types, while `LexerHighlighter.Grammar`
already proves the table-driven approach works for 4 languages. **Fix:** promote a `LexCore` + `LanguageProfile`
into `SyntaxCore`; C/C#/Kotlin/Rust collapse to a keyword set + a few literal-scanner closures (deletes 400+
lines, kills silent divergences like C's forked `isNumberChar`).

**T4 · `Renderer` god object + the 4 deferred refactors.** *(SOLID/DRY/perf)* `Renderer` is 767 LOC owning
picking, drag transforms, lighting math, encoding, export; `renderFrame` is a 108-line method with 6 inline
pass descriptors. Status of the previously-deferred items: **(a)** shared-MSL-header *half* done (struct
centralized; PCF/fog/noise helpers still duplicated between `Shaders.swift:91` and `BaseplatePass.swift:51`);
**(b)** BillboardPass pending (billboard logic copied across 4 passes); **(c)** dirty-gating partial — the
shadow map needlessly re-renders on *every camera move* (`Renderer.swift:494` gates on `poseChanged`); **(d)**
`build()`/`Renderer` split pending. **Fix:** extract `ScenePicker` (pure, biggest testability win) + per-pass
encoders; split the shadow gate off `poseChanged`.

**T5 · Pervasive small-machinery duplication + view-trapped logic.** *(DRY/testability)* CAD card chrome
copy-pasted across 3 card views (`FunctionCard`/`ScreenCard`/`InfoCard`); the labeled-slider builder
reinvented in 3 panels (`LegendPanel`/`ShapeEditPopover`/`LightingPanel`); `git` `Process` boilerplate in 4
files (`GitMeta`/`GitTimeline`/`RepoLoader` + inline, with hard-coded `/usr/bin/git`, no test seam); the
memoize-by-`sceneVersion` cache in 5 places; 12 per-pass `enum …Error { case build }`. In Shell, the editor
is exemplary but the Legend/Shape panels trap domain logic (style synthesis, seed colors, default/inherit
resolution, `topDirs`) inside `@ViewBuilder` closures where no test reaches it. **Fix:** a shared
theme/component layer (`CalloutCard` modifier, one `MaterialSlider`, color/type tokens) + push style mutation
onto the model; one `Git.run(args:)` behind a protocol; a `TestSupport` target for the duplicated fixtures.

---

## Per-subsystem findings

### App & State
- **[High]** `AppModel.swift:8-1340` — god object, ~13 responsibilities (see T1).
- **[High]** `AppModel.swift:122-353` — ~20 persisted prefs repeat the same mutate→`UserDefaults.set`→`sceneVersion += 1` shape; keys duplicated between init default and setter; `resetLights` re-lists 5 keys. → `@Persisted` wrapper.
- **[High]** ~19 raw `UserDefaults.standard` sites + `isRunningTests` (556) gates production behavior in 3 places; no injected `UserDefaults`/clock seam. → inject through `init`.
- **[Med]** `AppModel.swift:1142-1248` — `analyze(_:gen:contentRoot:)` is a ~107-line function holding the whole pipeline; `gen == loadGen` supersede check hand-repeated ~10×; `applyRepoChanges` duplicates the scaffolding. → extract a non-`@MainActor` `Analyzer` + one `commit(_:gen:)`.
- **[Med]** `AppModel.swift:226,252,495` — three setters call `objectWillChange.send()` redundantly after mutating a `@Published` (the other ~17 don't). → drop them.
- **[Med]** five memoize-by-`sceneVersion` caches repeat the same check/compute/store triple. → one `Memoized<Value>` helper.
- **[Med]** `promptAndLoad`/`exportBoardImage` run blocking `NSAlert`/`NSSavePanel` inside the model — untestable, un-headless. → surface as published state + a thin presenter.
- **B7 (fixed):** `setThreeD` missing `isOrthographic=false` reset; `is3D` not persisted.

### Render / Metal
- **B2 (fixed):** `GrowBuffer` single-buffered torn write (see Priority 1).
- **[High]** `Renderer.swift:509-617` — `renderFrame` 108-line god-method, 6 inline pass descriptors (T4d).
- **[High]** `Renderer.swift:19` — `Renderer` god object (picking, drag, lighting, encoding, export) (T4).
- **[Med]** `Shaders.swift:91-109` vs `BaseplatePass.swift:51-74` — 12-tap Poisson PCF duplicated verbatim; fog/noise/fill helpers live only in Shaders.swift (T4a half-done).
- **[Med]** `DecalPass/PlateGlowPass/DustPass/EdgePass` — camera-facing billboard logic + degenerate-up guard copy-pasted ×4 (T4b).
- **[Med]** `Renderer.swift:494` — shadow map re-rendered on every camera move because the aux gate keys on `poseChanged` (T4c). → split `renderShadow` off the pose.
- **[Med]** `CompositePass`/`BloomPass`/`SSAOPass` each `makeLibrary(source: postFXShaderSource)` — the big post-FX MSL compiled 3× at startup; fullscreen-pipeline creation duplicated ~5×. → compile once on `MetalContext` + a `fullscreenPipeline(...)` factory.
- **[Med]** `ImageExport.swift:21,24` — `ptr.baseAddress!` and `CGColorSpace(name:.sRGB)!` force-unwraps on the user-facing export path. → guard-let.
- **[Med]** 12 passes each declare their own `enum …Error{case build}` under 4 different names. → one `RenderPassError`.
- **[Med]** `PeopleSystem.swift:160-189` — walker spawn uses the global RNG directly (untestable). → inject a seedable RNG.
- **[Low]** `RenderTargets.swift:25-26,136-137` — dead `bloomA`/`bloomB` ping-pong textures + legacy blur shader allocated every resize. → delete.
- **[Low]** `Renderer.swift:730-766` — `buildUniforms()` is a wall of magic tuning constants. → a `RenderTuning` namespace.

### Scene graph (`feat/scene-graph`)
- **[High]** rubber-band invariant in 3 disjoint paths (T2) — `BoardScene.swift:261-308`, `Renderer.swift:415`, `BoardViewport.swift:300-322`.
- **[High]** `BoardViewport.swift:288,210-228` — selection cages cleared (not rubber-banded) during drag; commit/cycle highlight cages never updated by `livePlateDrag` (masked only because they're plate-mode-suppressed elsewhere — a separate, ungated decision).
- **[High]** `BoardViewport.swift:283-284` — `previewBaseLinks` snapshots only currently-visible link kinds; toggling a kind on mid-drag pops on commit.
- **[High]** `BoardScene.build` — god function, ~315 lines, 18 parameters, ≥8 responsibilities. → `BoardBuildRequest` struct + extract the rotation post-pass into a testable `applyPlateRotations(to:)`.
- **[Med]** `BoardScene.swift:261-308` — plate membership derived geometrically from instance XZ vs a padded footprint (margin 3); a glyph near a neighbouring plate is captured by the wrong plate. → assign by originating module.
- **[Med]** `Renderer.swift:298-311,333-344` — marquee + hover-card use the loose AABB center; the exact-OBB fix was applied to ray-picking but not these, so on a tilted plate the card floats off-shape.
- **[Med]** `BoardScene.swift:399-410` — adding a `ShapeClass` requires editing a central `switch`; a new shape silently falls into a full-rect-footprint default (OCP). → footprint policy as a `ShapeClass` property.
- **[Med]** `Renderer.swift:346-362,421` — single-buffered instance writes rely on a hand-proved "4-byte store is atomic" note; `updatePlatePreview` writes a 64-byte matrix the same way with no such argument (one-frame tear).
- **[Med]** `BoardViewport.swift:43-45,167-169` — two `fatalError`s in SwiftUI view setup (no Metal device / pass-init throw) crash the app instead of degrading.
- **[Low]** pervasive magic numbers (`margin=3` ×2, `pad=0.7`, slab `0.32`, glow `0.42`, golden angle); many siblings already live in `Glossary`.

### MCP control surface
- **B1 (fixed):** unprotected `SIGPIPE` (Priority 1).
- **[High]** `AppActions.swift:6-664` — ~660-line `@MainActor enum`, ~80 statics hard-bound to `AppModel.shared` via `static var m`; no injection seam (tests mutate the one shared model). → instance `AppActions(model:)` + split by category.
- **[Med]** `MCPServer.swift:176-185` / `VerbinalTools.swift:212-219` — args never validated against `inputSchema`; ad-hoc coercion ~80× silently substitutes sentinels (B6). → one schema-aware decoder returning `-32602`.
- **[Med]** `MCPServer.swift:154-158` — `serve` swallows all stream errors with a bare `catch`; a framing/overflow error looks identical to a clean disconnect. → distinguish + log.
- **[Med]** `MCPSockets.swift:152-156` — `acceptLoop` does `Task.detached { try? start() }` AND yields the transport (double-start; start failure discarded; a transport accepted after consumer cancel leaks).
- **[Med]** `MCPTransport.swift:71-82,100-106` — read loop blocked in `read(2)` isn't interrupted by `Task.cancel()`; relies on `close(fd)` to wake it. → `shutdown(fd, SHUT_RDWR)` first; document.
- **[Med]** `MCPServer.swift:53-78` — socket-path length limits split/inconsistent (`100` vs `~103`); a divergent hard-coded `/tmp` fallback. → derive from `sun_path` once.
- **B5 (fixed):** `capture_scene` arbitrary write (Priority 1).
- **[Low]** `AppActions.swift:80-86` `confinedURL` is the one security boundary and has no dedicated test (symlink/`..`/repo-root-is-symlink). → add tests.
- **[Low]** `MCPServer.swift:177-179` — a malformed request *with an id* gets silence instead of `-32600`.

### Analysis / Core / data
- **B4 (recommended next):** masked-vs-raw inconsistency (Priority 1) — `CodeGraph.swift:64-69,207`, `FunctionExtractor.swift:403`.
- **[High]** `FunctionExtractor.swift:416-468` — JS/TS/Python declaration heuristics are strictly single-line; a multi-line RHS or wrapped param list is silently missed and untested. → scan continuation lines or document + negative-test the limit.
- **[High]** `FunctionExtractor.swift:378-396` — JS/TS probes not anchored to line start; `jstsMethodName` accepts any indented `NAME(...) {`; FP-free bar asserted only against the specific phantoms fixed. → adversarial fixtures (object-literal args, ternaries, switch arms, IIFEs).
- **[High]** `FunctionExtractor.swift:114-164` + `ConstructClassifier.swift:53,90-104` — word-boundary/identifier/prefix logic duplicated and divergent across extractor and classifier; verb lexicons written twice. → one `Identifier`/lexer helper + one verb table.
- **[Med]** `CodeGraph.swift:64-69` — call edges by name-only textual match link to all same-named functions repo-wide; a common 3-char name manufactures fan-in/out that drives godObject/cycle classification. → document approximation + confidence-gate consumers.
- **[Med]** `GitMeta.swift:43-78` / `GitTimeline.swift:66-78` / `RepoLoader.swift:100-112` — `runGit` `Process` boilerplate copy-pasted 3-4×; hard-coded `/usr/bin/git`; no test seam (T5). → one `Git.run(args:)` behind a protocol.
- **[Med]** `FunctionExtractor.swift:78-112` vs `243-279` — two string/comment maskers; the older `sanitizedBraceLine` (used by `jstsMethodName`) doesn't track block comments/templates. → delete it; test the already-masked line.
- **[Med]** `ConstructClassifier.swift:147-150` — redundant `fanOut` rules + a table of bare magic thresholds; most `Construct` cases untested. → name thresholds, collapse, golden-test per role.
- **[Low]** `CodeGraph.swift:40` — process-wide `nonisolated(unsafe)` regex cache never reset/scoped. **[Low]** `FunctionSymbol.id` same-name/occurrence collision across Swift scopes. **[Low]** `ExternalRef.outbound` is dead persisted data. **[Low]** `analyzerVersion` bump enforced only by a prose comment. **[Low]** file-size/LOC caps are scattered magic numbers that disagree (2MB vs 1.5MB).

### ParserKit
- **[High]** predicate blocks (`isIdentStart`/`isIdentCont`/`isNumberChar`/`firstIsUpper`/`isScreamingCase`) copy-pasted into 6 highlighters; `isScreamingCase` duplicated **9×** package-wide (T3).
- **[High]** `add`/`lineOf`/`diag` triplet byte-identical in 5 hand-written highlighters; `MAX_DIAGS=50` repeated. → a shared `TokenSink`/`DiagSink`.
- **[High]** identifier-classification cascade copy-pasted into 6 highlighters. → one `classifyWord(_:prevDot:keywords:)`.
- **[High]** C/C#/Kotlin/Rust are ~70-80% the same machine (driver, predicates, `scanChar`, nested block comments); adding a C-family language = copy a ~220-line file (T3).
- **[High]** `SyntaxCore` holds only data types + an unused `CSTNode` protocol — intended as the shared core, never became it; `LexerHighlighter.Grammar` proves the table-driven approach. → promote `LexCore` + `LanguageProfile`.
- **[Med]** `isNumberChar` copies diverge silently (C omits `_`); `scanString` reimplemented 5× with uncoordinated newline/raw/verbatim rules; bracket-balance diagnostic message strings diverge for no reason. **[Med]** `Grammar`'s 6 booleans encode 2^6 states, only 4 valid (illegal states representable).
- **[Low]** oversized `highlight()` methods; dead `CSTNode`; magic `50`/`48`/`256`; C/C#/Rust lack an isolation unit-test file (classification rests on the validity-only oracle).

### Shell / UI
- **[High]** CAD card chrome copy-pasted verbatim across `FunctionCard.swift:22-31`, `ScreenCard.swift:39-48`, `InfoCard.swift:30-33` (T5). → a `.cadCallout(width:)` modifier.
- **[High]** labeled-slider builder reinvented in `LegendPanel.swift:95-108`, `ShapeEditPopover.swift:56-68`, `LightingPanel.swift:10-22`. → one `MaterialSlider`.
- **[High]** `LegendPanel.swift:53-89,161-187` + `ShapeEditPopover.swift:24-40` — domain logic (style synthesis, hard-coded seed colors, default/inherit rules) inside `@ViewBuilder` closures; untestable. → model methods.
- **[Med]** `SelectionPanel.swift:60-72` hard-codes kind colors while `FunctionCard` derives from Core's `kindColorRGB` — two vocabularies that will drift. **[Med]** 71 inline `.font(.system(size:…))` calls; panel background `Color(red:0.11,…)` duplicated. → typography/color tokens.
- **[Med]** `LegendPanel.swift:9-17` `topDirs` derives the dir list in a computed `body` property (untestable). **[Med]** bindings poke `model.legend.categories[cat]?[keyPath:]` directly, bypassing model mutators. **[Med]** `SourceView.swift:66-78` runs a blocking `NSAlert` inside the view; unsaved-guard policy belongs on the model.
- **Positive:** the editor (`CodeEditorView` + `EditorDocument`/`SourceFormatter`/`SyntaxTheme`) cleanly extracts logic and is genuinely tested — the discipline the rest of Shell should follow.

### Tests & testability
- **B3 (fixed):** ParserKit suite ungated; real-repo soundness `XCTSkip`-by-default (Priority 1).
- **[High]** `AppModel` is a seam-less singleton; 13 test files mutate `AppModel.shared` with inconsistent restore; the central load→analyze→persist path has no dedicated test (only indirect via the live singleton); leaks into real `UserDefaults`.
- **[High]** `RenderSnapshotTests.swift` (1186 LOC, 26 tests) has **no golden images** — every assertion is `lightPixels > 0`, and the whole file `XCTSkip`s without a Metal device; valuable deterministic value-assertions (slab counts, OBB picking, glow rubber-band) are needlessly GPU-gated. → split device-free assertions out; commit goldens for real regression.
- **[High]** editor pixel guards (`EditorRenderTests`/`EditorLayerTests`/`EditorGutterCompositeTests`) report green headless (nil bitmap → light count −1 → `XCTSkipIf`); the blank-panel regression suite asserts nothing without a window server. → one `canRenderOffscreen()` probe + a non-skippable structural assertion.
- **[Med]** MCP transports (`StdioTransport`, `MCPServerService.start/selfTest`, the `mcp` bridge) have zero tests; the one socket round-trip (`MCPServerTests.swift:70`) has no timeout (a broken `serve` hangs CI). **[Med]** `AppActions` ~12% covered (pure parsers `colorFromHex`/`shapeFromName` + dispatch branches untested).
- **[Med]** no shared `TestSupport`: `git()` helper, temp-dir rooting, the editor render helper, JSON-RPC helpers all duplicated across ~43 files. **[Med]** `LayoutDeterminismTests.swift:44-50` "reshuffle" is a single fixed permutation on a 20-file fixture — too weak to prove the load-bearing determinism invariant. **[Med]** `RepoWatcherIntegrationTests` is the one genuinely flaky test (real FSEvents, 8s); contrast `ChangeBatcherTests` (fake clock) as the model.

#### Coverage gaps

| Subsystem | State | Key missing test |
|---|---|---|
| ParserKit | partial, **was ungated** (B3 fixed) | default-on real-repo FP soundness; JS/Kotlin/Swift differential oracle |
| App/AppModel | weak/none | dedicated AppModel test; load→analyze→persist path |
| Render + passes | partial | golden-image regression; pixel checks are `light>0` + GPU-gated |
| Scene/BoardScene | well-tested (headless) | segment caps; rotation post-pass in isolation |
| MCP transport | weak/none | `StdioTransport`, `MCPServerService.start`, bridge; socket test timeout |
| MCP/AppActions | weak (~12%) | dispatch branches; `colorFromHex`/`shapeFromName` |
| Analysis pipeline | well-tested | (strong) |
| Core persistence/batcher | well-tested | (strong) |
| Git/GitTimeline, RepoLoader | partial | `GitMeta` actor (0 tests); `resolveRepoRoot`/`gitToplevel` |
| Editor (Shell) | partial | pixel/blank-panel guards skip green headless |

---

## Recommended sequence

1. **Quick wins (hours):** B1 → B3 → B2 → B5/B7 → B6. (B1/B2/B5 close the only crash/UB/security risks.)
2. **Next:** B4 — thread the code mask through `CallGraph`/`ExternalClassifier`.
3. **Structural, by leverage:** T1 (`@Persisted` + DI — unblocks the rest) → T2 (`PlateTransformer`) → T3 (`LexCore`) → T4/T5 as capacity allows.

## Remediation status (this session, branch `feat/scene-graph`)

- **B1 — done.** `_ = signal(SIGPIPE, SIG_IGN)` at the top of `main.swift` (covers GUI + `mcp` bridge).
- **B2 — done.** `GrowBuffer` is now a frame-ring of `maxInFlight` slots; staged via `set(_:)`, uploaded
  lazily per-slot in `buffer(slot:device:)` at draw time (after the semaphore freed the slot). `ScenePass.encode`
  threads `slot`; `EdgePass`/`ContactShadowPass` use it.
- **B3 — done.** `.githooks/pre-push` now also runs `cd native/ParserKit && swift test`. (Follow-up: wire a
  committed corpus so `REPO_CORPUS` soundness runs default-on.)
- **B5 — done.** `capture_scene`'s save path is now confined via `confinedURL` (the `apply_edit` boundary);
  out-of-repo paths are refused with a note, image still returned inline. Tool description updated.
- **B7 — done.** `setThreeD` sets `cam.isOrthographic = !on`; `is3D` persists to `Verbinal3D` and is applied
  on camera (re)attach via a `boardCamera` `didSet`.
- **B4 — done.** `FunctionExtractor.maskedLines(_:path:)` (a language-aware extension of `codeMask`: Python
  `#`/triple-quote docstrings, Swift `"""`, JS/TS C-style; JS/TS defaults unchanged) now feeds `CallGraph`
  and `ExternalClassifier` in both `analyze` and `IncrementalAnalysis`; imports + the retained
  `contentsByFile` stay raw. 3 tests added (267 total green).
- **B6 — partially done.** `tools/call` now type-validates every present argument against the tool's
  `inputSchema` and returns `-32602` on a cross-type mismatch (as lenient as the tools' own coercion — a
  numeric string is a valid number, explicit null == omitted — so correct calls are never rejected); a
  malformed request carrying an `id` but no `method` now gets `-32600` instead of silence. The
  *missing-required* half is deferred — it needs a per-tool `required` schema annotation (several tools
  intentionally default omitted params, so it can't be inferred safely from the descriptions).
- **T3 — done.** The full ParserKit dedup: shared char-predicates (`SyntaxCore.LexChars`), the token+diag
  sink (`SyntaxCore.TokenSink`), the classify cascade (`LexChars.classifyWord`), AND the table-driven scanner
  core `SyntaxCore.LexCore` (a `LanguageProfile` of flags + verbatim per-language scanner closures) onto
  which C/C#/Kotlin/Rust now reduce via `LexCore.run`; the script/markup/config/markdown variants route
  through `LexChars`/`TokenSink`. Behaviour-preserving (the tree-sitter differential oracle + 8000-deep fuzz
  prove identical tokens/diagnostics); 82 ParserKit tests green. The LexCore step was net **+222** (verbatim
  scanner closures + Sendable/doc boilerplate offset the ~117-line driver dedup) — the win is **OCP**
  (a C-family language is now a profile + a few closures) + the scan driver living once, not raw LOC.
- **T1 — done.** A `@Persisted` property wrapper (static-`subscript(_enclosingInstance:)` → fires
  `objectWillChange`, same UserDefaults keys, same rebuild trigger) collapses the ~20 setters; collaborators
  (UserDefaults/clock/MCP/Watcher/ProjectStore) injected through `init`, deleting all 3 `isRunningTests`
  control-flow branches. Adversarially verified: reactivity preserved, keys byte-identical, seams real. +6 tests.
- **T4 — done.** `ScenePicker` extracted (pure, GPU-free, unit-tested); the shadow map gated separately from
  SSAO/reflection (skips only a pure orbit in fixed-light modes — `.headlight` still re-renders, so the old
  "shadow re-renders on every camera move" T4c finding above is **resolved**); shared `ShaderHelpers` MSL
  (one PCF core + fog/noise/fill) + a shared `billboardCorner`. RenderSnapshot pixel signatures
  byte-identical; +6 tests. Renderer 767→720 LOC.
- **T2 — done.** One `PlateTransformer` (`PlateFootprint` owns the single `margin`/`contains`; `PlateRide`
  the mappers) — all three rubber-band paths (build rotation, instance preview, overlay preview) route
  through it; the `BoardScene` golden fingerprint is unchanged (the invariant is now structural).
- **T5 — done.** Shared `CalloutCard` + `MaterialSlider` + theme tokens (3 card copies + 3 slider builders
  collapsed; legend logic lifted onto the model), one `GitRunning`/`GitParse` seam (`/usr/bin/git` kept;
  parsing now unit-testable), and a `TestSupport` target factoring the duplicated test helpers. +14 tests.
- **Review cleanup — done.** A final 3-lens adversarial review (+ combined test run) found **no behaviour
  bugs**; the flagged dead code (`PlateRide.instanceModel`, `Persisted` key/default fields, `Font.cadFootnote`,
  `canRenderOffscreen`, an unused import) was pruned and the `GitMeta` seam + `lastRepoKey` store consistency
  completed.

- **Follow-ups — done.** The three deferred items also landed: **B6 missing-required** MCP enforcement
  (40 tools annotated; required = a param with no meaningful `??` default; missing → `-32602`; adversarially
  verified no defaulted param was over-restricted); the **FP-free soundness bar runs default-on** against a
  committed 11-language original-snippet corpus (`REPO_CORPUS` kept as the big-external override); and a
  **device-free `ShadowGateTests`** (the gate decision extracted to a pure `shouldRenderShadow`).

- **Deep god-function splits — done.** `renderFrame` 109→42 lines (5 per-pass encoders, command-stream
  byte-identical); `BoardScene.build` 18 args→a `BoardBuildRequest` + ordered steps (golden 44.066 unchanged);
  **AppModel 1377→1145** via `BoardLayout`/`WatchController`/`HistoryController` + a returns-a-value `Analyzer`
  (the `loadGen` gate + the `@MainActor` commit stay on AppModel — public surface byte-identical).
- **Un-deferred — done.** Both items I'd set aside: the `Analyzer` extraction (above) and the
  `AppActions(model:)` injectable instance seam (~87 tool closures rethreaded via `VerbinalTools.all(model:)`).
- **Second tier — done.** The Med/Low per-subsystem findings: Analysis FP-hardening (multi-line extractor +
  adversarial fixtures, shared lexicon, `CallGraph` confidence gate, named `ConstructClassifier` thresholds);
  MCP robustness (serve error-logging, accept/read-loop fixes, single-sourced `sun_path`, `confinedURL` +
  timeout tests); Render dedup/robustness (post-FX compiled once + `fullscreenPipeline`, `ImageExport` guard,
  one `RenderPassError`, seedable `PeopleSystem` RNG, dead-texture deletion, `RenderTuning`); Scene
  rotated-plate OBB true-center fix + `ShapeClass` OCP + `BoardViewport` graceful-degrade; Shell/App tail
  (`NodeKind` presentation tokens, theme tokens, `SourceView` decision→model, a `Memoized` helper); and test
  hardening (non-hollow editor guards, device-free RenderSnapshot value-assertions, fresh-model + seeded-RNG
  demos).

**Final state (supersedes the Priority/per-subsystem findings above — ALL High→Low resolved):** **69 commits**
on `feat/scene-graph` (B1–B7, B4/B6, T1–T5, cleanup, the 3 follow-ups, the deep god-function splits, the
un-deferred items, and the full second tier), unpushed. Combined suite: **native 347 / 0 failures (+83 net new
tests, 264→347), ParserKit 82 / 0 (soundness default-on — no skip)**, build clean (0 warnings). **AppModel
1377→1145.** Nothing outstanding from this review — only deliberate-by-design choices remain (the analysis
STATE stays on AppModel by necessity; a couple of cosmetic efficiency nits).

## Performance pass (follow-on scope, branch `feat/scene-graph`)

Measurement-first. There were **no perf tests**; the §6 budgets ("CI-gated") were aspirational. Built a
synthetic-scale harness (`PerfSupport` corpus generator + env-gated `PerfBenchmarkTests`), captured a real
release baseline over a 5000-file / 40k-function corpus, optimised the measured hot path, and turned the
benchmarks into an enforced gate.

**Baseline (PERF=1, `-c release`, 5000 files, 10-core M-series):** analyze **12,535ms** — `callGraph.edges`
8,600ms (69%), `externalClassify` 2,774ms (22%), `extract` 1,160ms, `buildIndex` 1.6ms. This is the
large-repo load freeze.

**Optimisations (each before/after-measured + behaviour-verified output-identical):**
- **`CallGraph.edges` tokenize-once** (`cff0c8d`) — replaced the per-body scan over 426 `\bNAME\s*\(`
  `NSRegularExpression` matchers with a single Unicode-scalar walk collecting maximal identifier runs
  followed by `(`, intersected with the symbol index. **8,600ms → ~110ms (≈13×).** Output-identical proven
  against a live per-name-regex reference on adversarial fixtures + 26,720 fuzz cases (0 mismatches); set
  equality locked by `testTokenizeOnceEdgesMatchPerNameRegexReference`/`…OverLink…`.
- **`ExternalClassifier` byte prefilter + confirm** (`f007248` then corrected by `cffcf9e`) — the first cut
  was a pure UTF-8 byte search; an adversarial verify caught that it is *not* `String.contains`-identical
  when a combining mark fuses onto a token's last char (`"Socket\u{0301}"`). Fixed by using the byte scan as
  a fast prefilter and confirming each hit with `String.contains` (which only runs on rare positives), so the
  output is exact on **all** inputs. **2,774ms → ~23ms (≈32×).** Locked by
  `testClassifyMatchesStringContainsOnCombiningMarkBoundary`.
- **Parallelize the analyze per-file loops** (`c50b683`) — `ParallelMerge.map` (a deterministic,
  in-input-order `DispatchQueue.concurrentPerform`) over the extract / mask / edges / effects loops. Supersede
  semantics preserved (the `gen==loadGen` @MainActor gate still drops stale results; cancellation granularity
  coarsens from per-file to per-region, by design). Determinism asserted in `CodeGraphTests`.

**Result: analyze 12,535ms → ~353ms (≈35×), all output-identical.** New breakdown: `extract` 218ms (62%,
untouched — now the dominant cost), `edges` 110ms (31%), `externalClassify` 23ms (7%). The O(files×matchers)
freeze is eliminated; further `extract` (parser) micro-opts are deferred as speculative — they trade
parser-correctness risk for diminishing returns now that every §6 budget is green with headroom.

**§6 budgets are now ENFORCED** (`7963000`) — `PerfBenchmarkTests` asserts them and the pre-push hook runs
`PERF=1 swift test -c release --filter PerfBenchmarkTests` ("Red budget = blocked merge"; `PERF_SKIP=1`
bypasses). Draw calls asserted **≤30 exactly** (machine-independent; measured 8); analyze / frame-time /
memory gated against generous env-overridable ceilings (measured: analyze 353ms vs 4000ms; mean frame
**10.5ms** — within the real §6 16ms orbit target — vs the 50ms CI-robust gate; memory delta 33MB vs 500MB).

**Perf-pass final state:** 4 commits (`cff0c8d`, `f007248`, `c50b683`, `cffcf9e`) + the gate (`7963000`) +
the harness (`14bb1a6`), all unpushed on `feat/scene-graph`. Full suite green (358 native, +3 parity/edge
tests). UNPUSHED — user's call to push.
