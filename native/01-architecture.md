# 01 · Native macOS Architecture (Swift + Metal)

> Maps the web architecture in [`../arc-dec/plan-repo-pr-viewer/01-architecture.md`](../arc-dec/plan-repo-pr-viewer/01-architecture.md) onto a pure-Apple stack. Same load-bearing decisions, native execution.

---

## 1. Process & layer model

One native process. **SwiftUI/AppKit** owns all 2D chrome; a single **`MTKView`** owns the 3D board; a **pure-Swift `Core`** holds the data model and layout; background work runs on **Swift Concurrency / GCD** (no web workers, no WASM).

```
App (SwiftUI lifecycle, menus, commands, windows)
 └─ Shell (SwiftUI views: sidebars, ScreenCards, scrubber, PR panel, boring mode, legend)
     └─ Viewport: NSViewRepresentable → MTKView  ──────────────┐ draws
        Scene store (Observable for UI hints; MTLBuffers for hot data)
        Renderer (Metal)  ◄── reads buffers only ──────────────┘
 Core (pure Swift)  ◄── Analysis, Git, Persistence feed it
```

Two disciplines carried verbatim from the web plan and equally load-bearing here:

1. **The scene reads only buffers.** Per-shape data lives in contiguous Swift arrays / `MTLBuffer`s, never in SwiftUI `@State`. SwiftUI renders chrome; it never owns 10k shapes. (Web rule: "React renders UI chrome, never per-shape elements.")
2. **`Core/` imports neither Metal nor SwiftUI.** Layout, model, delta engine, and glossary mapping are plain Swift, fully unit-testable headless. (Web rule: "`core/` = pure TS, no DOM/three imports.")

## 2. Web → native mapping (the substitution table)

Every web-stack choice and its native equivalent. Where native is *better*, it's marked ✅.

| Concern | Web (arc-dec spec) | Native macOS | Notes |
|---|---|---|---|
| App shell | React 19 | **SwiftUI** (`App`/`WindowGroup`) + AppKit where needed | Native menus, dialogs, commands, a11y for free ✅ |
| 3D renderer | three.js WebGPURenderer / WebGL2 | **Metal** (`MTLDevice`, `MTLRenderPipelineState`) via `MTKView` | Direct, no fallback matrix to maintain ✅ |
| Instanced shapes | `InstancedMesh`/`BatchedMesh` per class | `drawIndexedPrimitives(…, instanceCount:)` + per-instance `MTLBuffer`, `[[instance_id]]` | One pipeline per glyph class (~10) |
| Shaders | TSL (cross-compiles WGSL+GLSL) | **MSL** (`.metal`) | Write once for Metal; no cross-compile needed ✅ |
| Primitive geometry | three.js Box/Cylinder/Cone/Capsule/Torus/Extrude | **ModelIO `MDLMesh`** → `MTKMesh` for box/cylinder/cone/ellipsoid; hand-written capsule/torus/rounded-prism/extrude | See [`02 §Geometry`](02-metal-renderer.md) |
| Glass (pure fns) | `MeshPhysicalMaterial` transmission | MSL fresnel+tint; LOD to opaque at distance | Real transmission expensive — approximate |
| CAD look | SSAO + edge-line overlay | Depth/normal G-buffer → Sobel edge pass (+ optional SSAO) | Edge pass carries most of the look |
| Section views | three.js clipping planes | `[[clip_distance]]` in vertex shader / fragment `discard` | Hardware clip planes |
| Fat-line traces | `Line2`/`LineSegments2` | Instanced quad-expanded segments in MSL | Width/dash/energize as per-instance attrs |
| Orthogonal routing | **libavoid-js** (WASM port) | **link real C++ libavoid** via ObjC++ bridge, or Swift grid-A* | Native links the *original* C++ ✅ |
| Labels | troika-three-text (SDF atlas) | **SwiftUI overlays at projected coords** (top-N≈150) | Crisp native text + a11y, no SDF needed ✅ (see [02](02-metal-renderer.md)) |
| Picking | GPU color-ID FBO | Render IDs to `R32Uint` `MTLTexture`, read texel under cursor | Standard; throttle to frame |
| Camera | custom ortho + controls | `simd_float4x4` matrices; SwiftUI/NSEvent gestures | Ortho default, perspective toggle |
| Background work | Web Workers + comlink + COOP/COEP | **Swift Concurrency** (`Task`, actors) / GCD | No SharedArrayBuffer dance ✅ |
| Syntax/struct | web-tree-sitter (WASM) | ~~swift-tree-sitter in the app~~ → **pure-Swift parsers** (SwiftSyntax + a pure-Swift engine); tree-sitter is **test-only** (oracle). See [`06-pure-swift-parsers.md`](06-pure-swift-parsers.md). | Pure-Swift product ✅ |
| Import edges | es-module-lexer / oxc-resolver (WASM) | tree-sitter import queries; later **oxc** via FFI or `oxc_resolver` crate over a C ABI | Start with tree-sitter queries |
| Precise calls | (web can't run LSP) | **spawn real LSP servers** (tsserver, rust-analyzer) | Native superpower; later track ✅ |
| Repo data | Octokit (GitHub API, tokens, rate limits) | **libgit2 / `git`** on the local `.git` | Offline, instant, no tokens ✅; GitHub adapter later |
| Cache | IndexedDB | **SQLite** (GRDB) / files in Application Support | Content-hash keyed, same scheme |
| State store | zustand (typed arrays) | `@Observable` for UI + `MTLBuffer`s for hot data | Same "hot data out of the UI framework" rule |
| Tests | Vitest / Playwright + screenshot | **XCTest** + golden-file + Metal snapshot tests | Snapshot the offscreen render target |
| Distribution | static host + serverless proxy | **Developer ID + notarization, no sandbox**; Sparkle later | No sandbox so it can read repos / spawn LSP |

**Headline:** the only genuinely-from-scratch column is **Render (Metal)**. Analysis, Git, history, cache, and threading are all *easier* native than web.

## 3. The two load-bearing decisions, in Swift

These are unchanged from the web plan — they're algorithmic, and they live in `Core/`.

### Decision 1 — Layout computed once over history-union, then frozen
- Input set = union of every file path that exists at any commit in the loaded window (+ HEAD).
- Directory tree → nested **regions** via an ordered, stability-first treemap (strip/ordered; aspect-ratio sacrificed for order). Region sizes from the *max* historical child count so regions never need to grow mid-scrub.
- Files → **lots within a region**, assigned in first-appearance order (append-only). Absent at scrub time T ⇒ renders nothing (pre-appearance) or **ghost footprint** (deleted). Renames reuse the lot when git rename-detection matches, else new lot + tombstone.
- **Determinism rule:** same repo + window ⇒ identical positions (seedless, sorted inputs). Shareable URLs/state depend on it.
- **Drift metric (CI gate):** for sampled commit pairs, assert `Σ|Δposition| = 0` for surviving files. This is an `XCTest` over `Core/layout`, written *before* any rendering exists (mirrors the web TL's "first two weeks" rule).

This is a pure-Swift, CPU, ~O(files) computation. It is the single most important component and the first thing built ([N0–N2](03-roadmap-solo.md)).

### Decision 2 — History as keyframes + deltas
- **Bounded window** (default 300 commits or 18 months, smaller) — honest constraint surfaced in UI.
- Native fetch is trivial: `git log --numstat` (via `Process`) or libgit2 walk gives per-commit `{path, +adds, -dels, status}` for the whole window **with no API budget**. (The web plan spends real effort on GitHub API cost; native deletes that problem.)
- Build **keyframes** (full per-file LOC vector, run-length compressed) every `K=25` commits + forward deltas. Scrub = nearest keyframe + replay ≤ K deltas (< 1 ms).
- Animate height/visibility over ~150 ms on scrub steps; play mode = fixed commits/sec with a per-commit summary card.

## 4. Module structure & ownership

```
Sources/
  App/         VerbinalApp.swift, Commands (menu), Window scenes
  Shell/       RepoPicker, BoardViewport(NSViewRepresentable→MTKView),
               ScreenCardOverlay, TimeScrubber, PRPanel, BoringModeList, Legend
  Scene/       SceneStore (instance buffers, glyph-class registry, LOD, label anchors),
               projection helpers (3D anchor → view-space for overlays)
  Render/      MetalContext (device/queue), FrameGraph, InstancedPass, PickingPass,
               PostPass (edges/SSAO), Camera, Geometry/, Shaders/*.metal
  Core/        layout/ (Treemap, LotTable, DriftCheck), model/ (RepoModel, Commit,
               Delta, PRDiff, FileMeta, FunctionRow), glossary/ (GlyphSpec, ColorTokens)
  Analysis/    TreeSitterService, FunctionKindDetector, ImportLexer
  Git/         GitRepo (libgit2), HistoryWalker, DiffService, (GitHubAdapter later)
  Persistence/ Cache (GRDB), ContentHash
Tests/         LayoutDeterminismTests, DriftMetricTests, DeltaEngineTests,
               AnalysisGoldenFileTests, RenderSnapshotTests
```

**Ownership rule:** anything touching `MTLDevice` lives in `Render/` or `Scene/`. Anything touching `NSView`/`View` lives in `Shell/`/`App/`. `Core/`, `Analysis/`, `Git/`, `Persistence/` are headless and could run in a CLI (useful for the future batch indexer).

## 5. Dependencies (lean, solo-friendly)

| Need | Library | License | Why |
|---|---|---|---|
| View + mesh loading | **MetalKit** (`MTKView`, `MTKMesh`) | Apple | The view + loop + ModelIO bridge |
| Primitive meshes | **ModelIO** (`MDLMesh`) | Apple | Generates box/cylinder/cone/ellipsoid; rest hand-rolled |
| Math | **`simd`** | Apple | `simd_float4x4`, vectors — built in |
| Syntax/structure | **SwiftSyntax** (app) + a pure-Swift engine; swift-tree-sitter is **test-only** | Apache/MIT | Function kinds via SwiftSyntax; tree-sitter as the conformance oracle (doc 06) |
| Git | **libgit2** (via SwiftGit2) and/or `git` CLI through `Process` | libgit2: GPL-with-linking-exception | Tree/blob/history/diff; local-first |
| Cache | **GRDB.swift** | MIT | SQLite, content-hash keyed |
| Updates (later) | **Sparkle 2** | MIT | Notarized auto-update |
| Routing (later) | **libavoid** (adaptagrams) via C++ bridge | LGPL | Orthogonal connector routing |

No heavy app framework (no TCA) — a plain `@Observable` app model is enough for a solo viz app. Start with `Process`-to-`git` for history (dead simple, robust) and add libgit2 for content reads when needed.

## 6. Performance budgets (CI-gated, ported from web)

| Budget | Target | Metal note |
|---|---|---|
| Draw calls (10k-file scene) | ≤ 30 | one pipeline per glyph class + traces + labels + post |
| Frame time, orbit | ≤ 16 ms on Apple-silicon Air | trivially met for static box instancing |
| Hover → card | ≤ 50 ms | ID-texture readback ≤ 1 frame + card from cache |
| Scrub step | ≤ 8 ms buffer patch, no GC spikes | patch the instance `MTLBuffer` in place; **triple-buffer** with a `DispatchSemaphore(value: 3)` |
| Memory | ≤ 500 MB for 10k files + 300 commits | instance structs are tiny; RLE keyframes |
| Labels | regions always; files top-N = 150 by DOI | SwiftUI overlays, recycled |

Enforce with an XCTest performance job (`measure {}` + a scripted offscreen render over the synthetic 10k-file fixture). Red budget = blocked merge, exactly like a failing test.

## 7. Platform, distribution, accessibility

- **Target:** macOS 14+ (develop on the latest); Apple-silicon first, Intel best-effort.
- **Distribution:** Developer ID signing + notarization, **no App Sandbox** (so the app can read arbitrary local repos and later spawn LSP servers / watch the FS — App Store sandboxing would forbid this, mirroring doc 04's "no sandbox" finding for dev tools). Sparkle 2 for updates once shipping.
- **Accessibility:** the SwiftUI chrome + **boring mode** (`NSOutlineView`/`Table`) give a real screen-reader floor *for free* — a concrete win over the GPUI path, which has none. The 3D board is the visualization; boring mode is its accessible twin (the "grep test" escape hatch from doc 06).

## 8. What this architecture deliberately defers

- **GPU force-directed layout** (the dependency galaxy / 500k-node mode) — the one genuinely-hard native piece. Not needed for the frozen-treemap board. Options and the revisit-wgpu note are in [`02 §Deferred`](02-metal-renderer.md).
- **The code editor** — Drydock is read-only; a source *view* is a simple highlighted `Text`/`TextEditor`. The shaky native text-editing stack (TextKit 2) only matters if/when the full editor vision returns. Deferred.
- **HTTP arcs / two-board sky** — needs a second (backend) board; out of the repo-viewer wedge.
