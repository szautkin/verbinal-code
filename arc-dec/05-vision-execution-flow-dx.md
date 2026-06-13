# Vision Deep-Dive: The Execution Flow Mode — Entry → Sink as a New DevExperience

> Status: Draft · Date: 2026-06-12 · Deepens Mode 2 of [01-vision-code-editor-tree-nav.md](01-vision-code-editor-tree-nav.md)
> Research base: two web-research sweeps (flow-DX tools landscape; visualization idioms & academic evidence), 2026-06-12. Sources inline.

## 1. Reframing: it's not a call hierarchy, it's an entry→sink flow

"Input flows from the main functions to the final output" describes something **no current tool models**: a flow with **two anchored ends**.

- **Entries** — `main()`, HTTP route handlers, event handlers, CLI commands, cron jobs, message consumers, test cases. Auto-detectable from conventions: `package.json` `main`/`bin`/`exports`/`scripts`, framework routes (Next.js, Express registrations), serverless configs (SAM/CloudFormation triggers), test files — exactly the catalog [Knip](https://knip.dev/explanations/entry-files) already mines for dead-code analysis.
- **Sinks** — where the flow *terminates as an effect*: return/response (`res.send`), DB writes, network calls (`fetch`), filesystem, DOM mutations, console, process exit, emitted events. Detectable as known-API call sites (tree-sitter/LSP), the way serverless call-graph research treats services as first-class nodes ([Obetz et al., HotCloud '19](https://www.usenix.org/system/files/hotcloud19-paper-obetz.pdf)).
- **The flow** — everything between: the *chop* (program-slicing term for the subgraph of paths from A to B).

A plain call hierarchy answers "what does this call?" The flow mode answers the question developers actually ask: **"how does this input become that output?"** — and its inverse, **"why is this output what it is?"**

**A sink inventory is itself a killer feature nobody ships:** select an entry point → see the enumerated, filterable list of every terminal effect it can produce ("this route can: write `users` table, call Stripe, emit `user.created`, log PII"). Today sinks are implicit everywhere (a span, a taint rule); making them first-class is new.

## 2. The evidence (this is the best-validated idea in the whole vision)

| Finding | Study | Effect | Quality |
|---|---|---|---|
| Developers ask reachability questions constantly and find them hard | LaToza & Myers, [ICSE 2010](https://dl.acm.org/doi/10.1145/1806799.1806829) (N=460 professionals) | **~9+ times/day; 82% rate some hard to answer** | High |
| Path-search beats call-hierarchy traversal | [REACHER](https://www.cs.cmu.edu/~NatProg/papers/Paper3_LaTozaAndMyers_paper.pdf) (VL/HCC 2011) | **>5x success rate, less time** vs Eclipse | High (controlled) |
| Output-anchored "why did this happen?" questions | [Whyline](https://www.cs.cmu.edu/~NatProg/whyline.html) (Ko & Myers) | **~8x faster debugging, +40% tasks completed; novices 2x faster than experts without it** | High |
| Trace visualization aids comprehension | [EXTRAVIS controlled experiment](https://www.researchgate.net/publication/224128617) (N=34) | **−22% time, +43% correctness** | High |
| Persistent caller/callee panes beat the more complete Call Hierarchy dialog | [Stacksplorer](https://hci.rwth-aachen.de/stacksplorer) (UIST'11), [Blaze](https://hci.rwth-aachen.de/blaze) (ICSE'12), CHI'13 follow-up | Significantly faster + more correct; **Call Hierarchy showed no benefit** | High |
| Call-path bubbles reduce navigation cost | [Code Bubbles](https://cs.brown.edu/~spr/codebubbles/CHI-final.pdf) (CHI'10); [Debugger Canvas](https://www.microsoft.com/en-us/research/project/debugger-canvas/) industrial paper | Significant; verdict: ship it **"as a mode in the existing UX, not a replacement"** | Med-high |
| Always-on runtime call counts fix misconceptions about what runs | [Theseus](https://joelbrandt.com/publications/lieber_chi2014_always-on_programming_visualizations.pdf) (CHI'14) | Qualitative, strong | Medium |
| Distortion (fisheye) can hurt; overview+detail and zoom are safer | [Cockburn et al. review](https://worrydream.com/refs/Cockburn_2007_-_A_Review_of_Overview+Detail,_Zooming,_and_Focus+Context_Interfaces.pdf) | Mixed across experiments | High (review) |
| DOI-driven trees scale interactively | [DOITrees Revisited](http://jheer.org/publications/2004-DOITree-AVI.pdf) (AVI'04) | ~1M nodes | Med-high |

The pattern across 15 years of research: tools that made **paths** persistent, adjacent, and output-anchored produced 5–8x measured wins — and none shipped in a mainstream editor. The algorithms aren't the gap; the **presentation inside the daily editor** is.

## 3. What we have currently (and why each falls short)

| Category | Tools | What they give | Why it falls short |
|---|---|---|---|
| Call hierarchy | JetBrains/VS Code (LSP) | lazy caller/callee trees | modal dialog, one hop at a time, no sinks, no values — the exact UX the studies beat |
| Profilers / flame charts | Chrome DevTools, speedscope, React Profiler | runtime call trees, width=time; DevTools added insights-pointing-into-trace, zoom breadcrumbs, hide-function pruning | time-oriented, weak link back to source, requires a run, no static map |
| Distributed tracing | Jaeger (now with **critical-path overlay**, default-on), Perfetto (SQL over traces), Tempo (TraceQL) | span waterfalls — a grammar devs already read fluently | service-level, not function-level; async causality broken even in the spec ([OTel #4079](https://github.com/open-telemetry/opentelemetry-specification/issues/4079)) |
| Security taint paths | CodeQL path queries, Semgrep taint, Joern | source→sink paths as **clickable step lists** (SARIF standardized it) | fires only for predefined vulnerability rules — no exploratory "show me all flows from here" |
| Runtime values in editor | Wallaby/Quokka/Console Ninja | values inline next to the producing line — the gold-standard micro-DX | per-line, no flow structure; paid/closed; niche |
| Time-travel / omniscient | rr, Undo (1.5–5x overhead), **Pernosco** (click a value → backward dataflow provenance, across processes), WinDbg TTD | the recording problem is solved | interrogation UX still debugger-shaped; Linux/systems niche; **Replay.io for JS pivoted away 2024** (devs "satisfied enough" with existing tools → repackaged as AI evidence, Nut.new) |
| Runtime maps | AppMap | per-request trace → sequence diagram + flame graph in IDE | recording-agent setup friction; side-panel, not code-anchored; pivoted toward AI (Navie) |
| Static slicing in editor | [Flowistry](https://github.com/willcrichton/flowistry) (Rust) | **fade-the-irrelevant**: cursor on a variable → unrelated code dims. Brilliant, zero-new-UI grammar | intra-function only; over-approximation erodes trust; alpha research vehicle |
| Framework state viz | XState/Stately, Redux DevTools, n8n/Node-RED | n8n's most-loved feature: **the exact JSON in/out of every node, pin it, re-run one node** | framework-bound, not general code |
| Reactive notebooks | Pluto.jl, Observable | proof that **syntax-level static analysis builds a dataflow DAG users trust on every keystroke** | notebook-only granularity |

**Gaps nobody fills:** (1) general entry→sink exploration for arbitrary code; (2) static+runtime fusion at function granularity in the editor; (3) a first-class sink inventory; (4) async causality; (5) frontend→HTTP→backend→DB stitched back to clickable source; (6) visual trust signaling (provable vs heuristic vs runtime-confirmed edge).

## 4. The DX concept: Flow mode

**The primary object is a path, not a graph.** Interaction walkthrough:

1. **Pick an entry** — the panel lists auto-detected entries grouped by kind (routes, CLI, events, tests), searchable; or the cursor's enclosing function becomes a provisional entry.
2. **See the flow map** — entry at top, **sinks pinned at the bottom edge** (the flow has a floor), the chop in between, laid out top→bottom (ELK layered). Default view = **one highlighted path** (critical/hot path if runtime data exists; shortest meaningful path otherwise), everything else dimmed-but-present. Subtraction is the product; completeness is the enemy (Flowistry, Jaeger critical path, Chrome pruning, Blaze one-path-at-a-time all converge here).
3. **Ask the two questions:**
   - *Forward:* "what can this entry reach?" → fan-out to the sink inventory.
   - *Backward (Whyline direction):* click a sink — "why/when does this DB write happen?" → the paths and conditions that lead to it.
   - *Between:* type a chop query — `from handleCheckout to fetch` — REACHER-style, with call order encoded top-to-bottom and "N more callers" badges for lazy expansion.
4. **Values on the edges** — with one recorded run (test, dev-server request), every hop carries a real example payload (`{userId: 42, …}`), n8n/Wallaby-style. A static arrow `handler → db.save` is 10x more useful labeled with what actually flowed through it.
5. **Confidence is visible** — solid edge = type-checker-proven; dashed = heuristic (dynamic dispatch); glowing = observed at runtime with counts/timing. Static gives the map; runtime gives the truth; never conflated (the AppMap lesson), and trust-signaling is precisely what kept Flowistry-class slicing from breaking out.
6. **In the editor, not beside it** — Flow mode also drives the code workspace: irrelevant code **fades** (Flowistry grammar), gutter shows call counts (Theseus), and the flow map is the left-panel visualizer expanding to fullscreen for the big picture. Debugger Canvas's industrial verdict, verbatim: "best implemented as a mode in the existing user experience rather than a replacement."
7. **Dual-readable** — every flow answer serializes (SARIF-like step lists / structured root-cause explanations) so AI agents can consume the same model. Replay.io's pivot, AppMap's Navie, and Wallaby's "AI-ready" repositioning all point here: structured runtime-flow evidence is exactly the context coding agents lack. Humans get the picture; agents get the JSON.

## 5. How to visualize: small vs large codebase

### Small (≤ ~300 functions — the whole program fits)

| Zoom | Idiom | Evidence |
|---|---|---|
| System | **Whole-program layered DAG** (ELK), entries top → sinks bottom, light package grouping; everything visible, no aggregation needed | Sugiyama fine at this scale; sinks-as-nodes per serverless call-graph model |
| One scenario | **Sequence diagram** (package-level lifelines, loop folding — AppMap's choices) or **icicle** if a trace exists; small **Sankey** over a chop when weighted (CallFlow precedent — Sankey works *only* aggregated and acyclic) | Sequence diagrams hold up only at this scale ([systematic review](https://onlinelibrary.wiley.com/doi/10.1002/smr.1965)) |
| Function | **In-editor**: slice-fade, Projection-Box-style values, Stacksplorer-style adjacent caller/callee strips | The three strongest editor-integrated study results all live here |

Small-codebase superpower: this is where "the whole story on one screen" is honest — the flow map can *be* the primary navigation surface, almost a literate-programming view of the system.

### Large (10k–500k functions — never render the global graph)

| Zoom | Idiom | Evidence |
|---|---|---|
| System | **TensorFlow-Graph-Visualizer recipe**: namespace/module compound super-nodes, expandable, **bundled aggregate edges**, auxiliary nodes extracted from layout; default expansion chosen by **importance ranking (PageRank / profile weight) within a DOI budget** | The only clustering recipe validated at deployment scale ([VAST best paper](https://idl.uw.edu/papers/tfgraph)); DOI proven to ~1M nodes; PageRank repo-ranking is shipping practice (Aider) |
| Flow | **Path-focused, never graph-focused**: entry picker + optional sink → compute the **chop** → REACHER-style compact DAG, lazy expansion, critical-path extraction (CRISP-style) when traces exist, flame graph *of the chop* | The 5x REACHER result; reachability as the documented daily pain; CodeQL proves path-rendering as product UX |
| Function | **RE-tool idioms** (the most flow-centric UIs in existence): per-function CFG with instant text↔graph toggle (IDA spacebar), **proximity-browser** neighborhood expansion, find-paths-between-two-nodes | RE practitioners converged on bounded-canvas CFG + neighborhood expansion; one-function-at-a-time stays tractable at any codebase size |

Cross-cutting rules: width-encodes-weight (flame/Sankey) **only when weights exist**, layered DAG otherwise; overview+detail and expand/collapse, **no fisheye distortion** (Cockburn review); metro-map metaphor reserved for ≤5 curated "journey" summaries (engagement value, no scale story); sequence diagrams never beyond one scenario.

## 6. Feasibility for our TS/JS-first stack

| Piece | How | Cost |
|---|---|---|
| Entry detection | Knip-style convention catalog: package.json fields/scripts, framework route registration patterns (tree-sitter queries), test globs, serverless configs | Low — mining known conventions |
| Sink detection | Known-API call-site queries (fetch/fs/db clients/res.*/DOM/console) + user-extensible sink registry | Low |
| Static chop | Symbol index call edges (Layer 0–2 of [01 §5](01-vision-code-editor-tree-nav.md)) + reachability/chop computation in the worker-resident graph service; confidence per edge | Medium — graph algorithms on data we already have |
| Critical/hot path | `.cpuprofile` / Chrome trace ingestion (already Mode-2 plan), CRISP-style critical-path extraction | Medium |
| Values on edges | Dev-mode instrumentation: a Vite/esbuild transform inserting lightweight probes at function boundaries of *the current chop only* (bounded overhead, Wallaby-style but scoped); capture one exemplar payload per edge | Medium-high — the differentiator |
| Backward "why" | Static: backward chop from sink. Runtime: replay the recorded run's events for the selected sink (Whyline-lite — conditions on the path shown with their actual values) | High — phase it |
| Async causality | Track via async-context propagation in the probe runtime (AsyncLocalStorage); honest dashed edges where unknown | High — known-unsolved even in OTel; partial wins are still ahead of everyone |

Layout/rendering: ELK (elkjs, EPL-2.0, worker-ready, native compound-node support) for the flow DAG; custom WebGL icicle (already planned) for weighted views; d3-sankey (BSD-3) for small aggregated Sankeys; avoid PlantUML (GPL) as an engine, Mermaid for export only.

## 7. Why this is the new DevExperience

Every mainstream "execution" UX today is either **a debugger** (imperative, stepping, present-tense), **a profiler** (time-shaped, post-hoc), or **a security report** (rule-bound). The flow mode is a fourth thing: **a navigable, always-available answer to reachability questions** — the question class developers ask 9 times a day and rate as hard — fusing the static map (instant, approximate, confidence-labeled) with runtime evidence (values, counts, hot paths) in the editor panel they already live in. The research wins (5x, 8x) have been sitting unshipped for 15 years because they each needed: an editor to live in, commodity analysis to avoid the indexer trap, and a GPU canvas for scale. We now have all three.

## 8. Open questions

- Probe instrumentation overhead budget for "values on edges" — what's acceptable in dev mode (Undo's 1.5–5x is the recording ceiling; scoped-to-chop probes should be far cheaper)?
- Chop explosion in highly dynamic code (event buses, DI containers) — when do we force aggregation to module level?
- How far does the sink registry generalize across frameworks before it needs plugins?
- Does the backward-"why" runtime answer need full omniscient recording (Pernosco-class) or do scoped probes + re-run suffice for the 80% case?
- Cross-service stitching (frontend → HTTP → backend in one flow map) — OTel context propagation gives the join key; when to attempt it?
