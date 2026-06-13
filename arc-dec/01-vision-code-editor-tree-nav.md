# Vision: A Modern Fast Code Editor with a Multi-Mode Tree Navigation Visualizer

> ⚠ **Reframed by [06-problem-definition-living-software-map.md](06-problem-definition-living-software-map.md)** — the agent-era problem definition; the modes below become lenses of the living map defined there.
> Status: Draft vision, rev 2 · Date: 2026-06-12
> Companions: [02-research-existing-solutions.md](02-research-existing-solutions.md) · [03-research-tech-stack.md](03-research-tech-stack.md) · [04-research-visualizer-and-native-vs-browser.md](04-research-visualizer-and-native-vs-browser.md)
> Rev 2 changes: three peer modes (was 2+lenses); left panel is a GPU **visualizer** (three.js-class) expandable to fullscreen; **symbol index** (functions *and* variables) made a first-class component; platform decision revised under the **no-wrappers** constraint (Electron/Tauri out) → **pure web PWA**, with Rust/wgpu as the future-native option.

## 1. One-paragraph vision

A modern, fast code editor with a two-panel layout. The **right panel is the code workspace** — a fast, conventional editing surface for exploring and changing code. The **left panel is a navigation visualizer**: a GPU-rendered, interactive view that can **expand to fullscreen and collapse back** with a smooth transition, with **three peer modes**:

1. **Disk mode** — the file tree as you know it (instant, virtualized, 100k+ files), plus a zoomable visual form (circle-packing / treemap).
2. **Execution mode** — rooted at a function or component you choose: the call flow from that root (what it calls / what calls it), rendered as both an indented tree and a GPU icicle/graph view, optionally overlaid with *real* runtime traces.
3. **Dependency mode** — every function, component, and file linked to the **library/package it actually comes from**: `function → defining file → re-export chain → owning package@version`, forward and reverse ("why is this here?"), as a tree and as a GPU-rendered whole-graph view.

Everything is powered by one continuously-updated **symbol index** of functions, components, variables, imports/exports, and references. The panel is **passive and live**: it follows your cursor and updates as you type — no "generate diagram" button anywhere.

## 2. Why this, why now

Developers spend most of their reading time answering two questions the file tree cannot answer: *"what happens when this runs?"* and *"where does this symbol actually come from?"* Every mainstream IDE buries the answers in modal tool windows nobody lives in. The tools that made them first-class — Sourcetrail, CodeSee, Codemap — all died for the same two reasons (see [02 §Lessons](02-research-existing-solutions.md#lessons-for-our-vision)): they lived **outside the editor**, and they **built their own per-language indexers**.

What changed: the analysis layer is commodity now (tree-sitter, LSP call hierarchy, SCIP, oxc-resolver, typescript-go), and — decisive for this vision — the **GPU visualization layer is commodity too**: cosmos.gl runs force layout entirely in GPU shaders at ~475k nodes / 1M edges, three.js WebGPURenderer + TSL renders 100k+ instances at 60fps, troika renders SDF text at scale. All MIT, all browser-native. Nobody has assembled these into an editor whose navigation panel is a first-class visualizer. That seat is empty.

## 3. The layout and interaction model

```
┌────────────────────┬──────────────────────────────────┐
│  LEFT: visualizer  │  RIGHT: code workspace           │
│  [Disk|Exec|Deps]  │  (CodeMirror 6, tabs, splits)    │
│                    │                                  │
│  tree view ⇅       │  cursor position drives the      │
│  visual view ⇅     │  visualizer root (passive sync)  │
│                    │                                  │
│  ⛶ expand ↔ full   │  click a node → jump to code     │
└────────────────────┴──────────────────────────────────┘
```

- **Two representations per mode, one model:** every mode offers (a) a **virtualized indented tree** — the daily-driver navigator, same interaction grammar as a file explorer, keyboard-first — and (b) a **GPU visual view** (icicle/treemap/graph/galaxy) for overview and spatial understanding. Same underlying graph, same selection, switchable instantly.
- **Expand to fullscreen and back:** the visualizer animates from panel-width to fullscreen (CSS transition + renderer resize — cheap on every platform). Fullscreen is the "step back and see the whole system" gesture; Esc returns to the panel with context preserved.
- **Passive, cursor-following:** the visualizer roots at the symbol under the cursor by default (the Source Insight Relation Window lesson: zero invocation cost is the biggest adoption lever). Pin to freeze; double-click any node to re-root (the React DevTools Owners Tree idiom).
- **Bidirectional sync:** click/hover a node → editor jumps/peeks; move the cursor → the visualizer re-centers. Tree ↔ visual view share selection state.

## 4. The three modes

### Mode 1 — Disk
Classic file explorer, done flawlessly: virtualized rendering, O(log n) row lookup via a sum-tree-style flattened index (Zed technique), instant fuzzy filter, git/diagnostic decorations. Visual form: zoomable circle-packing / treemap (the GitHub Next idiom — instantly legible to a few thousand files), GPU-rendered beyond that.

### Mode 2 — Execution (function/component as root)
> Deep-dive: [05-vision-execution-flow-dx.md](05-vision-execution-flow-dx.md) — entry→sink flow model, small-vs-large visualization, evidence base.
- **Root picking:** cursor-following by default; searchable via the symbol index.
- **Direction toggle:** *outgoing* (execution flow) / *incoming* (who calls this), level-by-level from LSP call hierarchy — lazy by design, perfect for an expandable tree.
- **Confidence is visible:** solid = resolved by the language server; dashed = tree-sitter name-match shown instantly and upgraded in place; missing = honestly unknowable statically (dynamic dispatch). Never show nothing (the Sourcegraph tiered-precision lesson).
- **Visual form:** GPU **icicle/flame view** (a call tree where width = subtree weight — speedscope-class custom WebGL, 60fps on huge data, zero occlusion) as the primary visualization; node-link layout for small focused subgraphs.
- **Runtime overlay (opt-in):** ingest V8 `.cpuprofile` / Chrome traces (later AppMap recordings, OTel spans for the cross-service top). Executed edges get highlighted with counts and timings. Static = could happen; traces = did happen; shown together, never conflated (the AppMap lesson).

### Mode 3 — Dependency / import
- **Forward tree:** rooted at the current file/component; expanding a third-party import drills through the **resolution trace** — `specifier → exports-map condition → actual file → owning package@version`. Resolvers compute this on every build and throw it away; we keep it and make it the UI. This pierces barrel files and `export *` chains — the most painful unanswered question in JS/TS navigation.
- **Reverse tree ("why"):** root at a package or file, see everything that depends on it (`pnpm why` / `cargo tree -i`, finally living in an editor panel).
- **Always live:** file-level graph maintained eagerly (es-module-lexer + oxc-resolver, microseconds per save — the Nx daemon pattern); symbol-level resolution lazy per expanded node. Reconcile against a running Vite/Rolldown dev-server module graph to mark *actually loaded* vs statically present — surfaced by no tool today.
- **Visual form:** whole-graph view via **cosmos.gl** (GPU force layout + render, proven at ~475k nodes / 1M edges) with semantic zoom: packages/directories as super-nodes at low zoom, files and symbols appearing as you dive.

### The 3D question (answered by evidence, see [04 §2D-vs-3D](04-research-visualizer-and-native-vs-browser.md))
Default the daily visualizer to **2D with semantic zoom** — static monoscopic 3D on a flat monitor measurably does *not* beat 2D for navigation and pays occlusion/text/disorientation taxes. Ship a **3D "galaxy" overview** (three.js, instanced point sprites, Software-Galaxies-style) as a secondary mode with **deterministic layouts** (stable landmarks — the CodeCity lesson: +24% comprehension when layout is habitable) and slow auto-rotation (kinetic depth — the Ware & Mitchell condition under which 3D actually helps).

## 5. The symbol index (functions and variables, first-class)

One incremental index powers everything — search, all three modes, and the visualizer's node data:

| What's indexed | Source | Freshness |
|---|---|---|
| Functions, methods, components, classes | tree-sitter queries (Layer 0) | every keystroke (incremental reparse) |
| **Variables**: declarations, scopes, references | tree-sitter + oxc_semantic-class binding (Layer 1) | per save, per file |
| Imports/exports, re-export chains | es-module-lexer + oxc-resolver, resolution trace persisted | per save |
| Precise defs/refs/call edges | LSP (lazy, per expanded node) + SCIP background indexing | on demand / background |
| Packages: version, license, size | lockfile + package.json exports maps | on dependency change |
| Runtime: call counts, timings | `.cpuprofile` / trace ingestion | per profiling run |

- **Storage:** SQLite — native file on desktop-class targets, **WASM SQLite on OPFS** in the browser (~1ms writes via sync access handles in a worker; Notion ships this in production at scale).
- **Architecture:** content-hash-keyed per-file cache (the Rolldown pattern) → warm cold-starts; a worker-resident graph service (the Nx daemon pattern, in a Web Worker) answers panel queries in O(log n).
- **Layered precision** (full rationale in [03 Part I](03-research-tech-stack.md)): tree-sitter instant-approximate → oxc per-file semantics → LSP precise-on-demand → SCIP persistent → runtime traces. **Zero indexers of our own** — the Sourcetrail survival rule.

## 6. Design principles (each one a lesson paid for by a dead product)

| Principle | Source of the lesson |
|---|---|
| Live inside the editor as a panel, never a separate app/tab | Sourcetrail, CodeSee, Codemap died standalone |
| Passive, cursor-following; no "generate" button | Source Insight Relation Window thrives 30 years on this |
| Re-rootable, incremental expansion; never force the whole graph | React DevTools Owners Tree; full-graph tools are admired and unused |
| Tree is the navigator; visual views are for overview | cargo tree / pnpm why vs every dead Graphviz exporter |
| 2D semantic zoom by default; 3D only with stable landmarks + motion | Ware & Mitchell; CodeCity |
| Tiered precision, visible confidence | Sourcegraph |
| Zero custom language indexers | Sourcetrail's tombstone; Crabviz proves LSP suffices |
| Runtime traces separate and honest, overlaid not merged | AppMap |
| Default-on; habit-forming features can't be premium-gated | VS Enterprise Code Map |
| Don't break the editing surface | Haystack's canvas pivot |

## 7. Platform decision: pure web (PWA) — no wrappers

Constraint: **no wrappers** — Electron and Tauri are out. That leaves pure native macOS or pure browser. Full analysis in [04 Part II–III](04-research-visualizer-and-native-vs-browser.md); the decision:

**Build it as a pure web app (installable PWA), Chromium-first.**

The deciding facts:

1. **The visualizer has no native home.** SceneKit was deprecated at WWDC 2025; RealityKit is AR-shaped (no graph idioms, no SDF text at scale, write your own camera); Metal means rebuilding GPU layout + picking + text from scratch — the one comparable native project (GraphPU) took a 4-person team and a forked wgpu. In the browser, the same problems are **solved MIT libraries**: cosmos.gl, three.js WebGPU + TSL, troika-three-text, speedscope-class canvas. There is no native three.js equivalent — verified.
2. **The native Swift editor stack is independently shaky.** TextKit 2 is still untrustworthy for editor workloads (23+ radars from STTextView's author; CodeEdit bypasses it entirely); the strongest open-source Swift editor is alpha after 4 years; Nova proves viability only at 1–2-devs-and-slow-cadence scale. Floor: ~2 senior Mac engineers × 18 months for the editor core alone.
3. **Effort asymmetry is an order of magnitude:** pure web ≈ 1–3 engineers × 3–6 months to a strong v1; pure Swift ≈ 3–5 × 18–30 months; Rust/GPUI ≈ 2–4 × 12–24 months (and no screen-reader accessibility "until far beyond 1.0").
4. **A PWA is not a wrapper.** Installable (dock icon, own window, offline), Window Controls Overlay for native-feeling chrome, File System Access API for real local folders — vscode.dev is the existence proof.

**Accepted costs and mitigations:**
- *Local folder access is Chromium-only* → Chromium-first; Safari/Firefox get OPFS-imported projects and remote repos.
- *No local processes → no native LSP servers* → TS/JS language service runs fully in a Web Worker (the vscode.dev model — and our first target is TS/JS anyway); other languages via pre-built **SCIP indexes** shipped to the client; an **optional** local helper daemon over WebSocket as a later power-user add-on (an accessory, not a wrapper).
- *If native ever becomes mandatory*, the path is **Rust + wgpu** — the only route where the visualizer codebase is portable between native (Metal) and web (WebGPU/WebGL2) — not Swift. Keeping the core analysis in Rust-compiled-to-WASM from day one preserves that option.

### Visualizer stack (browser)

| Concern | Choice |
|---|---|
| Whole dependency graph (10k–500k nodes) | **cosmos.gl v3** (MIT, OpenJS; GPU layout+render; avoid CC-BY-NC Cosmograph components) |
| Call/execution trees, file treemap | **Custom WebGL icicle/treemap** (speedscope-class) |
| 3D galaxy overview (secondary) | **three.js WebGPURenderer + TSL** (WebGL2 fallback), InstancedMesh, precomputed/imported layout |
| Labels | **troika-three-text** + top-N-per-zoom LOD |
| Picking | GPU color-ID (cosmos built-in / three.js color buffer) |
| Indented trees | **TanStack Virtual** custom tree (react-arborist for disk-mode fast path) |
| Editor core | **CodeMirror 6** |
| Index/analysis | tree-sitter WASM · es-module-lexer + oxc-resolver (WASM) · TS language service in worker · SCIP consumer · WASM SQLite on OPFS |
| Threading | Web Workers + COOP/COEP (SharedArrayBuffer) from day one |

## 8. MVP scoping

Target TypeScript/JavaScript first (richest commodity tooling; full language service runs in-browser).

1. **M0 — Shell:** PWA (COOP/COEP, WCO), CodeMirror 6 workspace, flawless virtualized disk tree, File System Access + OPFS mirror, file watching.
2. **M1 — Symbol index v1:** tree-sitter WASM in workers — functions, components, variables, imports; WASM SQLite store; fuzzy symbol search.
3. **M2 — Dependency mode:** live import tree (lexer + oxc-resolver WASM), forward + reverse, resolution trace drill-down; cosmos.gl whole-graph view; panel ⇄ fullscreen transition.
4. **M3 — Execution mode (static):** instant tree-sitter call tree + TS-language-service call-hierarchy upgrade on expand; cursor-following root; in/out toggle; confidence styling; WebGL icicle view.
5. **M4 — Symbol-level dependency drill-down:** barrel-piercing re-export chains; exports-map trace surfaced.
6. **M5 — Runtime overlay:** `.cpuprofile` / Chrome trace ingestion onto the execution tree.
7. **M6 — Beyond TS:** SCIP-index consumption for precise nav in other languages; optional local daemon; 3D galaxy view.

## 9. Risks and open questions

- **Chromium-only deep file access** — accepted; revisit if Safari/Firefox ship directory pickers.
- **WASM indexing ceiling** (~2–4GB memory, slower than native) — mitigated by incremental design + SCIP offload; the daemon option exists for monorepos.
- **LSP `outgoingCalls` unevenness** across servers → capability-detect, degrade visibly to Layer 0.
- **Static call graphs for dynamic languages** are fundamentally incomplete (PyCG ~70% recall) → visible confidence + runtime overlay; never pretend completeness.
- **cosmos.gl is WebGL2-only today** → fine now; its luma.gl base gives a WebGPU path; our three.js/TSL code is dual-backend from the start.
- **Label rendering at scale** is a design problem (top-N LOD), not a throughput problem — commit to importance ranking early.
- **Business-model trap of comprehension tools** (episodic use) → this is an *editor* lived in daily; navigation is the differentiator, not a standalone product.
- Open: monorepo scale (project-level super-nodes à la Nx?); which non-TS language next; whether the optional daemon ever graduates to a first-class distribution.
