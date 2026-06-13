# User Stories — CAD Repo / PR Viewer

> Part of [README.md](README.md). Personas: **Riley** (senior dev reviewing AI-agent PRs), **Sam** (new team member onboarding), **Lena** (tech lead watching codebase health), **Dev** (us — internal/CI consumer).
> Priorities: **[M]** must (v1) · **[S]** should (v1 if time) · **[C]** could (post-v1). Sized in team-sprint fractions (T-shirt).

## E1 — Foundation

| # | Story | AC | Size |
|---|---|---|---|
| 1.1 [M] | As Dev, I want a Vite+React+TS strict scaffold with Biome/Vitest/Playwright CI so that every PR is gated on lint, types, tests, and perf budget. | CI green on empty app; preview deploy per PR; budget test scaffolding runs (even if trivially passing). | S |
| 1.2 [M] | As Dev, I want the synthetic 10k-file fixture repo generator so that perf work has a stable target from day one. | Deterministic generator script; checked-in small/medium fixtures; used by CI perf job. | S |

## E2 — Repo ingestion

| # | Story | AC | Size |
|---|---|---|---|
| 2.1 [M] | As Riley, I want to paste a GitHub repo URL (+ PAT if private) and see it load so that setup is under a minute. | URL validation; PAT stored locally only; clear scopes doc; error states (404/403/rate-limit) human-readable. | M |
| 2.2 [M] | As Riley, I want repo tree + file sizes + languages fetched and cached so that reloads are instant. | GraphQL batched tree; IndexedDB cache keyed by sha+ETag; cold 3k-file repo < 5s, warm < 1s. | M |
| 2.3 [M] | As Sam, I want a zero-auth demo mode on pre-indexed public repos so that my first touch needs no token. | ≥ 3 showcase repos load with no auth; "demo" banner. | S |
| 2.4 [S] | As Lena, I want LOC per file from git stats (not full parsing) so that heights are correct even for unparsed files. | numstat/sampling strategy documented; deviation vs true LOC < 10% on fixtures. | S |

## E3 — Scene & layout (the board)

| # | Story | AC | Size |
|---|---|---|---|
| 3.1 [M] | As Riley, I want directories as labeled board regions and files as prisms (height = LOC) so that the repo reads like a CAD assembly. | Glossary-conformant: silkscreen regions, graphite prisms, gridded baseplate; region labels always visible. | L |
| 3.2 [M] | As Riley, I want a stable layout that never moves a file between views/sessions so that I build a mental map. | Determinism test (same input ⇒ identical positions); drift metric = 0 in CI across history scrubs. | L |
| 3.3 [M] | As Riley, I want orthographic CAD camera with pan/zoom/orbit + `F` fit-selection + bookmarks (1–9) so that navigation is keyboard-fast. | 60fps orbit on 10k fixture; `F`/bookmark/`Esc` per spec; perspective toggle. | M |
| 3.4 [M] | As Riley, I want hover/select highlighting via GPU picking so that pointing at 10k shapes stays instant. | Hover latency ≤ 1 frame; selection shell glyph; no CPU raycasting. | M |
| 3.5 [M] | As Sam, I want file labels to appear by proximity/importance (top-N) so that the scene stays legible at every zoom. | troika labels; DOI ranking (zoom × size × recency); no overlap at default zooms. | M |
| 3.6 [S] | As Lena, I want language/recency as subtle prism tinting (toggle) so that I can read composition at a glance. | Two color modes; legend updates; colorblind-safe (Okabe-Ito). | S |
| 3.7 [M] | As Sam, I want **boring mode** (`B`): the same data as a virtualized tree/list so that every visual fact is also a row. | Tree with columns (LOC, language, last commit, PR status); selection syncs both ways with the scene. | M |

## E4 — ScreenCards & analysis

| # | Story | AC | Size |
|---|---|---|---|
| 4.1 [M] | As Riley, I want a ScreenCard on file hover (path, size, language, last commit, authors) so that identification needs no click. | Card ≤ 50ms after hover; anchored, never occludes the hovered shape; Esc/move dismisses. | M |
| 4.2 [M] | As Riley, I want the card to list the file's **functions with kind glyphs** (component/hook/handler/generator/factory; async/exported flags) so that I see structure without opening the file. | tree-sitter worker extraction for ts/tsx/js/jsx; kind detection per [glossary](../visual-spec-react-express/07-cad-glossary-frontend.md) detection rules; golden-file tests. | L |
| 4.3 [M] | As Riley, I want to hover a function row for signature + imports-touched + span so that hover depth goes one level further. | Sub-hover within card; jump-to-GitHub-line link. | S |
| 4.4 [M] | As Sam, I want click → read-only source view (or GitHub deep link) so that the map always reaches the code. | Modal source view with function spans highlighted; `O` opens GitHub at line. | M |
| 4.5 [S] | As Riley, I want the pure-function heuristic flagged honestly (e.g., "pure (heuristic)") so that I never over-trust the glyphs. | Uncertainty wording on card; heuristic documented; toggle to hide heuristic flags. | S |
| 4.6 [S] | As Dev, I want lazy analysis prioritized by viewport/hover/PR-touched so that big repos don't parse the world. | Priority queue in worker; cache hit rate visible in debug HUD. | M |

## E5 — Commit time travel

| # | Story | AC | Size |
|---|---|---|---|
| 5.1 [M] | As Lena, I want a timeline scrubber over the loaded history window so that I can move through time by dragging. | Window default 300 commits/18mo; scrub step ≤ 8ms; window bounds visible in UI. | L |
| 5.2 [M] | As Lena, I want shapes to appear/grow/shrink/ghost as I scrub — never move — so that growth is watchable and the map persists. | Tween 150ms; deleted = ghost footprint; drift test passes across full window. | M |
| 5.3 [M] | As Sam, I want a per-commit summary card (author, message, files, ±LOC) synced to the scrubber so that time has labels. | Card updates on step; click file name in card → camera focuses its lot. | S |
| 5.4 [M] | As Sam, I want play/pause animation (commits/sec adjustable) so that I can watch the repo's story like a replay. | Play ≥ 5 commits/sec without frame drops; sound off by default. | S |
| 5.5 [S] | As Lena, I want jump-to-commit (sha/search) and "when did this file appear?" so that time travel is queryable, not just scrubbable. | Search over messages/paths; file context-menu → "first/last change" jumps. | M |
| 5.6 [C] | As Lena, I want a CLI indexer producing `history.json` for huge repos so that the API window limit isn't the ceiling. | Node script in repo; documented; viewer accepts uploaded index. | M |

## E6 — PR viewer

| # | Story | AC | Size |
|---|---|---|---|
| 6.1 [M] | As Riley, I want to pick an open PR and see changed files glow (add/mod/del) on the board so that the change's *shape* is the first thing I see. | PR list panel; glow per status (green/yellow/red per grammar); base/head toggle. | M |
| 6.2 [M] | As Riley, I want a **Walkthrough**: camera tours the changed shapes in dependency order with the card open per stop so that review has a guided path. | Topo-order over import graph (fallback path order); next/prev keys; progress indicator; ≤ 1 stop per file. | L |
| 6.3 [M] | As Riley, I want **Blast radius**: 1-hop import neighbors of the diff edge-lit so that I see what the PR *can* affect beyond its diff. | Toggle; neighbor count badge; honest label "import-graph distance 1" (no call-graph claims in v1). | M |
| 6.4 [M] | As Riley, I want diff stats on each changed file's card (±LOC, status, functions touched) so that triage happens on the card. | Functions-touched = changed-line ∩ function spans; link to GitHub diff. | M |
| 6.5 [S] | As Lena, I want PR-vs-time-travel integration: scrub the PR's commits so that multi-commit PRs replay like history. | Scrubber scopes to PR commits in PR mode. | S |
| 6.6 [C] | As Riley, I want a shareable URL of scene+PR+camera state so that I can point a teammate at exactly what I see. | URL encodes repo/PR/camera/selection; layout determinism guarantees identical view. | M |

## E7 — Import traces (the first underground slice)

| # | Story | AC | Size |
|---|---|---|---|
| 7.1 [M] | As Riley, I want an import-trace toggle (orange, lower-layer ghosting) for the selection so that "what does this file import / who imports it" is one keypress. | es-module-lexer edges; orthogonal routing v1 = simple L-runs; selection-scoped (never all edges). | M |
| 7.2 [S] | As Lena, I want package imports grouped at the board edge (off-board modules with name@version) so that external deps are visible territory. | Edge modules from package.json; trace terminates at module plaque. | M |
| 7.3 [C] | As Lena, I want circular-import loops highlighted so that the classic smell is a geographic fact. | Cycle detection on file graph; loop edge-lit + listed in boring mode. | S |

## E8 — Polish, performance, launch

| # | Story | AC | Size |
|---|---|---|---|
| 8.1 [M] | As Dev, I want the perf budget table enforced in CI so that regressions are caught at PR time. | Playwright perf job on synthetic fixture; budgets from [01 §5](01-architecture.md). | M |
| 8.2 [M] | As Riley, I want the CAD look pass (SSAO + edge lines + materials per glossary) so that the scene reads as engineering, not game. | Visual regression baselines approved by design; ortho default. | M |
| 8.3 [M] | As Sam, I want a 60-second interactive legend/onboarding so that the grammar teaches itself. | First-run overlay; `?` reopens; covers shapes, glow, scrubber, boring mode. | S |
| 8.4 [M] | As Dev, I want the M5 usability study (5 external reviewers, think-aloud, PR-triage task) so that v1 ships with evidence, not vibes. | Protocol written by PM+design; findings doc; go/no-go on launch checklist. | M |
| 8.5 [S] | As Sam, I want keyboard-complete operation + screen-reader coverage of boring mode so that accessibility has a real floor. | All actions keyboard-reachable; boring mode is the a11y surface (ARIA tree); documented. | M |
