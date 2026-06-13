# 03 · Solo Roadmap (visual-first)

> The web plan assumed 5 FTE / 16 weeks / 6 milestones with a key graphics hire ([`../arc-dec/plan-repo-pr-viewer/03-team-and-roles.md`](../arc-dec/plan-repo-pr-viewer/03-team-and-roles.md)). This is the **solo (you + Claude)** reshape: thin vertical slices, each independently demoable, ordered **visual-first**, with tests + perf budgets as the only gates. Dogfood on *this* repo from N2.

No fixed calendar — slices, not weeks. Each slice lists **Goal · Build · Demo (the money shot) · Done-when.** Slices N2 and N4 (board + look) can interleave once N3 lands; everything else is a spine: **N1 → N2 → (N3 ∥ N5) → N6**, with N7 feeding N6's blast radius.

---

## N0 · Skeleton & Metal spike
**Goal:** prove the native render loop and project structure.
**Build:** `native/Package.swift` (or XcodeGen project); SwiftUI `App` + a `BoardViewport` (`NSViewRepresentable` → `MTKView`); a `MetalContext`; render **one instanced box**; an orthographic **camera** with orbit/pan/zoom (trackpad + scroll); triple-buffered frame loop with the semaphore.
**Demo:** a single graphite box you can orbit at 60 fps, ortho by default, perspective toggle.
**Done-when:** app launches, 60 fps, camera controls feel right; `Core/` and `Render/` folders exist and don't import each other.

## N1 · Repo → data
**Goal:** turn a real repo into a pure-Swift model — no rendering yet.
**Build:** `Git/GitRepo` over libgit2 (or `Process`→`git`) reads HEAD tree (paths, sizes), LOC (numstat or byte/line count), last commit per file; `Core/model/RepoModel` (id-stable file table). A plain SwiftUI `List` to eyeball it.
**Demo:** open a folder → a list of files with LOC and last-commit, loaded from the local `.git`, offline, no tokens.
**Done-when:** loads this repo and a 3k-file repo; `RepoModel` is deterministic; unit test on a fixture repo.

## N2 · The Board ★ (the visual wedge)
**Goal:** the money shot — a real repo as a CAD board.
**Build:** `Core/layout` stable ordered-treemap (regions sized to max historical child count; files → append-only lots) **with the drift=0 test written first**; pack positions/heights into the instance buffer; render **instanced prisms** (height = LOC), **silkscreen region outlines** (fat lines), **gridded baseplate**. Region labels via SwiftUI overlay.
**Demo:** paste/open a repo → board assembles < 1 s (cached) → orbit/zoom a 10k-file repo at 60 fps; directories read as labeled regions, files as graphite prisms.
**Done-when:** determinism test (same input ⇒ identical positions); 60 fps on the synthetic 10k fixture; draw calls ≤ 30.

## N3 · Picking + ScreenCards + tree-sitter
**Goal:** point at anything and learn what it is.
**Build:** `R32Uint` id pass + cursor readback (hover ≤ 50 ms); `Shell/ScreenCardOverlay` anchored at projected position (path, size, language, last commit, authors); `Analysis/TreeSitterService` (swift-tree-sitter, ts/tsx/js) extracts **functions + kinds** (component/hook/handler/generator/factory; async/exported/pure-heuristic) into the card; top-N≈150 file labels by DOI; click → read-only source view or open in editor/GitHub.
**Demo:** hover a file → card with its functions and kind glyphs; hover `useAuth` → "hook · async."
**Done-when:** hover latency budget met; golden-file tests for kind detection; labels don't overlap at default zooms.

## N4 · CAD look pass
**Goal:** reads as engineering, not a game.
**Build:** depth+normal MRT in the main pass; **Sobel edge-line** post; matte PBR materials per glossary; **clear-glass** pure-function material (fresnel near camera, LOD opaque far); optional SSAO; ortho default locked in; color modes (language/recency tint, Okabe-Ito).
**Demo:** the same board, now drafted — hard edge lines, matte surfaces, glass pure-fns, gridded datum.
**Done-when:** approved render-snapshot baselines; budgets still green with post enabled.

## N5 · Time travel
**Goal:** watch the repo grow; the map never moves.
**Build:** `Git/HistoryWalker` (bounded window, `git log --numstat`/libgit2 — **no API budget**); `Core/model/Delta` keyframes (K=25) + deltas; `Shell/TimeScrubber`; instanced height/visibility **tweens** (150 ms); deleted files → **ghost footprints**; per-commit summary card; play/pause.
**Demo:** drag the scrubber back two years → the board grows back, pause where `src/billing/` first appears → its region lights up; press play → the repo's story.
**Done-when:** scrub step ≤ 8 ms, no GC spikes; **drift=0 across the whole window** (the load-bearing test); play ≥ 5 commits/s.

## N6 · Diff / PR view
**Goal:** see what a change touches and risks.
**Build:** `Git/DiffService` — start with **local diff** (working tree vs HEAD, or commit↔commit); changed files **glow** (green add / yellow mod / red del); **walkthrough** camera tour in dependency order (topo-sort over import edges, fallback path order); **blast-radius** toggle (1-hop import neighbors, honestly labeled "import-graph distance 1"); functions-touched = changed lines ∩ function spans. GitHub PR adapter is a later, additive `Git/GitHubAdapter`.
**Demo:** pick a diff → N shapes glow → press Walkthrough → camera tours changes, card per stop → toggle Blast radius → neighbors edge-lit.
**Done-when:** walkthrough orders correctly on a fixture; blast radius matches the import graph; boring-mode parity.

## N7 · Import traces + section view
**Goal:** the first underground stratum.
**Build:** `Analysis/ImportLexer` (tree-sitter import queries) → file import graph; **orthogonal L-run traces** (fat lines, orange, selection-scoped); **clip-plane section view** to drop into the underground layer; package imports grouped at board edge as off-board module plaques (`name@version`).
**Demo:** select a file → press a key → its imports/importers light as orange traces; scrub the section plane to go underground.
**Done-when:** traces are selection-scoped (never all edges); section view ghosts the surface correctly; cycle detection listed in boring mode.

## Cross-cutting (every slice)
- **Boring mode** (`B`): an `NSOutlineView`/`Table` mirror of the scene — the grep-test escape hatch and the a11y surface. Built alongside N2, extended each slice. Definition-of-done includes "every new visual fact has a boring-mode row."
- **Perf CI:** the offscreen-render budget test runs on every change once N2 lands.
- **Legend/onboarding:** a first-run overlay teaching the grammar; `?` reopens. Land with N4.

---

## Native-superpower track (post-wedge — the reason native exists)

These are the things the web PWA *cannot* do (doc 04's "what PWA cannot do" list). They turn the read-only viewer into the doc-06 **living map of your working repo**. Schedule after N2–N4 prove the board.

| Slice | What | Native capability used |
|---|---|---|
| **S1 · Live filesystem** | Watch the working tree; board updates as files change/save | **FSEvents** |
| **S2 · Real analysis** | Precise call hierarchy, go-to-def, types | **spawn LSP servers** (tsserver/rust-analyzer) over stdio — impossible in a browser |
| **S3 · Agents in place** | Render agent activity where it works; construction/toolpath effects | **Claude Code hooks** + git-worktree watching |
| **S4 · Fog of war** | Comprehension state as a render mode (black/grey/visible); read-tracking from the app itself | local read/review event model + draft-state shader (already in [02 §1](02-metal-renderer.md)) |
| **S5 · Morning briefing** | Replay overnight agent work — the same renderer over history | the time-travel engine from N5 |

This track is where the pure-Swift, no-sandbox, local-first choice pays off — and where the product stops being "a nicer repo viewer" and becomes the thing in [`../arc-dec/06-problem-definition-living-software-map.md`](../arc-dec/06-problem-definition-living-software-map.md).

## Suggested immediate next step

Scaffold **N0** as runnable code: `native/Package.swift`, a SwiftUI app, an `MTKView` drawing one instanced box with an orbit camera. Small, and it makes "visual-first" literal on day one. Say the word and I'll generate it.
