# Research: Tech Stack — Analysis Engines, Editor Cores, Tree/Graph UI, Native vs Browser

> Companion to [01-vision-code-editor-tree-nav.md](01-vision-code-editor-tree-nav.md) · Researched 2026-06-12 (web sources)

---

## Part I — Code analysis / intelligence layer

### Tree-sitter — the instant, approximate layer

- Incremental parser generator, ~100+ language grammars; reparses on every keystroke reusing unchanged subtrees (sub-ms incremental edits); S-expression **query language** for extracting defs/calls/imports. The de-facto editor standard (Zed, Neovim, Helix, GitHub's in-browser nav).
- **WASM (`web-tree-sitter`) is first-class** — slower than native bindings but easily interactive; per-language grammar `.wasm` files lazy-load. The safest in-browser bet.
- **Critical limit: syntax only.** No symbol tables, types, cross-file binding, or import resolution — call trees built purely on tree-sitter are *approximations* (name-matching call sites to defs, exactly GitHub's "search-based" nav).
- **tree-sitter-graph**: DSL pairing tree-sitter queries with graph-building statements — declarative approximate call/import graphs per language without per-language traversal code. https://github.com/tree-sitter/tree-sitter-graph/
- MIT. https://github.com/tree-sitter/tree-sitter

### LSP — the precise, on-demand layer

LSP 3.16+ defines exactly the primitives an execution tree needs: `textDocument/prepareCallHierarchy` → root item; `callHierarchy/incomingCalls` / `outgoingCalls` → one level at a time (perfect for lazy tree expansion); plus `typeHierarchy` (3.17), `workspace/symbol`, `documentSymbol`, `references`. Spec: https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/

| Server | Call hierarchy | Notes |
|---|---|---|
| typescript-language-server / tsserver | ✅ both directions | shipped since TS 3.8 (2020); solid |
| rust-analyzer | ✅ both | mature; occasional bugs (e.g. outgoingCalls panic #17762) |
| gopls | ✅ both | long supported, reliable |
| pyright / pylance | ✅ | Astral's new `ty` server: ❌ not yet (ty#1976) — new servers often ship without it |
| clangd | incoming ✅ long; outgoing only clangd 19+ | years-stalled feature, recently landed |

Caveats: lazy per-level requests are expensive for "whole graph 5 levels deep"; precision = whatever the server's analysis gives (excellent Rust/Go/TS, heuristic for dynamic patterns); a running warm server per language; no persistence between sessions. Browser: client/server libs officially support Web Worker transport since 3.16 (vscode.dev pattern).

### Index formats: LSIF dead, SCIP standard

- **LSIF — do not build on it (2026).** Sourcegraph removed LSIF ingestion (4.6+); Microsoft-side spec/indexers dormant.
- **SCIP** (Sourcegraph, Apache-2.0): protobuf, human-readable symbol IDs; ~10x indexer speedup and ~4x smaller payloads vs LSIF tooling. Production indexers: scip-typescript, scip-python, scip-java, scip-clang, scip-go, scip-ruby, scip-dotnet; rust-analyzer emits SCIP directly. https://github.com/sourcegraph/scip
- **SCIP has no explicit call edges** — `Relationship` carries only reference/implementation/type-definition/definition. But `Occurrence.enclosing_range` exists explicitly so consumers can compute call hierarchies (intersect function-symbol references with enclosing ranges of definitions) — a cheap post-processing step to persist a whole-project call graph.
- As a *data format* SCIP is great in-browser (a protobuf blob to query client-side); *generating* indexes is native/CI work.

### The big-company graph systems (cautionary status)

- **GitHub Stack Graphs:** tree-sitter-based zero-config name resolution that powered GitHub precise nav — **archived Sept 9, 2025**, "fork if you need it". Intellectually important (precise nav without running a compiler), dead as a dependency. https://github.com/github/stack-graphs
- **Google Kythe:** models call edges, but US team laid off April 2024; maintenance mode; compiler-hooked, Bazel-centric. Not a foundation for a new editor. https://github.com/kythe/kythe
- **Meta Glean:** alive and serious — typed fact store (defs, xrefs, **call hierarchies**) queried via Angle; **ingests SCIP** for Rust/Go/TS/Java/.NET. But Haskell + RocksDB, designed as a *service*: operationally heavy, not browser-embeddable. Optional org-scale server tier only. BSD. https://github.com/facebookincubator/Glean

### TypeScript/JS toolchain tiers

| Tier | Tool | Gives you |
|---|---|---|
| Parse-only | swc | AST, no semantics |
| Syntax + scopes | **oxc** (`oxc_semantic`) | real per-file name binding (scopes/symbols/references), fastest JS/TS parser (~3x swc); **no types** — type-aware story is "integrate typescript-go", not reimplement. MIT. https://oxc.rs |
| CST, error-tolerant | Biome | lossless CST (nice for editors); **Biotype** type engine promising but partial in 2026 |
| Full semantics | **TypeScript compiler API / tsserver**; ts-morph wrapper | the only precise call resolution (generics, overloads, re-exports); slow at scale (JS, single-threaded) |
| Full semantics, fast | **typescript-go ("tsgo", TS 7)** | TS 7.0 **beta April 2026**: ~10x compile speed (VS Code repo 78s→7.5s), editor startup 9.6s→1.2s, ~half memory; **new language service is LSP-native from the start** — precise whole-project TS call graphs become cheap enough to compute eagerly. Browser: Go→WASM is heavy; JS-based TS service stays the in-browser option. https://github.com/microsoft/typescript-go |

### Static call graphs for dynamic languages — the precision wall

First-class functions, callbacks, dynamic dispatch, `getattr`, `eval` make sound+precise static call graphs undecidable. State of the art:
- **PyCG** (Python): ~99.2% precision, **~69.9% recall** — reported edges are real, ~30% of true edges missing. Research-grade. https://arxiv.org/abs/2103.00587
- **Jelly** (JS/TS, Aarhus): flow-insensitive points-to analysis, **deliberately unsound** for scalability; JSON call graphs; active (v0.13.0 May 2026). https://github.com/cs-au-dk/jelly
- **WALA** (IBM, Java/JS): venerable, heavyweight, Java-hosted.
- A 2025 study: classical static tools still consistently outperform LLMs at call-graph construction.
- **Implication:** show confidence explicitly (solid = type-checker-resolved; dashed = heuristic; absent = unknowable statically) and offer runtime traces as ground truth.

### Runtime approaches — real execution trees

- **V8 CPU profiler / Chrome DevTools:** sampling (~1ms default, down to ~100µs via CDP) = statistical, negligible overhead; instrumentation = every call, heavy distortion. Node `--cpu-prof` / `.cpuprofile` / trace-event JSON are machine-readable call trees keyed by function+file+line — directly mappable onto editor tree nodes. **A real JS/TS execution tree is very practical:** profile a test run or dev-server request, ingest, overlay. https://chromedevtools.github.io/devtools-protocol/v8/Profiler/
- **AppMap agents** (Java, JS/TS, Python, Ruby — open source): capture calls + SQL + HTTP into JSON; the strongest existence proof of "execution tree as editor navigation". https://appmap.io/
- **OpenTelemetry:** spans mirror call flow *across services*; operation-level (per-function spans are an anti-pattern). Role: the *top levels* of the execution tree (request → service → handler); V8/AppMap fill in intra-process detail.
- **Verdict:** runtime = truth for exercised paths only; static = totality with uncertainty. The compelling product is the overlay.

### Running analysis in-browser

- **tree-sitter WASM:** production-ready (GitHub ships it at scale).
- **TypeScript in a Web Worker:** the full TS language service runs in-browser today (vscode.dev, TS Playground) — single-project semantic analysis incl. call hierarchy is realistic for small/medium TS projects; memory and type acquisition are the limits.
- **LSP-in-worker:** officially supported transport since 3.16; full-WASM language servers proven (Hiro's Clarity LS in vscode.dev).
- **rust-analyzer WASM:** unmaintained single-file prototype; full-project wants GBs of RAM + crates on disk — not realistic beyond playgrounds.
- **Hard limits:** wasm32 ~2–4GB memory ceiling; no subprocesses (anything shelling to compilers is out); FS via File System Access API (Chromium-only for local dirs) + OPFS.
- **Escape hatch:** ship pre-built SCIP/derived-call-graph blobs — the browser *consumes* precise intelligence instead of computing it (the Sourcegraph model miniaturized).

### Recommended layered architecture

```
Layer 0  tree-sitter (always on)      instant approximate defs/calls/imports, <100ms on open
Layer 1  oxc-class per-file semantics resolved bindings at near-parser speed (JS/TS)
Layer 2  LSP call hierarchy           precise, lazy, per expanded node; capability-detect
Layer 3  SCIP background/CI indexes   persistent whole-project graph; browser-shippable
Layer 4  runtime traces (opt-in)      .cpuprofile / AppMap / OTel overlay = ground truth
```
Mode 3 (dependency tree) is nearly fully solvable at Layers 0–1; mode 2 (execution tree) is a precision spectrum — making the spectrum visible and upgradeable in the UI is the product.

---

## Part II — Editor shell, text core, tree/graph UI

### Browser text-editing cores

| | CodeMirror 6 | Monaco |
|---|---|---|
| Size | ~50KB basic, ~300KB realistic (tree-shakeable) | ~2–5MB gzipped; +1–3s first-interactive |
| Architecture | immutable state + transactions; viewport-only rendering; Lezer incremental parsing; responsive on 100k+ line docs | VS Code's editor extracted; excellent once loaded |
| Mobile | the only major editor with real mobile/IME support | poor |
| Adoption | Obsidian, Replit, CodePen, Chrome DevTools sources, **Sourcegraph (migrated from Monaco, −43% JS payload)** | ubiquitous via VS Code lineage |
| Verdict | **default choice** | only for free VS Code parity (TS IntelliSense built in) if size/mobile don't matter |

MIT both. https://codemirror.net/ · https://sourcegraph.com/blog/migrating-monaco-codemirror

### Native shells / UI frameworks (Rust et al.)

- **GPUI (Zed):** now on crates.io (v0.2.x, Apache-2.0) but **pre-1.0, frequent breaking changes**, no a11y, no web/WASM target, and no reusable editor widget — Zed's editor is separate crates on top. Highest ceiling, highest risk. https://crates.io/crates/gpui
- **Floem (Lapce team):** fine-grained-reactive Rust UI; notably ships **`floem_editor_core`** — one of the few "editor as a library" options in Rust. Niche, small team. https://github.com/lapce/floem
- **Slint:** polished, embedded-grade; GPLv3/commercial licensing friction; unproven for text-heavy apps.
- **egui:** immediate-mode, MIT, the only Rust GUI with a real **native + WASM dual target**; great for panels/custom trees; weak text-editing/IME.
- **Tauri 2** (stable Oct 2024, +iOS/Android): Rust core + OS webview. **Real numbers** (Hopp benchmark): bundle **8.6MiB vs Electron 244MiB**; memory (6 windows) **~172MB vs ~409MB**; **startup difference negligible**. Risk: webview fragmentation (WebKitGTK on Linux lags; 3 engines to QA). https://www.gethopp.app/blog/tauri-vs-electron
- **Electron:** heavy but maximally mature and **perfectly consistent rendering** (the underrated argument); VS Code proves the ceiling.
- **Flutter desktop:** no production-grade code editor exists in it; you'd rebuild the entire text stack in Skia. Weak fit.

### Text-buffer structures (brief)

**Ropey** (MIT, Rust standard, used by Helix) · **crop** (MIT, byte-indexed B-tree, often faster) · xi-rope = legacy, don't adopt. Gap buffers beat ropes under ~4KB docs; ropes win at editor scale.

### Zed techniques worth copying (ideas, not stack)

1. **SumTree** — B+-tree with monoid summaries per node: O(log n) seek along any dimension (bytes/lines/visible rows), cheap snapshots for background threads. **Directly applicable to our nav trees:** a 100k-node tree as a sum-tree answers "what's the Nth visible row" in O(log n) — exactly what a virtualized tree needs. https://zed.dev/blog/zed-decoded-rope-sumtree
2. GPU-first rendering (game-engine frames, no retained-DOM invalidation dance).
3. Tree-sitter as the single always-fresh source of structure.
4. All implementable in TypeScript over canvas — copy the ideas.

### Virtualized tree views (100k+ nodes)

Universal pattern: tree model → **flattened array of visible (expanded) rows** → virtualize the list; DOM cost O(viewport).
- **react-arborist** (MIT): complete tree component — virtualization, DnD, multi-select, inline rename, keyboard nav; "VS Code file explorer as a package". Fastest path for disk mode. https://github.com/jameskerr/react-arborist
- **TanStack Virtual** (MIT, ~10–15KB, headless, framework-agnostic): you own the tree logic — best base for the **custom shared nav tree across all modes**. https://tanstack.com/virtual/latest
- react-window: fine, lower-level; TanStack Virtual is the modern pick.

### Graph / flow rendering

| Library | Renderer | Practical ceiling | Use for |
|---|---|---|---|
| **React Flow (xyflow)** | DOM | ~100s of nodes (own issue tracker recommends canvas fallback past ~100 at low zoom) | focused small views only |
| **Cytoscape.js** | Canvas | ~3–5k nodes; sync main-thread layouts | not recommended here |
| **Sigma.js v3 + graphology** | **WebGL** | tens of thousands of nodes; ForceAtlas2 in a worker | whole-dependency-graph view |
| **AntV G6 v5** | Canvas/SVG/WebGL | large; built-in combo collapse | feature-rich; docs/community China-centric |
| **d3-hierarchy** | (layout math only) | — | tidy tree / icicle / treemap layouts over own canvas |
| **elkjs** | (layout, EPL-2.0, ~1.4MB, worker-ready) | — | quality layered DAG layout (call graphs with cross-links) |
| **dagre** (@dagrejs fork) | (layout, MIT, small) | — | quick MVP tree layout; minimally maintained |

**How perf-critical tools actually render:** speedscope ports a custom WebGL flame-graph layer (60fps on 100MB+ profiles); Chrome DevTools flame charts are custom canvas drawing visible rects only. **At "every function in the codebase" scale, no DOM library survives** — a flat draw-visible-rects canvas/WebGL renderer over your own layout is the proven approach, and smaller than it sounds (speedscope is a one-person project). https://jamie-wong.com/post/speedscope/

**Key insight:** for navigation, the winning UI is the **virtualized indented tree** (same interaction as the file explorer) — one custom component serves all three modes. The 2D graph and the **icicle view** (a d3 `partition` *is* a call tree, width = subtree weight — strong secondary visualization for execution flow) are complementary visualizations, not the primary navigator.

### Platform / distribution (2025–2026 status)

- **File System Access API:** local-disk directory pickers are **Chromium-only** (Chrome/Edge/Opera 86+). Safari/Firefox ship OPFS only — no local folder access, no committed plans. A browser-only editor opening real local folders is effectively Chromium-only; fallbacks: drag-and-drop import into OPFS, remote sources, or a local daemon. https://caniuse.com/native-filesystem-api
- **OPFS:** `createSyncAccessHandle()` in a worker ≈ 1ms/write — a real project store (Notion ships WASM SQLite on OPFS in production). Quota up to ~60% of disk.
- **WASM threads / SharedArrayBuffer:** ~95% support, but requires **cross-origin isolation** (COOP `same-origin` + COEP `require-corp`) — plan from day one; third-party embeds get harder. https://web.dev/articles/coop-coep
- **Local-first hybrid (web UI + local daemon):** Sourcegraph App tried and quietly died (install friction kills "just a URL"); Jupyter/code-server/Ollama prove the pattern works when the daemon is the product. Best as an *escape hatch* the Tauri build provides nearly free (same Rust core behind WS), not the primary distribution.

---

## Part III — Candidate stacks and recommendation

### Stack A — Pure web ("URL is the product")
CodeMirror 6 + web-tree-sitter in workers (COOP/COEP) + custom virtualized tree (TanStack Virtual) + Sigma.js / custom WebGL canvas + elkjs in worker + File System Access + OPFS + WASM SQLite.
*Zero install, instant demos, mobile works. Ceiling: local folders Chromium-only; WASM indexing slower; no real LSP processes.*

### Stack B — Tauri 2 hybrid ⭐ recommended
Same frontend as A inside **Tauri 2**; Rust core does the heavy lifting (native tree-sitter, file watching, ignore-aware scanning, import graph, LSP client) streamed over IPC.
*~10MB installers, ~half Electron's memory, real FS/processes. **One codebase, three distributions:** desktop (Tauri), pure-browser build (swap IPC → WASM + OPFS), local-daemon mode (Rust core over WS). Stack A becomes a build target, not a rival. Risks: 3-webview QA (acceptable for a CodeMirror UI), Rust learning curve.*

### Stack C — Full native Rust (GPUI or Floem)
Zed-class ceiling; but you rebuild the entire editor widget (rope, viewport, IME, multi-cursor, a11y) from scratch — a senior team took years; GPUI churns; **no browser path**. Choose only if raw editor perf *is* the product and browser can be dropped.

### Recommendation

**Build Stack B.** The differentiator is the *navigation model*, not reinventing text editing — CodeMirror 6 already delivers a fast, proven, mobile-capable core at ~300KB. Tauri 2 gives near-native footprint with real benchmark numbers, and the shared frontend ships the browser build from the same repo. Steal Zed's *ideas* where they pay off in the nav layer: SumTree-style flattened-row indexes for O(log n) virtualized trees, tree-sitter as the single source of structure for all modes, speedscope-style canvas rendering (plus icicle view) when graphs outgrow DOM libraries. Defer Stack C unless profiling proves the webview is the bottleneck — for an editor UI it almost never is; the bottleneck is indexing, which lives in Rust in Stack B anyway.

---

## Key sources

[tree-sitter](https://github.com/tree-sitter/tree-sitter) · [web-tree-sitter](https://www.npmjs.com/package/web-tree-sitter) · [tree-sitter-graph](https://github.com/tree-sitter/tree-sitter-graph/) · [LSP 3.17 spec](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/) · [SCIP](https://github.com/sourcegraph/scip) · [Announcing SCIP](https://sourcegraph.com/blog/announcing-scip) · [stack-graphs (archived)](https://github.com/github/stack-graphs) · [Glean](https://github.com/facebookincubator/Glean) · [typescript-go](https://github.com/microsoft/typescript-go) · [TS native port announcement](https://devblogs.microsoft.com/typescript/typescript-native-port/) · [oxc](https://oxc.rs) · [oxc-resolver](https://github.com/oxc-project/oxc-resolver) · [es-module-lexer](https://github.com/guybedford/es-module-lexer) · [PyCG paper](https://arxiv.org/abs/2103.00587) · [Jelly](https://github.com/cs-au-dk/jelly) · [CDP Profiler domain](https://chromedevtools.github.io/devtools-protocol/v8/Profiler/) · [AppMap](https://appmap.io/) · [vscode.dev](https://code.visualstudio.com/blogs/2021/10/20/vscode-dev) · [WebContainers](https://blog.stackblitz.com/posts/introducing-webcontainers/) · [CodeMirror](https://codemirror.net/) · [Sourcegraph Monaco→CM](https://sourcegraph.com/blog/migrating-monaco-codemirror) · [gpui crate](https://crates.io/crates/gpui) · [Floem](https://github.com/lapce/floem) · [Zed Rope & SumTree](https://zed.dev/blog/zed-decoded-rope-sumtree) · [Tauri vs Electron (Hopp)](https://www.gethopp.app/blog/tauri-vs-electron) · [react-arborist](https://github.com/jameskerr/react-arborist) · [TanStack Virtual](https://tanstack.com/virtual/latest) · [React Flow layouting](https://reactflow.dev/learn/layouting/layouting) · [Sigma.js](https://www.sigmajs.org/) · [elkjs](https://github.com/kieler/elkjs) · [speedscope writeup](https://jamie-wong.com/post/speedscope/) · [caniuse File System Access](https://caniuse.com/native-filesystem-api) · [COOP/COEP](https://web.dev/articles/coop-coep) · [Notion WASM SQLite](https://www.notion.com/blog/how-we-sped-up-notion-in-the-browser-with-wasm-sqlite) · [Nx Daemon](https://nx.dev/docs/concepts/nx-daemon) · [Rolldown](https://github.com/rolldown/rolldown) · [knip](https://knip.dev) · [ropey](https://github.com/cessen/ropey) · [crop](https://github.com/noib3/crop)
