# Session Log — Verbinal Code (design conversation)

> Recorded: 2026-06-13 · Working dir: `/Users/szautkin/projects/cadc-code`
> A single design conversation that went from "a modern fast code editor" to a fully specified, evidence-backed product vision and a 16-week build plan for its first slice. This file is the narrative record; the artifacts it produced live in [`arc-dec/`](arc-dec/).

---

## How to read the output

The conversation produced a chain of documents, each building on the last. Read in order:

1. [`arc-dec/01-vision-code-editor-tree-nav.md`](arc-dec/01-vision-code-editor-tree-nav.md) — the original editor vision (3 nav modes); later reframed by doc 06.
2. [`arc-dec/02-research-existing-solutions.md`](arc-dec/02-research-existing-solutions.md) — prior-art survey (Sourcetrail, AppMap, Sourcegraph, dependency tooling…).
3. [`arc-dec/03-research-tech-stack.md`](arc-dec/03-research-tech-stack.md) — analysis tech (tree-sitter/LSP/SCIP), editor cores, tree/graph UI.
4. [`arc-dec/04-research-visualizer-and-native-vs-browser.md`](arc-dec/04-research-visualizer-and-native-vs-browser.md) — GPU visualizer landscape + the **no-wrappers → pure web** decision.
5. [`arc-dec/05-vision-execution-flow-dx.md`](arc-dec/05-vision-execution-flow-dx.md) — the execution-flow (entry→sink) mode and its DX.
6. [`arc-dec/06-problem-definition-living-software-map.md`](arc-dec/06-problem-definition-living-software-map.md) — **the keystone**: the agent-era problem (comprehension debt) and the living-map reframe.
7. [`arc-dec/07-vision-visual-grammar-strata.md`](arc-dec/07-vision-visual-grammar-strata.md) — three strata (sky/surface/underground) + building/shape vocabulary; later given a CAD skin.
8. [`arc-dec/visual-spec-react-express/`](arc-dec/visual-spec-react-express/) — the grammar applied to a React+Express+Mongoose stack (semantic files 01–06; **CAD glossaries 07–09**).
9. [`arc-dec/plan-repo-pr-viewer/`](arc-dec/plan-repo-pr-viewer/) — the execution plan for the first product (CAD repo/PR viewer): architecture, user stories, team & roles.

---

## The conversation, turn by turn

### 1. Opening request — a modern fast code editor with a multi-mode nav panel
User asked for a vision in the `arc-dec` folder: a fast code editor whose tree-nav panel has **multiple modes** — (a) disk file tree, (b) a component/function-rooted **code execution tree** (call flow), (c) a **dependency/import tree** linking each function/file to its library/package — plus research of existing solutions and a native-vs-browser tech stack. Keyword: *ultrathink*.

Four parallel research agents ran (existing solutions; analysis tech; dependency tooling; editor/UI stack). Produced docs **01–03**.
**Key findings:** every comprehension tool that built its own per-language indexers died (Sourcetrail); ride commodity infra (tree-sitter + LSP + SCIP) instead; the dependency tree is cheap/syntactic, the execution tree is a precision spectrum. Initial stack recommendation: **Tauri 2 hybrid** with a shared web frontend.

### 2. Refinement — GPU visualizer + index + native macOS or browser, **no wrappers**
User: the nav has **three** modes; the left panel should be a **three.js-class GPU visualizer** that expands to fullscreen and back; the right panel is the code workspace; index functions and variables; and decide **pure native macOS vs browser — no wrappers**.

Two research agents (GPU graph viz; pure-native-macOS path). Produced doc **04**; revised doc **01** to rev 2.
**Decision: pure web app (installable PWA), Chromium-first.** Rationale: the visualizer has *no native home* (SceneKit deprecated WWDC25, RealityKit is AR-shaped, no native three.js equivalent — verified); the Swift text stack is shaky (TextKit 2); effort asymmetry is ~10× (web 1–3 eng × 3–6 mo vs Swift 3–5 × 18–30 mo). A PWA isn't a wrapper. If native ever becomes mandatory, **Rust + wgpu** is the only portable route. Visualizer stack: **cosmos.gl** (475k-node GPU layout) + three.js WebGPU/TSL + custom WebGL icicles + troika.

### 3. Deep-dive — the execution-flow mode (entry → output)
User: explore the execution hierarchy flow tree (input flows from main functions to final output); how to visualize small vs large codebases; what exists; aiming for new DX.

Two research agents (flow-DX tools; flow viz idioms + academic evidence). Produced doc **05**.
**Reframe:** it's not a call hierarchy, it's an **entry→sink flow** (two anchored ends) with a first-class **sink inventory**. Strongest-evidenced idea in the vision: reachability questions asked ~9×/day (LaToza); REACHER 5× faster; Whyline 8× faster. Nobody ships general entry→sink exploration. Design: default to one highlighted path, real payloads on edges, visible edge confidence, both directions, AI-serializable. Visualize: small = whole-program layered DAG/sequence; large = path-focused chops + TF-Graph-style super-nodes + RE-tool proximity views.

### 4. The big reframe — keep humans oriented in the agent era; the "living map"
User: the goal is to keep up with **AI agents building code** while developers still understand it — a bird's-eye view; represent the software as a **village/RTS (Age of Empires)** with tiers, real-time growth, zoom from overview to a function. *ultrathink*.

Two research agents (agent-era comprehension evidence + supervision tooling; RTS UX + software-city evolution + tier detection). Produced doc **06** (keystone); annotated doc 01.
**Problem defined:** developers have lost **situational awareness** (Endsley's 3 levels) over their own codebases. Evidence: METR 19% slowdown (devs believed +20%); GitClear refactoring collapse; Faros +154% PR size / flat delivery; SO2025 66% fixing "almost-right" AI code; "comprehension debt" (Osmani). Every agent-supervision tool shows *a list of conversations*, never *the territory*. **Thesis:** a live, spatially stable, zoomable map; agents visible in place; **fog of war = comprehension debt rendered**; RTS attention grammar (minimap, jump-to-event, idle-agent key); the **Morning Briefing** replay. Hard constraints: layout must never move (EvoStreets append-only); command-and-control grammar only (no combat kitsch); the grep test.

### 5. The visual world model — three strata
User: not a one-to-one city/RTS; nodes are growing 3D elements; define a **convention** for what a function is and how different function kinds look (borrowing from pseudocode/UML realms); **connections = call flows**; **underground = imports/exports/constants** (utilities); **sky/heaven = externals** (events, calls, user input — sources and sinks).

One research agent (notation conventions: ISO 5807, UML, Unreal Blueprint, Scratch, glyph science, city-builder strata, APWA). Produced doc **07**.
**The three-strata world model (verified novel):** sky = runtime boundary, surface = behavior, underground = static structure. Function archetypes borrowed from **Unreal Blueprint** (red=event, green=pure, blue=impure, clock=async) + **Scratch** (hat = entry point) + ISO/UML survivors. **Underground = APWA utility color code** remapped (orange=imports, blue=constants, yellow=secrets, green=logging, purple=cache). Confirmed novel: strata semantics, function-archetype-as-form, the APWA→code remapping.

### 6. Apply to a concrete stack
User: apply to React + React Router + TypeScript + Express + Mongoose; visualize components/types/interfaces, group by routes, middleware, context, store; ground/underground/heaven; separate folder.

Produced [`arc-dec/visual-spec-react-express/`](arc-dec/visual-spec-react-express/) (semantic files 01–06).
**Model:** two cities, one sky (HTTP arcs at runtime), one bedrock (shared TS types). Group by routes (neighborhoods ↔ gate quarters, mirrored). Middleware = checkpoints on the road; context = water tower + service zone (dry tap = missing provider); store = reservoir; the three-way contract (TS↔zod↔Mongoose) = one slab, drift = cracked slab. Login flow traced end-to-end as the demo scenario.

### 7. Aesthetic correction — CAD, not city
User: not goofy/city — the **look should be CAD**, not a literal city. Build a **glossary** of geometric 3D shapes per stack element (frontend first: function→prism, pure function→clear prism…), then backend by library, plus **edges/connectors**.

Produced CAD glossaries **07 (frontend), 08 (backend), 09 (connectors+rendering)** in the spec folder; annotated doc 07 and the folder README.
**Skin:** clean machined primitives (PCB/EDA + P&ID precedent). Function = blue prism; pure = clear glass prism; event = conical-cap prism; component = faceplate panel; state = accumulator cylinders; store = accumulator skid; routes = PCB board regions; types = datum plates; strata = PCB layers via clipping-plane section views; fog = wireframe "draft" state. Backend by library (express = backplane + edge connectors; mongoose = driver modules + DB cylinder; zod/jwt/bcrypt/winston/dotenv/bullmq shapes). Connectors = orthogonally-routed traces, vias, keyed harnesses; rendering = three.js WebGPU + InstancedMesh per class + libavoid-js routing.

### 8. Execution plan — first product
User: build the plan — a **three.js repo/PR viewer**, commit time travel, ScreenCards on files / functions on hover; TypeScript + React + Vite + three.js; development plan with user stories; define a team and roles. *ultrathink*.

Produced [`arc-dec/plan-repo-pr-viewer/`](arc-dec/plan-repo-pr-viewer/) (README + architecture + user stories + team/roles).
**Product (codename Drydock):** read-only GitHub repo/PR viewer in CAD geometry — the board, ScreenCards, commit time travel (zero layout drift), PR viewer (diff glow + walkthrough + blast radius). Stack: Vite + React 19 + r3f/three.js + web-tree-sitter worker + Octokit. Two load-bearing decisions: layout computed once over the union of all historical files then frozen; history as keyframes+deltas. Team: 5.0 FTE (TL/architect, **GX graphics engineer — key hire**, FE, DX data/analysis, 0.5 design, 0.5 PM). 16 weeks, 6 milestones, perf budgets as CI gates, dogfood from M2, ships with a 5-reviewer usability study.

### 9. This step — persist & publish
User: store the session/conversation as an md file; commit everything; push to `git@github.com:szautkin/verbinal-code.git`. (Model switched to Opus 4.8.)

---

## Decisions ledger (the load-bearing calls)

| # | Decision | Where |
|---|---|---|
| 1 | Three peer nav modes: disk / execution / dependency | 01 |
| 2 | Zero custom language indexers — ride tree-sitter + LSP + SCIP | 02, 03 |
| 3 | Pure web PWA (Chromium-first), **not** native and **not** a wrapper; wgpu/Rust as the only future-native path | 04 |
| 4 | Execution mode = entry→sink flow with a sink inventory, path-first, confidence-styled, AI-serializable | 05 |
| 5 | The real problem is **situational awareness / comprehension debt** in the agent era | 06 |
| 6 | Living map: agents visible in place; fog of war = comprehension debt; layout must never move | 06 |
| 7 | Three strata: sky=runtime / surface=behavior / underground=static | 07 |
| 8 | Visual grammar borrowed from Blueprint+Scratch+UML+ISO+APWA; ≤6 shapes, ≤8 hues, redundant shape+hue | 07 |
| 9 | Aesthetic = **CAD/engineering**, not literal city | 07, spec 07–09 |
| 10 | First product = read-only CAD repo/PR viewer; layout frozen over history union; keyframe+delta time travel | plan |
| 11 | Team 5.0 FTE; graphics engineer is the key hire; perf budgets are CI gates | plan/03 |

## Open threads (carried forward)
- Read-tracking granularity & privacy for fog of war (06).
- Multi-worktree / per-branch rendering for parallel agents (06).
- libavoid-js throughput at thousands of nets; grid-A* fallback (spec 09).
- GitHub history API cost; CLI indexer for big repos (plan/01).
- Function-level *shapes* (vs card rows) deferred past viewer v1 (plan).
