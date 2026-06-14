# 05 · Status & Forward Plan

> Status: **Review v1 · 2026-06-13** · post-implementation engineering review of the native macOS app, verified by a 27-agent review workflow (map → fan-out review → adversarial verify → fidelity/roadmap analysis → synthesis). Measures the build against [`../arc-dec/`](../arc-dec/) (vision/grammar) and the [native plan](README.md) (N0–N7). Supersedes the roadmap status in [`03-roadmap-solo.md`](03-roadmap-solo.md).

---

## 1. Progress

The native track has a **working, visually impressive N2.5/N3-hybrid**: a SwiftPM executable that loads a local git repo (no API/tokens), lays it out as a squarified treemap on a gridded CAD baseplate, and renders **every function as an extruded 3D glyph** whose silhouette + hue encode its kind. The render loop, camera, pick-to-select, hover cards, and source/tree inspector are functional, and the cleanest invariant — `Core/` purity (no Metal/SwiftUI imports; scene reads typed buffers) — is held. The build **pulled post-wedge 3D function shapes forward** while **skipping the roadmap's load-bearing gates** (drift/determinism tests, boring mode, GPU-ID picking, glossary externalization) and the CAD-look / time-travel / PR / underground tracks.

- **N0 (done):** SwiftPM executable, `BoardViewport`→`MTKView`, `MetalContext`, triple-buffered uniform loop, ortho-default camera (`P` toggles), orbit/pan/zoom.
- **N1 (done):** `RepoLoader` shells `git ls-files` (working tree), per-file LOC+bytes; `GitMeta` actor for last-commit.
- **N2 (partial):** squarified treemap, instanced prisms (height=LOC), silkscreen region outlines, `fwidth`-AA baseplate.
- **N3 (partial):** projected hover cards, click→select→source, heuristic 7-kind extraction (+async/exported) across Swift/JS/TS/Py.
- **Inspector:** file tree with two-way selection sync, read-only `NSTextView` Code tab, persisted last-repo, Open Folder/⌘O, empty state.

## 2. Code review — confirmed findings

All adversarially verified against source; severities are the corrected post-verification values. **No critical, no high** runtime defects — the two highest-impact items are a missing-test gap and a scope/coverage gap, not bugs. Functional defects are cosmetic/single-frame or documented heuristic limits.

| Sev | File:lines | Issue | Fix |
|---|---|---|---|
| **med** | `Package.swift` | **No test target / `Tests/`** — the mandated drift=0/determinism gate ("written first") and golden-file kind tests don't exist. `Core` is already pure/headless → cheap to close. | Add `.testTarget`; first test: fixed+shuffled `[FileEntry]` → `TreemapLayout.compute` → identical cells/regions. |
| **med** | `Render/Geometry/Shapes.swift` | **3D glyphs exceed documented v1 scope** (doc said 2D card icons) **and** hand-derived normals/winding have **zero geometry tests** the doc mandates. | Bless 3D glyphs in `02-metal-renderer.md §3`, then add vertex/winding/normal tests once the test target exists. |
| **med** | `Render/Renderer.swift:51-67` | **Instance buffers fully reallocated every `sceneVersion` bump** — no path to the ≤8ms in-place scrub-patch budget needed for N5. | Preallocate persistent buffers sized to history-union; scrub patches changed fields; ring ×3. |
| **med** | `Render/Renderer.swift:71-107` | **CPU ray-pick over all AABBs on every `mouseMoved`, un-throttled** — violates "never CPU raycast / ≤1 per frame." | Coalesce to ≤1 pick/frame; longer term, `R32Uint` ID pass + texel readback (O(1) hover). |
| **med** | `App/ContentView.swift:20-48` | **Hover card rebuilt on every pixel of movement**; a fast sweep can fire N git subprocesses; first-hover commit line can approach the ≤50ms budget. | Publish hover state only on target-identity change; move position once/frame; debounce `GitMeta`. |
| **med** | `Shell/BoardViewport.swift:17-63` | **`fatalError` for recoverable Metal-init failures** in a SwiftUI view body, despite `MetalError`/`PassError` being throwing. | Return a fallback `NSView`/error state; keep the `init(coder:)` fatalError. |
| low | `Render/Renderer.swift:115-122` | `writeColor` mutates single-buffered instance memory the GPU may still read → one-frame color tear; self-corrects. | Stash `(shape,local,color)` deltas, flush after `semaphore.wait()`. *(Subsumed by M2.)* |
| low | `Analysis/FunctionExtractor.swift` | Brace scanner ignores `/* */` + multi-line strings → wrong `endLine` → wrong glyph height / card line range. Documented Layer-0 limit. | Carry block-comment/multiline-string state; **tree-sitter (M5) fixes properly**. |
| low | `App/AppModel.swift:53-70` | Extraction is one monolithic detached pass — no incrementality/cancel/cache. Bounded by `maxFiles=6000` + non-source early-out. | Parse viewport/hover first, batch-publish; honor `Task.isCancelled`; content-hash cache. |
| low | `Core/FunctionGlyph.swift` etc. | **Glossary numbers hardcoded in Swift** — contradicts decision #14 ("share the spec, not the code"); no `glossary/*.json`. | Centralize all look-defining constants into one `Core/glossary` source now; back with JSON before web. |
| low | `Scene/BoardScene.swift:54` | Dir region outlines silently capped to `depth ≤ 1` (magic constant). | Name+comment, or scale outline by depth. |
| low | `Scene/BoardScene.swift:50`, `Git/RepoLoader.swift:51` | Unconditional `[verbinal]` stderr writes in shipping paths. | Gate behind `#if DEBUG`/env or remove. |
| low | `Scene/DemoScene.swift` | **Dead code** (zero callers). | Delete. |
| low | `Core/Treemap.swift` | `squarify()` O(n²) worst-case per node; build-time one-shot, bounded. | Optional: running sum/min/max → O(n). |
| low | `Scene/BoardScene.swift` | Scene/ constructs `GPUInstance` (a Render/ type) — layering leak, not compiler-enforced (single module). | Long term: split Core/Scene/Render into SwiftPM targets so purity is a compiler wall. |

## 3. Docs & vision fidelity

Scored against the spec **including its own v1 scoping**. The build **exceeds** the v1 floor by rendering 3D function shapes (spec wanted cards-only) — which makes the shape/material/modifier gaps *live*, not future.

| Area | Status | Note |
|---|---|---|
| 6-silhouette ceiling / colors (shape+hue, ≤8) | **done** | Exactly 6 `ShapeClass`; `glyphStyle` 1:1 with glossary. |
| pure vs impure | partial | Both `.prism`, hue-only; spec wants pure as **clear-glass** sealed prism. |
| event / factory / entry | done | capped-prism / frustum / capsule match. |
| generator / component | partial | cylinder not ribbed; panel has no beveled frame/preview. |
| Okabe-Ito tokens externalized | **missing** | Hardcoded literals; no `glossary/colors.json`. |
| Modifiers (async ring, ports, deprecated, god-fn beacon) | **missing** | `isAsync`/`isExported` extracted but text-pill only; no badge geometry. |
| Three strata / section-clip / per-instance `fade` | **missing** | `GPUInstance` has no `flags`/`fade` — contradicts "reserve bits day one." |
| Connectors / edges + confidence styling (solid/dashed/energized) | **missing** | No edges at all; acceptance #5 fails. |
| Ortho default + gridded baseplate | done | Strong match. |
| **Sobel edge-line post (depth+normal MRT)** | **missing** | The pass that "carries most of the CAD identity." |
| Matte PBR graphite / glass pure | partial / missing | Single Lambert+ambient, always saturated; no fresnel/transmission. |
| Persistent on-board labels (region always-on, file top-N DOI) | **missing** | Names only in tree/cards; hover-card pattern proves the approach. |
| Fog-of-war / draft state | **missing** | Needs `flags`/`fade`. |
| Boring mode (grep test, `B`) for **functions** | **failing** | Tree mirrors files only → no boring row for the primary visual unit. |

**Invariant scorecard:** #1 *map must not move* — **violated** (layout recomputed live, no history-union, no drift gate). #2 *every fact queryable* — **violated** (no boring mode for functions). #3 *`Core/` purity / typed buffers* — **held**.

**Top gaps (impact-per-effort):** (1) externalize glossary JSON; (2) reserve `flags`+`fade` in `GPUInstance` now; (3) function-level boring rows + `B`; (4) Sobel edge-line post; (5) persistent projected labels; (6) glass-pure + async-ring (with M3).

## 4. Forward plan

Logic: **lock the invariants the build actively violates before they ossify** (frozen layout + the instance struct everything indexes into), then **harvest the CAD look** (highest visual ROI), then resume the deferred spine. Honors functions-as-unit (kept), the deferred tree-sitter swap (M5, behind the existing seam), and the deferred GPU force-layout (structurally avoided by frozen layout — never scheduled).

**M1 — Freeze the layout + write the drift gate** *(closes Invariant 1)*
Compute the treemap once over the history-union (working tree ∪ `git log --name-only`, bounded window) and freeze it — region order = max historical child count, files → append-only frontier lots. Add the first `Tests/` target with a drift=0/determinism fixture (same input ⇒ byte-identical positions; new file accretes without moving existing lots). Minimal CI `swift test`. *Advances acceptance #1/#2; doc-06 precondition; closes N2's "test first" gate.*

**M2 — Migrate `GPUInstance` to `{model, color, id, flags, fade}` + GPU-ID picking** *(reserves day-one bits)*
Extend the struct + byte-matched MSL mirror; add `R32Uint` ID target + cursor-texel readback ≤1/frame; retire CPU ray-pick for hover/click; drive selection via the `flags` bit (subsumes the `writeColor` race). *Advances acceptance #3/#8; pre-wires fog/draft; roadmap N3 picking.*

**M3 — CAD look pass** *(the visual proof point)*
MRT depth + view-space normal; **Sobel edge-line post** (priority); matte PBR monochrome-graphite base, color = semantic only; back-face culling on; **clear-glass pure functions** (fresnel+tint, LOD opaque); optional SSAO; render-snapshot baselines. *Advances acceptance #4; roadmap N4; doc-07 §2.*

**M4 — Boring mode (`B`) + glossary externalization** *(closes Invariant 2 + acceptance #10)*
`NSOutlineView`/Table mirror of the **scene** — keyboard-complete, screen-reader-covered row per region/file/**function** with every encoded fact; toggle `B`; DoD = every new visual fact gets a boring row. Extract load-bearing constants (height-per-LOC, padding, hues, slab heights, baseplate periods) into `glossary/glyphs.json`+`colors.json`. *Advances acceptance #7/#10; unblocks the spec-sharing bridge.*

**M5 — precision upgrade behind the existing `extract(path:content:)` seam** — *REVISED & largely done; see [`06-pure-swift-parsers.md`](06-pure-swift-parsers.md).*
Reversed the "tree-sitter in the app" plan: the product is **pure Swift**, tree-sitter is the **test-only oracle** (JSON via SPM; Python/JavaScript/Java vendored). **Done:** the editable editor + highlighting pipeline; Swift function extraction + highlighting + live diagnostics via **SwiftSyntax** (brace-desync fixed); a complete JSON parser (diagnostics); pure-Swift highlighting for **JS/TS/Python/Java** with a false-positive-free diagnostic subset (delimiter-balance, unterminated strings/templates/comments, Python missing-`:`); **Markdown** highlighting. Validated by per-language conformance suites and a differential **soundness harness** — **zero false positives across ~12,800 real files** (django/black/flask/requests, jquery/express/lodash/moment/d3/ramda/Chart.js/axios, gson/retrofit/junit5/mockito/guava). **Remaining (the long road):** full per-language CST parsers for deeper *structural* diagnostics (JSX, f-string/template interpolation, brace-accurate recovery) — the current backends are tokenizers + safe checks, not full grammars.

**M6 — Time-travel engine (N5): keyframes + deltas + scrubber**
`HistoryWalker` over bounded window via `git log --numstat` (no API); `Delta` keyframes K=25 + deltas; `TimeScrubber`; ~150ms tweens; deleted → ghost footprints; per-commit card; play/pause. Tests: scrub step ≤8ms, drift=0 across the window (extends M1); needs M2's preallocated/ringed buffers. *Advances N5; serves doc-06; unblocks S5 Morning Briefing.*

*N6 PR-view and N7 import-traces follow — N7 confidence styling depends on M5's tree-sitter/LSP distinction; N6 blast-radius depends on N7's import graph. GPU force-directed layout stays deferred indefinitely.*

## 5. Immediate next actions

1. **Stand up the test target + first determinism test (start of M1).** `.testTarget` + `native/Tests/` + the `TreemapLayout.compute` determinism test. Cheapest high-leverage move — the gate the whole plan hangs on; unblocks every later perf/golden assertion. Add minimal CI `swift test`.
2. **Migrate `GPUInstance` to `{model, color, id, flags, fade}` now (start of M2).** It's `model + color` only today; every later milestone (selection, glow, draft/ghost, fog, scrub) indexes this struct — doing it before more shapes/passes accrete is a one-file change vs a pipeline-wide rewrite. Also retires the `writeColor` race.
3. **Extract the glossary constants to one source of truth.** Pull hues, `funcHeight` 0.02/0.2/5.0, gaps/padding, baseplate/outline colors into `Core/glossary/`, backed by `glyphs.json`+`colors.json`. Mechanical; satisfies acceptance #10; stops new literals leaking.
4. **Quick cleanups while in the files:** delete dead `Scene/DemoScene.swift`; gate the two `[verbinal]` stderr writes behind `#if DEBUG`; name+comment the `depth <= 1` constant.
5. **Coalesce hover before it bites at scale.** Publish hover state only on target-identity change; update `.position` ≤1/frame — headroom now, on-ramp to the M2 GPU-ID pass.
