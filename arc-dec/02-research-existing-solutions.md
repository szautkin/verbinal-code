# Research: Existing Solutions — Code Navigation Beyond the File Tree

> Companion to [01-vision-code-editor-tree-nav.md](01-vision-code-editor-tree-nav.md) · Researched 2026-06-12 (web sources)
> Covers prior art for the execution-tree and symbol-rooted navigation modes, and for dependency/import trees.

---

## Part I — Symbol-rooted navigation & call graphs

### The cautionary tale: Sourcetrail

- **Status:** Dead. Commercial 2016–2019, open-sourced (GPLv3) Nov 2019, archived Dec 2021.
- **What it was:** the closest existing thing to our vision — fuzzy symbol search → **interactive dependency graph centered on a selected symbol** (callers/callees, inheritance, includes) → synced source view. Click any node to re-root.
- **Tech:** its own per-language indexers (Clang/LibTooling for C/C++, Eclipse JDT for Java, jedi for Python) → SQLite symbol DB.
- **Why it died:** (a) couldn't monetize — navigation is expected free, IDEs bundle "good enough"; (b) **episodic usage** (onboarding/archaeology, then closed) kills subscriptions; (c) crushing **per-language indexer maintenance**; (d) open-sourcing produced no maintainer community.
- **Forks prove the demand never died:** petermost/Sourcetrail (active, releases Dec 2025 — tellingly **dropped Python** to cut maintenance), OpenSourceSourcetrail, Quarkslab's NumbatUI.
- https://github.com/CoatiSoftware/Sourcetrail · [HN: Discontinuing Sourcetrail](https://news.ycombinator.com/item?id=28637193) · https://github.com/petermost/Sourcetrail

### Code-intelligence platforms

| Product | Status | Paradigm | Tech | Key lesson |
|---|---|---|---|---|
| **Sourcegraph** | Active (Cody free tier killed 2025; AI spun out as Amp) | Web-scale search-first nav: go-to-def/refs across thousands of repos | Two-tier: syntactic search fallback → **SCIP** precise indexes | **Tiered precision with graceful degradation** — never show nothing; approximate instantly, upgrade when the index exists |
| **CodeSee** | Acquired by GitKraken (May 2024), wound down standalone | Auto-generated codebase/service maps, PR maps | Static analysis (JS/TS-centric) + git metadata, file-level | Maps **outside the editor** in a separate tab → episodic → not a company. Auto-updated-on-PR (zero upkeep) was the loved part |
| **AppMap** | Active, small | **Runtime execution maps**: trace view (call tree of a real run), sequence diagram, dependency map, flame graph — in VS Code/JetBrains | Per-language **runtime recording agents** (Java, Python, Ruby, Node) → JSON traces | Strongest prior art for the execution tree — but dynamic-only; setup friction per framework; you only see paths that ran |
| **CodeScene** | Active, growing | Behavioral analysis: hotspots, change coupling, knowledge maps over a zoomable treemap | **Git-history mining** — language-agnostic by design | A third axis we don't have: temporal/behavioral overlays (churn, ownership) are cheap and language-agnostic |

https://sourcegraph.com/blog/announcing-scip · https://www.gitkraken.com/blog/gitkraken-launches-devex-platform-acquires-codesee · https://appmap.io/ · https://codescene.com/

### Inside mainstream IDEs (the baseline to beat)

- **JetBrains:** Call Hierarchy (Ctrl+Alt+H) caller/callee trees, Method/Type Hierarchy, Structure view, UML diagrams (Ultimate). Powered by the proprietary in-IDE PSI index — always fresh, zero setup (this is what killed Sourcetrail commercially). **Gap:** Call Hierarchy is a *modal tool window*, not a persistent navigation surface; diagrams are on-demand and instantly stale. Nobody lives in them. https://www.jetbrains.com/help/idea/viewing-structure-and-hierarchy-of-the-source-code.html
- **VS Code:** Call Hierarchy via LSP 3.16 (peek widget), Outline, breadcrumbs, Type Hierarchy. Same gap: transient, not a navigation home.
- **VS Code extension long tail** — demand keeps spawning these, none became mainstream because webview panels bolted onto an editor never feel first-class:
  - **Crabviz** (active): interactive multi-file call graphs from **any LSP server** (call-hierarchy + document-symbols), SVG webview. *Proof that LSP alone can power graph navigation with zero custom indexers.* https://github.com/chanhx/crabviz
  - **Chartographer**: incremental call-graph explorer — start at one function, expand node by node. *The expand-from-root interaction, validated.* https://github.com/arpinfidel/vscode-chartographer
  - **CodeTour** (Microsoft): authored step-by-step tours checked into the repo — curated navigation; loved for onboarding, goes stale. https://github.com/microsoft/codetour
  - **Bookmarks**: manual marks + sidebar list — the most-installed nav extension. Lesson: low-tech wayfinding has huge demand too.
- **Zed:** persistent tree-sitter **Outline Panel** (cursor-synced, fuzzy-searchable) + LSP go-to-def. **No call/dependency graph features** — the existence proof that modern fast editors stop at the outline, on exactly the substrate (tree-sitter + LSP) our modes need. https://zed.dev/docs/outline-panel

### The old-school heavyweights (the paradigm already existed)

- **Source Insight** (active since the '90s, v4): the **Relation Window** — a *persistent, passive* pane continuously showing the call/reference tree of **whatever symbol the cursor is on**, multiple relation windows at once. "You don't have to do anything special — it works in the background." Survives on a fuzzy, tolerant, fast parser rather than compiler-exact analysis. **This is our execution-tree mode as a 30-year-old feature** — passivity beats invocation. https://www.sourceinsight.com/doc/v4/userguide/Manual/Concepts/Relation_Window.htm
- **Understand (SciTools)** (active, commercial): 50+ graph types incl. butterfly call trees, control-flow, dependency graphs; proprietary multi-language analyzers. Survives where Sourcetrail died because compliance-driven markets (MISRA/AUTOSAR, aerospace/defense) fund per-language analyzer maintenance with $1000s-per-seat licenses. **Deep custom analysis is sustainable only with enterprise pricing — or by riding free infrastructure.** https://scitools.com/
- **Visual Studio Enterprise Code Map** (alive, stagnant): DGML dependency/call maps; can **visualize the live call stack on the map while debugging** — the closest mainstream "execution tree as navigation". Never broke out: Enterprise-only, slow, a separate document tab, .NET-centric. **Premium-gating a habit-forming feature kills it.** https://learn.microsoft.com/en-us/visualstudio/modeling/map-dependencies-across-your-solutions

### Newcomers & adjacent experiments

| Product | Status | Lesson |
|---|---|---|
| **Haystack Editor** (YC S24) | Canvas code editor pivoted to AI PR review | Infinite-canvas *editing* broke too many habits; but even post-pivot they kept the **call graph as the comprehension primitive**. Novel navigation must wrap a conventional editor, not replace it. https://github.com/haystackeditor/haystack-editor |
| **Codemap.app** | Alive, indie, low visibility | Whole-codebase function-call graph as a standalone viewer — same standalone trap; full-graph views are admired and unused. https://codemap.app/ |
| **Bloop** | Pivoted twice (code search → COBOL modernization + agent orchestration) | Even excellent code-search UX couldn't sustain a company standalone. https://github.com/BloopAI/bloop |
| **DeepWiki** (Cognition/Devin, 2025) | Active | LLM-generated wikis/diagrams per repo; navigation by concept. Generated artifacts go stale and can be wrong — a deterministic live tree is the complement, not the competitor. https://deepwiki.com |

### Browser-based editors

- **github.dev / vscode.dev:** TS language service in a Web Worker (partial-mode IntelliSense, no automatic type acquisition); most other languages syntax-only. Shows both that real client-side code intel works and where the ceiling is. https://code.visualstudio.com/blogs/2021/10/20/vscode-dev
- **StackBlitz WebContainers:** real Node (and thus real tsserver) via WASM in the tab — full project intelligence offline. Proof that full-fidelity in-browser analysis is solved for the JS ecosystem. https://blog.stackblitz.com/posts/introducing-webcontainers/
- **CodeSandbox:** thin client + cloud microVMs — the server-index alternative architecture.
- **None of them go beyond file tree + outline + LSP jumps. Browser-based graph navigation is unclaimed territory.**

### React DevTools — prior art for "component as root"

Live **component tree** (not file tree) as primary navigation: search, inspect, jump-to-source. Two idioms map directly onto our design: **"Rendered by" / Owners Tree** (double-click re-roots the view at a component) and the Profiler flame chart (a runtime execution tree of renders). Millions of devs already navigate by *logical unit* daily in DevTools, then suffer the file tree in their editor — demand for component-rooted navigation inside the editor is validated. Tech note: it's powered by framework runtime introspection (fiber tree hook), not parsing — a per-framework integration we can add for component trees.

---

## Part II — Dependency & import graph tooling

### JS/TS module-graph CLIs

| Tool | Graph | Viz | Perf / status |
|---|---|---|---|
| **madge** | File-level (precinct + filing-cabinet); cycles, orphans | DOT/static images (needs Graphviz) | Full rescan, no cache/watch; dormant ~2yrs yet ~2.3M weekly downloads. MIT. https://github.com/pahen/madge |
| **dependency-cruiser** | File-level; resolves via enhanced-resolve (webpack aliases, tsconfig paths); validates edges against package.json | DOT, Mermaid, interactive HTML; signature feature: **declarative dependency rules in CI** | Most robust; opt-in cache; not built for live use. Very active. MIT. https://github.com/sverweij/dependency-cruiser |
| **Skott** | File-level + rich metadata; **graph as API** (traversal, cycles, diffing) | Embedded interactive web UI; **watch mode** (closest existing "live" import tree) | ~7x faster than madge; experimental incremental mode. Active. MIT. https://github.com/antoine-coulon/skott |
| **dep-tree** | File-level, multi-language (Go-based) | **Keyboard-navigable terminal tree rooted at an entry file** (tree navigation, not diagram!) + 3D browser view | Active. MIT. https://github.com/gabotechs/dep-tree |

### Monorepo graphs

- **Nx project graph:** the gold-standard interactive visualizer (focus, proximity, affected-by-change, edge inspection) — and the **Nx Daemon**: a background process that watches files and **preemptively, incrementally recomputes the graph in memory**; queries return near-instantly. *This daemon architecture is exactly the pattern a live editor tree needs.* https://nx.dev/docs/concepts/nx-daemon
- **Turborepo:** package + task graph, static Graphviz output, weaker UX. **Rush/Lage:** no visualizer at all.

### Bundler module graphs — reusable live?

- **Vite dev-server `moduleGraph` / Environment API:** the only mainstream graph that is *already live* (it powers HMR) — but lazily populated (only modules the browser requested) and post-transform. **Use as a truth oracle for "actually loaded", not as the whole-repo tree.** https://vite.dev/guide/api-environment-instances
- **Rollup `getModuleInfo` / rollup-plugin-visualizer, webpack stats / bundle-analyzer / Statoscope, esbuild metafile:** resolved ground truth, but build-time snapshots — stale on edit. esbuild's metafile is cheap enough to regenerate often.
- **Rolldown** (1.0 May 2026, default in Vite 8): Rust-speed Rollup-compatible graph + **module-level persistent caching** — the most promising bundler-side substrate to subscribe to. https://github.com/rolldown/rolldown
- **Verdict:** own an editor-side incremental graph; *reconcile* against the bundler/dev-server graph when one is running.

### Fast extraction & resolution primitives

| Primitive | Role | Perf |
|---|---|---|
| **es-module-lexer** | Import/export spans without full parse (4KiB) | ~5ms for 720KB Angular 1 vs >100ms for Acorn; used by Vite. https://github.com/guybedford/es-module-lexer |
| **cjs-module-lexer** | Same for CJS (used by Node itself) | comparable |
| **oxc parser** | Full AST when export names / re-export chains needed | fastest JS/TS parser family. https://oxc.rs |
| **oxc-resolver** | Node ESM+CJS resolution: exports maps, tsconfig paths, PnP; WASM builds | **~28x faster than enhanced-resolve**. https://github.com/oxc-project/oxc-resolver |

*Lexer for edges + Rust resolver for targets is the consensus modern stack (what Vite/Rolldown converged on).*

### Symbol → package mapping & the barrel-file pain

- Mapping an imported symbol to its owning package requires walking: specifier → **package.json `exports` map** (order-significant conditions: `types`/`import`/`require`/`default`) → actual file; the `types` path can diverge from the runtime path. Specs: https://nodejs.org/api/packages.html · https://www.typescriptlang.org/docs/handbook/modules/reference.html. **No mainstream tool surfaces this chain — resolvers compute it and throw it away.**
- Barrel files / `export *` chains hide symbol origin (TS auto-import even prefers barrel paths — microsoft/TypeScript#51418). Real cost: a Next.js app went from 11k loaded modules to ~3.5k (-68%) by removing barrels ([TkDodo](https://tkdodo.eu/blog/please-stop-using-barrel-files)). Tools exist to *delete* barrels (unbarrelify, lint rules) — **none to navigate them.**
- **knip** (https://knip.dev) is the strongest symbol-level prior art: whole-repo export-usage reachability graph (files + symbols + npm deps) for dead-code detection — proves symbol-level analysis is feasible, but it's a batch CLI with no tree UI.

### IDE features today

- **WebStorm Module Dependency Diagram:** recursive import diagram of a file/folder — a *diagram*, cluttered at scale, Ultimate-only.
- **Import Cost (Wix):** beloved inline per-import bundle size — per-statement granularity exists and is wanted.
- **Nx Console:** the Nx graph embedded in VS Code/IntelliJ — closest existing "graph as IDE panel", but project-level only.

### Non-JS patterns (they all converge)

`cargo tree` (with `-i` inverted "why" trees, feature-aware) · `go mod graph` (raw edges, third-party viz) · `pipdeptree` (installed dists, `-r` reverse). **Common pattern: package-level only, terminal tree as primary UX, reverse/"why" queries first-class, zero linkage to source symbols.** The tree — not the node-and-edge diagram — is what developers actually use daily.

---

## Lessons for our vision

**Patterns that worked**
1. **Passive, cursor-following relation views** (Source Insight, Zed outline, React DevTools sync) — zero invocation cost is the biggest adoption lever.
2. **Re-rootable trees with incremental expansion** (React DevTools Owners Tree, Chartographer, Sourcetrail re-centering); never render the whole graph.
3. **Tiered precision with graceful degradation** (Sourcegraph) — approximate instantly, upgrade in place.
4. **Piggybacking on commodity analysis** (Crabviz/Chartographer on LSP; Zed on tree-sitter). Nobody who built per-language indexers survived without enterprise compliance pricing.
5. **Runtime traces as a separate honest mode** (AppMap, VS Code debugger maps, React Profiler) — static = could happen; traces = did happen; show both, never conflate.

**What killed the failures**
- Per-language indexer maintenance with no funding (Sourcetrail).
- Episodic use vs subscription pricing — comprehension tools get opened, then closed (Sourcetrail, CodeSee, Codemap.app). Navigation must live in the daily editing loop.
- Standalone-viewer syndrome — a separate app that can't edit loses to a worse view one keystroke away.
- Breaking the editing surface itself (Haystack's canvas).
- Premium-gating a habit-forming feature (VS Enterprise Code Map).

**The open gap**
No modern fast editor ships a navigation panel whose modes are **file tree / symbol-rooted call tree / dependency tree as peers** — always-on, cursor-synced, built on commodity analysis. Every piece is individually proven: Source Insight (passive relation pane), LSP/JetBrains (the data exists on demand), Crabviz (language-agnostic LSP graphs), AppMap (execution trees), React DevTools (logical-unit-rooted navigation), Zed (the performance substrate), Nx (the live daemon), `pnpm why`/`cargo tree` (the reverse-tree UX). What's missing is integration as a **first-class panel mode in the primary editor** — with no new indexers to maintain, removing exactly the burden that killed the category's best-loved tool. On the dependency side specifically, nothing offers the unified drill-down *function → file → re-export chain → package → version*, nothing is truly live, and the resolution trace that answers "where does this symbol actually come from" is computed and discarded by every build tool today.
