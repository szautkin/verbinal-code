# Team & Roles — CAD Repo / PR Viewer

> Part of [README.md](README.md). Sized for the 16-week v1 plan; total ≈ 4 engineers + 0.5 design + 0.5 PM. Consistent with the pure-web effort estimate in [../04 §Part III](../04-research-visualizer-and-native-vs-browser.md).

## 1. The team (5.0 FTE)

### TL — Tech Lead / Architect (1.0 FTE)
Owns: architecture ([01](01-architecture.md)), the **layout engine** (the load-bearing component — they build it personally), scene-store/typed-array data contracts, perf budget, code review standards.
Profile: senior TS engineer with data-structure depth (graphs, spatial indexing); has shipped a performance-critical web app. Three.js familiarity helpful, not required (GX owns rendering).
First two weeks: layout determinism + lot assignment + drift metric in `core/` with tests, before any rendering exists.

### GX — 3D / Graphics Engineer (1.0 FTE)
Owns: everything inside the canvas — instancing pipeline, GPU picking, TSL materials, camera/controls, labels (troika), traces (Line2), SSAO/edge post, frame budget.
Profile: **the key specialist hire.** Shipped WebGL/three.js at scale (knows draw-call budgeting, instanced attributes, picking FBOs); portfolio over credentials. WebGPU/TSL experience a plus.
Risk note: hardest role to fill; if hiring lags, TL + a contractor cover M0–M1 (flat treemap needs no wizardry) but GX must be in seat by M1.

### FE — Frontend Product Engineer (1.0 FTE)
Owns: React shell, RepoPicker/auth flow, **ScreenCards**, TimeScrubber UI, PR panel + walkthrough UX, boring mode, TanStack Query/GitHub adapters (with DX), onboarding/legend.
Profile: strong product-minded React+TS engineer; cares about interaction latency and a11y; comfortable consuming worker APIs.

### DX — Data / Analysis Engineer (1.0 FTE)
Owns: workers — tree-sitter pipeline (function kinds per the [glossary detection rules](../visual-spec-react-express/07-cad-glossary-frontend.md)), es-module-lexer imports, **history/delta engine** (keyframes, scrub resolution), IndexedDB caching, GitHub API cost strategy, fixture generator, CLI indexer (stretch).
Profile: TS engineer who enjoys parsers/compilers/data pipelines; comfortable with WASM tooling and API budget math. Pairs closely with TL (model contracts) and FE (card data).

### DS — Product Designer (0.5 FTE)
Owns: the CAD visual language in practice (from [../07](../07-vision-visual-grammar-strata.md) + glossaries) — materials, color modes, ScreenCard layout, scrubber/walkthrough interaction design, legend/onboarding, **the no-decoration checklist** (every visual = queryable fact), visual-regression baseline approval, usability study design.
Profile: product designer with data-viz sensibility; comfortable specifying in tokens/parameters (not just mocks) since the "UI" is largely shader parameters.

### PM — Product Manager / DevRel hybrid (0.5 FTE)
Owns: backlog & scope guardianship (the [README §1](README.md) OUT-list is theirs to defend), milestone demos, showcase-repo selection, recruiting the 5 external reviewers (M5 study), launch narrative, dogfooding cadence.

**QA is a practice, not a person:** engineers own tests per [01 §7](01-architecture.md); DS+PM run exploratory passes each milestone; the perf/visual-regression CI is the regression net.

## 2. Role × epic (R = responsible, C = contributes)

| Epic | TL | GX | FE | DX | DS | PM |
|---|---|---|---|---|---|---|
| E1 Foundation | R | C | C | C | — | — |
| E2 Ingestion | C | — | C | R | — | C |
| E3 Scene & layout | R (layout) | R (render) | C | — | C | — |
| E4 ScreenCards | C | C (picking) | R (cards) | R (analysis) | R (card design) | — |
| E5 Time travel | C (model) | C (tweens) | R (scrubber UI) | R (delta engine) | C | — |
| E6 PR viewer | C | C (tour camera) | R | C (diff∩spans) | R (walkthrough UX) | C (study prep) |
| E7 Import traces | C | R (lines) | — | R (edges) | C | — |
| E8 Polish/launch | C | R (look pass) | R (a11y/onboarding) | C | R (baselines, study) | R (launch) |

## 3. Staffing curve vs milestones

| Phase | TL | GX | FE | DX | Notes |
|---|---|---|---|---|---|
| M0 (wk1–2) | layout core | scaffold canvas | scaffold app/auth | ingestion + fixtures | DS: glossary→tokens spec; PM: showcase repos |
| M1 (wk3–5) | layout ⇄ scene contract | instancing/picking/camera | boring mode + shell | LOC pipeline | first drift tests green |
| M2 (wk6–8) | review/perf | labels + hover | **ScreenCards** | **tree-sitter pipeline** | external alpha demo |
| M3 (wk9–11) | delta-model pairing | scrub tweens | scrubber + commit card | **history engine** | beta: time travel |
| M4 (wk12–14) | walkthrough ordering | tour camera + traces | PR panel/walkthrough | diff∩spans, blast radius | PR viewer complete |
| M5 (wk15–16) | hardening | **look pass** | onboarding/a11y | cache/cost tuning | study + launch |

## 4. Working agreements

- **Two-week sprints, demo on real repos every sprint** — the demo is the status report; no slide decks.
- **Dogfood from M2**: the viewer's own repo is showcase repo #1; every PR to the viewer is reviewed *in* the viewer once E6 lands (the product reviews itself).
- **Performance is a feature with a budget** ([01 §5]): a red perf CI job blocks merge exactly like a failing test.
- **Design reviews against the docs**: glossary conformance + no-decoration checklist are part of PR review for any visual change; deviations update the glossary docs first (docs are the spec).
- **Scope tribunal**: anything not in v1 scope needs PM + TL sign-off and displaces something of equal size — the 16-week clock doesn't move.
- **Definition of Done**: tests (unit/golden/visual as applicable) + budget green + boring-mode parity for any new visual fact + docs updated.

## 5. Hiring priority & fallbacks

1. **GX first** (longest lead time, least substitutable).
2. TL and DX can be one exceptional person at 1.5× duration risk — not recommended; the layout engine and history engine are parallel critical paths in M1–M3.
3. FE is the most market-available profile — hire last if sequencing is forced.
4. Contract options: the M5 look pass (SSAO/edge aesthetics) and the usability study are clean contractor/agency slices if the core team runs hot.

## 6. Post-v1 growth path (so hires know the trajectory)

v1 viewer → v1.5 (local-folder mode, shareable links, function-level shapes) → v2 begins the living-map thesis ([../06](../06-problem-definition-living-software-map.md)): agent-activity feed (Claude Code hooks), fog-of-war/draft-state, morning-briefing replay — same team shape, +1 engineer on the event/feed pipeline.
