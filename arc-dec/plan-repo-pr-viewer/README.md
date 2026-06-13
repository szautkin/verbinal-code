# Development Plan: CAD Repo / PR Viewer (codename: Drydock)

> Status: Execution plan v1 · Date: 2026-06-12
> First buildable slice of the vision ([../06](../06-problem-definition-living-software-map.md), grammar [../07](../07-vision-visual-grammar-strata.md), CAD glossaries [../visual-spec-react-express/](../visual-spec-react-express/README.md)).
> Files: [01-architecture.md](01-architecture.md) · [02-user-stories.md](02-user-stories.md) · [03-team-and-roles.md](03-team-and-roles.md)

## 1. What we are building (v1)

A **web-based, read-only repository & PR viewer** rendered as CAD geometry:

1. **Repo scene** — load a GitHub repo; directories render as board regions (silkscreen outlines), files as instanced prisms (height = LOC, per the glossary); orthographic CAD camera; stable append-only layout.
2. **ScreenCards** — hover any file shape → a floating engineering-callout card: path, size, language, last commit/authors, **functions list with kinds** (pure/async/handler/component, extracted by tree-sitter); hover a function row → signature, kind glyph, imports touched. Click → opens source view (read-only) or GitHub.
3. **Commit time travel** — a timeline scrubber; the board grows/shrinks through history with **zero layout drift** (shapes appear at pre-assigned lots, removed files become ghost footprints). Play/pause, jump-to-commit, per-commit summary card.
4. **PR viewer** — pick a PR: changed files glow (green added / yellow modified / red removed), a **guided walkthrough** tours the changes in dependency order, and a **blast-radius toggle** highlights import-graph neighbors of the diff.

**The wedge:** PR review is where the comprehension bottleneck is measured ([06 §1](../06-problem-definition-living-software-map.md): +154% PR size, +91% review time). A spatial "what does this PR actually touch" view is the smallest product that tests the core bet.

### Explicitly OUT of v1 (deferred, not dropped)

Editor/code editing · LSP/call hierarchy · live agent feeds & fog of war · underground APWA layers beyond import traces · sky anchors/HTTP arcs (needs 2 boards) · function-level *shapes* (functions live on cards in v1) · local-folder mode (M6 candidate) · multi-repo.

## 2. The 3-minute north-star demo (alignment artifact)

1. Paste `github.com/org/repo` → board assembles in < 5s (cached: < 1s).
2. Orbit/zoom; regions labeled; hover a prism → ScreenCard; hover `useAuth` in the function list → kind glyph "hook · async".
3. Drag the time scrubber back two years → watch the board grow back; pause at the commit that introduced `src/billing/` — region visibly appears.
4. Open PR #1234 → 14 shapes glow; press **Walkthrough** → camera tours changes in dependency order, card per stop; toggle **Blast radius** → 9 more shapes edge-lit via imports.
5. Press `B` → the same data as a plain tree/list ("boring mode") — the grep-test escape hatch.

## 3. Tech stack (decided)

| Concern | Choice | Note |
|---|---|---|
| Build | **Vite** (latest, Rolldown-powered) + **TypeScript strict** | |
| UI | **React 19** + **react-three-fiber v9 + drei** | render loop outside React state |
| 3D | **three.js**, TSL shaders, WebGPURenderer with **WebGL2 fallback** | per [../04](../04-research-visualizer-and-native-vs-browser.md); InstancedMesh per glyph class, GPU color-ID picking, Line2 traces, troika-three-text callouts |
| App state | zustand | scene state in typed arrays, never in React |
| Data fetching | TanStack Query + **Octokit (GraphQL + REST)** | PAT auth v1; OAuth device flow M5 |
| Analysis | **web-tree-sitter** (ts/tsx/js grammars) + **es-module-lexer** in a **Web Worker** (comlink) | no COOP/COEP needed (single-threaded WASM) — keeps hosting trivial |
| Cache | IndexedDB (content-hash keyed analysis; ETag-keyed GitHub responses) | |
| Styling | Tailwind v4 | |
| Quality | Biome (lint/format) · Vitest · Playwright (+ screenshot visual regression) | perf budget as CI gate |
| Hosting | Vercel/Netlify static + serverless proxy for GitHub tokens | |

## 4. Milestones (2-week sprints, ~16 weeks to v1)

| Milestone | Weeks | Outcome (demoable) | Epics |
|---|---|---|---|
| **M0 Skeleton** | 1–2 | Scaffold, CI, deploy preview; GitHub repo loads; ugly flat treemap of files renders | E1, E2 |
| **M1 The Board** | 3–5 | Stable layout engine + instanced prisms + regions + camera + picking; 10k files @ 60fps | E3 |
| **M2 ScreenCards (Alpha)** | 6–8 | Worker analysis pipeline; file + function hover cards; labels with LOD; **first external demo** | E4 |
| **M3 Time Travel (Beta)** | 9–11 | History pipeline (bounded), scrubber, animated growth, zero-drift verified by metric | E5 |
| **M4 PR Viewer** | 12–14 | PR selection, diff glow, walkthrough tour, blast radius; import-trace toggle | E6, E7 |
| **M5 Launch v1** | 15–16 | Perf hardening, CAD polish (AO/edge lines/ortho default), boring mode, onboarding, public demo + 5-reviewer usability study | E8 |

Dependency spine: E2 → E3 → (E4 ∥ E5) → E6. E7 (import edges) feeds E6's blast radius. Stretch (post-v1): local-folder mode via isomorphic-git, shareable scene-state URLs, function-level shapes, the optional CLI indexer for huge histories.

## 5. Success metrics (v1 exit criteria)

- **Perf:** 10k-file repo at 60fps orbit (mid-range laptop); hover-to-card < 50ms; cold load < 5s for a 3k-file repo; scrub through 200 commits without frame drops > 1.
- **Stability:** layout location-drift = 0 across any commit range (automated test, Vernier metric).
- **Utility (qualitative):** 5 external reviewers complete "describe what this PR touches and what it risks" faster/with more confidence than with the GitHub files tab (think-aloud study, M5).
- **Honesty:** every rendered fact reachable in boring mode; zero decoration-only visuals (design review checklist).

## 6. Top risks & mitigations

| Risk | Mitigation |
|---|---|
| **GitHub history cost** (per-commit tree+LOC is expensive via API) | Bounded window (last 200–500 commits) via GraphQL batched tree queries + keyframe/delta model ([01-architecture §4](01-architecture.md)); optional Node CLI indexer emitting `history.json` for big repos (stretch); local mode later via isomorphic-git |
| **Layout drift breaking the mental map** | Layout computed once over the **union of files across the whole loaded history** — time scrub only shows/hides/resizes, never moves ([01 §3]); drift metric in CI |
| **Label/text perf** | troika + top-N DOI-ranked labels per zoom; region labels always, file labels on proximity |
| **Tree-sitter parse cost on big repos** | Parse lazily: viewport + hovered + PR-touched files first; content-hash cache; LOC from git numstat, not parsing |
| **Scope creep from the big vision** | §1 OUT list is contractual; PM owns it; anything from docs 05–07 not listed = post-v1 |
| **Rate limits / auth friction** | ETag caching, GraphQL batching, PAT onboarding screen with clear scopes; demo mode on pre-indexed public repos (zero-auth first-touch) |
