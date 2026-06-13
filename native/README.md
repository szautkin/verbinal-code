# Verbinal Code — Native macOS track

> Status: **Plan v1 · 2026-06-13** · Architecture: **pure Swift + Metal** · Capacity: **solo (you + Claude)**
> The *what* lives in [`../arc-dec/`](../arc-dec/) (the product spec — read it first). This folder plans the *how* for a native macOS build. The web build will be a separate sibling (`../web/`, later) that renders the **same spec** in three.js.

---

## What this is

A native macOS app that renders a **git repository as a living CAD board** — the first product (codename **Drydock**, see [`../arc-dec/plan-repo-pr-viewer/`](../arc-dec/plan-repo-pr-viewer/)): directories become silkscreen board regions, files become instanced graphite prisms (height = LOC), with a stable append-only layout, hover ScreenCards, commit time-travel, and a diff/PR view — all in the engineering/CAD visual grammar from [`../arc-dec/07-vision-visual-grammar-strata.md`](../arc-dec/07-vision-visual-grammar-strata.md) and the [glossaries](../arc-dec/visual-spec-react-express/).

We lead **visual-first**: the money shot (a real repo, orbiting at 60 fps as a CAD assembly) is the first real milestone, and everything else hangs off it.

## Locked decisions (this track)

| # | Decision | Consequence |
|---|----------|-------------|
| N1 | **Pure Swift + Metal** — no Rust, no webview, no wrapper | Visualizer is built from scratch on Metal. Zero *code* shared with web; the **spec** is shared instead (see [04](04-risks-and-spec-sharing.md)). |
| N2 | **Native-first, visual-first** | The Metal board is the first deliverable; web (`../web/`) comes after the native wedge proves out. |
| N3 | **Repo-based data, local-git first** | Read the actual `.git` via libgit2/`git` — instant, offline, no API tokens or rate limits. GitHub remote is a later adapter. This is native's first superpower. |
| N4 | **Solo build (you + Claude)** | No team roles, no "key graphics hire." Lean on Apple frameworks + a few MIT crates; ship thin demoable slices; tests + perf budgets are the only gates. |

## The reframe that de-risks pure Metal

Doc [`04`](../arc-dec/04-research-visualizer-and-native-vs-browser.md) warned that the visualizer "has no native home" (SceneKit deprecated, no three.js equivalent, the *GraphPU* 4-person-team problem). **That warning is about the 500k-node force-directed dependency galaxy — a later mode, not the first product.** Drydock's layout is a **deterministic CPU treemap, computed once over the union of all historical files and frozen** ([`../arc-dec/plan-repo-pr-viewer/01-architecture.md`](../arc-dec/plan-repo-pr-viewer/01-architecture.md), Decision 1). So the Metal task for v1 is:

> **instance ~10k boxes over a static layout + GPU picking + a "drafted CAD" post-process.**

No GPU force simulation. No Barnes-Hut. That is a tractable solo project on Metal. The genuinely-hard native piece (GPU graph layout) is **deferred** and flagged as the one place to reconsider a Rust/wgpu module — see [`02-metal-renderer.md` §Deferred](02-metal-renderer.md).

## Architecture at a glance

```
┌──────────────────────────── macOS app (one process) ────────────────────────────┐
│  SHELL — SwiftUI / AppKit                                                         │
│  menus · sidebars · ScreenCards (overlays) · time scrubber · PR panel ·          │
│  boring-mode list (NSOutlineView/Table) · legend/onboarding · accessibility      │
│  ┌────────────────────────────── viewport ──────────────────────────────────┐   │
│  │  MTKView  ←  the only non-SwiftUI surface (the 3D CAD board)              │   │
│  └──────────────────────────────────▲───────────────────────────────────────┘   │
├─────────────────────────────────────┼────────────────────────────────────────────┤
│  SCENE (no SwiftUI)        Metal instance buffers · glyph classes · LOD · labels  │
│  RENDER (Metal)            pipelines · instancing · picking · SSAO+edge post ·     │
│                            clip-plane sections · fat-line traces · camera          │
├────────────────────────────────────────────────────────────────────────────────┤
│  CORE  (pure Swift, no Metal/SwiftUI imports — unit-tested)                        │
│  layout/ (stable lots, drift=0) · model/ (RepoModel, Delta, PRDiff, FileMeta) ·    │
│  glossary/ (glyph→geometry, color tokens)                                          │
│  ANALYSIS  swift-tree-sitter (kinds) · import lexer    GIT  libgit2 · history       │
│  PERSIST   SQLite (GRDB) content-hash cache                                         │
└────────────────────────────────────────────────────────────────────────────────┘
```

Two hard rules carried from the web plan: **the scene reads only typed buffers** (never SwiftUI state), and **`Core/` has no Metal or SwiftUI imports** (so it's pure and testable). See [`01-architecture.md`](01-architecture.md).

## Repo layout (this folder)

```
native/
  Package.swift              # SwiftPM (or XcodeGen/Tuist project) — added at N0
  Sources/
    App/                     # SwiftUI App, WindowGroup, menus, commands
    Shell/                   # panels, ScreenCards, scrubber, PR panel, boring mode
    Scene/                   # scene store: instance buffers, glyph classes, LOD, label anchors
    Render/                  # Metal: device, pipelines, instancing, picking, post, camera
      Shaders/               # .metal (MSL)
      Geometry/              # procedural mesh generators (box/cylinder/cone/capsule/torus/extrude)
    Core/                    # PURE Swift: layout engine, RepoModel, delta engine, glossary mapping
    Analysis/                # swift-tree-sitter pipeline, import lexer, function-kind detection
    Git/                     # libgit2 adapters (tree, history, diff); GitHub adapter later
    Persistence/             # GRDB/SQLite cache
  Tests/                     # layout determinism, drift metric, delta engine, golden-file analysis
```

A small **implementation-neutral `glossary/`** (JSON: glyph→geometry params + color tokens + data-model schema) is the bridge that keeps native and the future web build pixel-identical despite sharing no code — see [`04`](04-risks-and-spec-sharing.md).

## Milestone spine (solo, visual-first)

Detailed in [`03-roadmap-solo.md`](03-roadmap-solo.md). Each is a thin, demoable slice; dogfood on *this* repo from N2.

| Slice | Outcome (the demo) |
|-------|--------------------|
| **N0 · Skeleton & Metal spike** | SwiftUI + MTKView; one instanced box; orbit/pan/zoom at 60 fps. The loop works. |
| **N1 · Repo → data** | Point at a local repo → `RepoModel` (tree, LOC, last commit) via libgit2. |
| **N2 · The Board** ★ | Stable treemap layout (tested, drift=0) → instanced prisms + silkscreen regions + baseplate, real repo, 60 fps. **The visual wedge.** |
| **N3 · Picking + ScreenCards** | GPU color-ID hover → native ScreenCard overlay; function list + kinds via tree-sitter; top-N labels. |
| **N4 · CAD look pass** | Edge-line + SSAO post, matte PBR, clear-glass pure-fns, ortho default. Reads as engineering, not a game. |
| **N5 · Time travel** | libgit2 history → keyframes+deltas → scrubber; shapes grow/ghost, never move (drift test). |
| **N6 · Diff / PR view** | Changed-file glow, walkthrough camera tour, blast-radius via import edges. Local diff first. |
| **N7 · Import traces + section view** | Orthogonal L-run traces (fat lines), clip-plane underground stratum. |
| **(later) Native superpowers** | FSEvents live updates · real LSP client · Claude Code hooks → the doc-06 living map of your working repo. The reason native exists. |

## Documents

- [`01-architecture.md`](01-architecture.md) — the SwiftUI+Metal architecture, the web→native mapping, the two load-bearing decisions in Swift, module layout, dependencies, perf budgets, distribution.
- [`02-metal-renderer.md`](02-metal-renderer.md) — the from-scratch Metal renderer: render graph, instancing, geometry, materials, picking, the CAD look, section views, connectors, camera, threading, and the **deferred** GPU-layout problem.
- [`03-roadmap-solo.md`](03-roadmap-solo.md) — N0–N7 slices with Goal / Build / Demo / Done-when, plus the native-superpower track.
- [`04-risks-and-spec-sharing.md`](04-risks-and-spec-sharing.md) — the honest ledger of the pure-Swift tradeoff, the shared spec that keeps native+web identical, and what we *gain* by going native (a11y, local git/FS/LSP).

## Relationship to the web track

Pure Swift means **no shared rendering code** with web — that was the explicit tradeoff (see the [decision](04-risks-and-spec-sharing.md)). We recover most of the divergence risk by sharing the **spec, not the code**: one `glossary/` of geometry params, color tokens, and data-model schemas that both the Swift renderer and the future three.js renderer consume. The web build remains exactly as speced in [`../arc-dec/`](../arc-dec/) (Vite + React 19 + r3f/three.js WebGPU + cosmos.gl) and lands in `../web/` when native has proven the wedge.
