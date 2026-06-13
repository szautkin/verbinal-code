# Architecture — CAD Repo / PR Viewer

> Part of [README.md](README.md). Modules, data flow, the layout algorithm, and performance budgets.

## 1. Module map

```
┌─────────────────────────── React shell (Vite, React 19) ───────────────────────────┐
│  RepoPicker · PRPanel · TimeScrubber · ScreenCard · BoringMode list · Legend       │
│        zustand (app/UI state)            TanStack Query (GitHub data)               │
└───────────────▲──────────────────────────────▲────────────────────────▲────────────┘
                │ selection/hover events        │ typed arrays            │
┌───────────────┴───────────────┐  ┌────────────┴───────────────┐  ┌─────┴───────────┐
│  SCENE (r3f + three)          │  │  SCENE STORE (no React)    │  │  WORKERS        │
│  InstancedMesh per glyph class│  │  Float32/Uint8 attribute   │  │  analysis.worker│
│  GPU picking (color-ID FBO)   │◄─┤  buffers: pos, h, color,   │◄─┤  (tree-sitter + │
│  Line2 traces · troika labels │  │  ghost, glow, lod          │  │  es-module-lexer│
│  Ortho camera + controls      │  │  + spatial index (flat)    │  │  + comlink)     │
│  SSAO + edge-line post (M5)   │  └────────────▲───────────────┘  │  history.worker │
└───────────────────────────────┘               │                  │  (delta engine) │
                                  ┌─────────────┴───────────────┐  └─────────────────┘
                                  │  CORE (pure TS, no DOM)     │
                                  │  layout/ (stable lots)      │
                                  │  model/ (RepoModel, Commit  │
                                  │   Delta, PRDiff, FileMeta)  │
                                  │  github/ (Octokit adapters) │
                                  │  cache/ (IndexedDB)         │
                                  └─────────────────────────────┘
```

Rules: `core/` is pure TS (unit-testable, no DOM/three imports). The scene reads **only** typed-array buffers from the scene store — React renders UI chrome, never per-shape elements. Workers communicate via comlink with transferable buffers.

## 2. Data flow

1. **Ingest**: repo URL → GraphQL: default branch, tree (paths, sizes), languages; REST numstat sampling for LOC; → `RepoModel` (id-stable file table).
2. **Layout** (sync, < 200ms for 10k files): `RepoModel` ∪ historical file set → lot assignment → position/footprint buffers.
3. **Analysis** (lazy, worker): file content (raw GitHub fetch, content-hash cached) → tree-sitter functions (name, span, kind flags: async/exported/component/hook/handler/pure-heuristic) + es-module-lexer imports → `FileMeta` → feeds ScreenCards and import traces.
4. **History** (worker): commit list (bounded window) → per-commit deltas (status + LOC delta per file) → keyframes every K=25 commits + deltas → scrub position resolves to (visible-set, height, glow) buffer patch in O(changed).
5. **PR**: PR files API → `PRDiff` → glow buffer + walkthrough order (topo-sort of changed files over the import graph, fallback: path order) + blast radius (1-hop import neighbors).
6. **Interaction**: pointermove → picking FBO readback (throttled to frame) → hover id → ScreenCard anchored via projected position; click → select; `B` → boring mode (same model, virtualized list).

## 3. The layout algorithm (the load-bearing component)

Per [../06 §3](../06-problem-definition-living-software-map.md) (EvoStreets/append-only adapted to the CAD board):

- **Input set = the union of every file path that exists at any commit in the loaded window** (+ HEAD). Layout is computed once per repo+window, then **frozen**.
- Directory tree → nested **regions** via an ordered, stability-first treemap variant (strip/ordered; aspect-ratio sacrificed for order). Region sizes from *max* historical child count, so regions never need to grow mid-scrub.
- Files → **lots within their region**, assigned in first-appearance order (append-only). A file not present at scrub position T renders as nothing (pre-appearance) or **ghost footprint** (deleted). Renames = same lot if similarity-detected (git rename detection), else new lot + tombstone.
- New files arriving *live* (repo refresh) take the next free lot in their region; **regions only ever extend at their frontier edge**.
- **Drift metric in CI**: for sampled commit pairs, assert Σ|Δposition| = 0 for surviving files.
- Determinism rule: same repo+window ⇒ identical layout (seedless, sorted inputs) — shareable URLs depend on it.

## 4. History/time-travel engine

- **Bounded window** (default 300 commits or 18 months, whichever smaller) — honest constraint surfaced in UI ("history loaded: …").
- Fetch strategy: commit list (GraphQL, cheap) → per-commit `files{status,additions,deletions}` (REST, batched, cached by sha) → build **keyframes** (full per-file LOC vector, RLE-compressed) every K commits + forward deltas. Scrub = nearest keyframe + replay ≤ K deltas (< 1ms typical).
- Animation: height/visibility tween over 150ms on scrub steps; play mode = fixed commits/sec with per-commit summary card (author, message, files).
- Out-of-window scrub request → offer to extend window (more API calls) or point at CLI indexer (stretch).

## 5. Rendering budgets (CI-gated)

| Budget | Target |
|---|---|
| Draw calls (10k-file scene) | ≤ 30 (one per glyph class + traces + labels + post) |
| Frame time orbit | ≤ 16ms mid-range laptop (M2 Air class) |
| Hover → card visible | ≤ 50ms (picking readback ≤ 1 frame + card data from cache) |
| Scrub step | ≤ 8ms buffer patch, no GC spikes (preallocated buffers) |
| Memory | ≤ 500MB for 10k files + 300 commits |
| Labels | regions always; files top-N=150 by DOI (zoom-proximity × size × recency) |

Glyph classes v1 (instanced): file prism · region outline (silkscreen, fat lines) · ghost footprint · import trace (Line2, toggle) · selection/glow shell. Function-kind glyphs appear **inside ScreenCards** (2D icons from the glossary) — not as 3D shapes in v1.

## 6. ScreenCard data contract

```ts
interface FileCard {
  path: string; language: string; loc: number; bytes: number;
  lastCommit: { sha: string; author: string; date: string; message: string };
  topAuthors: { login: string; share: number }[];          // from history window
  functions: FunctionRow[];                                 // from analysis worker
  imports: { specifier: string; resolved: 'internal' | 'package'; pkg?: string }[];
  prStatus?: 'added' | 'modified' | 'removed';              // PR mode
}
interface FunctionRow {
  name: string; span: [number, number]; exported: boolean;
  kind: ('component' | 'hook' | 'handler' | 'generator' | 'factory' | 'fn')[];
  flags: { async: boolean; pureHeuristic: boolean };        // glossary glyphs
}
```
Cards are HTML (React) anchored to projected 3D positions — accessible, selectable text, no in-canvas text UI.

## 7. Testing strategy

- **core/**: Vitest unit (layout determinism, drift metric, delta engine, lot assignment, walkthrough topo-sort).
- **workers**: golden-file tests (fixture repos → expected FunctionRow/import sets).
- **scene**: Playwright + screenshot regression on 3 fixture repos (small/medium/synthetic-10k); picking smoke tests.
- **perf**: scripted Playwright trace asserting budget table (§5) on the synthetic repo; runs in CI on every PR.
- **GitHub adapters**: recorded-fixture contract tests (no live API in CI).
