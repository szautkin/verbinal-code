# Mega-repo strategy: the repo as a system of subsystems

Status: proposal (the crash fixes in §2 are landed; §4 onward needs sign-off)
Measured against: `/Users/szautkin/projects/chromium`, 506,894 files, 2026-09-16

---

## 1. What actually happened

Opening Chromium with the cap lifted reached **>50 GB RSS / >900% CPU** in the *Resolving call graph*
stage and was SIGKILLed (exit 9) by the OS.

The cause is not the file count. It is one line — the over-linking approximation in
`CallGraph.edges(forFile:)`: when a called name has no definition in the calling file, the call resolves
to **every** same-named function in the repo. Measured on Chromium (`CallGraphBlowUpTests`):

| | |
|---|---|
| files | 506,894 |
| files that yield functions | 30,630 (**6%** — the rest is C/C++, which has no extractor) |
| functions | 331,042 |
| distinct names | 144,928 |
| `test` definitions | **14,941** |
| `clone` definitions | **14,925** |
| edges per function | **414.7** (worst single function: 21,514) |
| projected edges | **137,274,713** ≈ 10.2 GB for the edge set alone |

`CodeGraph.build` then allocated one interpolated `"from|to|kind"` **String per edge** to index its dedup
dictionary — 137M fresh heap strings. That is where 10 GB became 50 GB.

The blow-up is quadratic in *name multiplicity*, not in file count. It is a monorepo pathology: an `Init`
in `third_party/zlib` and an `Init` in `v8` are unrelated, but every call site linked to both.

## 2. Fixes already landed

**Cross-file fan-out cap** (`CallGraph.maxCrossFileFanOut = 32`). Past 32 same-named definitions a name no
longer identifies a callee, so the call emits **nothing** rather than 15,000 edges that each say "one of
fifteen thousand". Same-file resolution is unambiguous and stays exempt. The cap was chosen from a measured
sweep — the cost curve is flat between 8 and 64 on every repo tried, because nearly all damage comes from a
handful of ubiquitous names, so what matters is that a cap exists, not its exact value:

| repo | uncapped | cap=32 | change |
|---|---|---|---|
| verbinal-code | 16,374 | 14,615 | −11% |
| glaciarius (TS/React) | 96,014 | 15,028 | **−84%** |
| chromium (projected) | 137,274,713 | 11,987,630 | **−91%** |

The glaciarius number matters independently of the crash: `BaseClustering` already documents that "the
name-matched call graph is dense + noisy on big TS/JS repos — hundreds of thousands of fn→fn edges that
swamp the structural signal", which is *why* it prefers imports. The cap removes that noise at the source.

**Struct dedup key** in `CodeGraph.build` — `EdgeKey { from, to, kind }` replaces the interpolated string.
Removes millions of allocations, and fixes a latent collision (a path containing `|`).

**Source-cache fixes.** `Analyzer.run` read every file, split it to `[String]`, joined it back to feed the
extractors, and retained the lines — for all 506,894 files. That is one heap allocation per line across 4.0 GB
of text (~2x boxed), plus a transient full copy of every file live at once. Only **9.4%** of that text is in
function-bearing languages, the only files anything re-reads. Now: read once as text (`SourceRead.content`,
no join), retain lines only for files with functions. The warm-snapshot path had the same bug and was worse —
it is taken on every relaunch and read all 506k files *serially* to build a multi-GB map that was then
trimmed; it now fills within the byte budget and stops. `trimmedContentsCache` gained a **total** budget
(256 MB): a 512 KB per-file cap is no bound when files are individually small. All safe by an existing
contract — `IncrementalAnalysis.maskedMap` already does `cbf[f] ?? readLines(f)`.

**Scale gate on the call graph.** Above `Analyzer.maxCallGraphFiles` (60,000 — the same threshold as board
aggregation) the whole-repo call graph is not built at all, and the source lines it needs are never read.
This is not only a cost dodge: at that size name matching mostly links projects that merely share a word.
Measured by elimination, the 627 s was *not* algorithmic — `EdgeKey` is 0.82x the String key (faster),
adjacency grouping is linear, and `CodeGraph.build` is linear at 934 ms/1M edges (so 10M should cost ~10 s).
The cost was the working set no longer fitting, so the allocation-heavy stages inflated 20-140x while the
CPU-bound ones stayed flat. Structure comes from imports instead, which `BaseClustering` already prefers.

**Result — whole-repo Chromium, 506,894 files:**

| stage | before | after |
|---|---|---|
| load (git listing + parallel stat/LOC) | 17.1 s | 19.1 s |
| extract (functions + includes) | 30.3 s | 34.4 s |
| call graph | 22.1 s → 9,953,294 edges | **skipped** |
| CodeGraph.build | **627 s** | **4.6 s** |
| clustering | **219 s** | **11.5 s** |
| scene build | 5.3 s | 5.5 s |
| **total** | **~890 s** | **~75 s** |
| **peak RSS** | **>30 GB (SIGKILL), then 6.1 GB** | **1.02 GB** |

847,382 GPU instances; aggregated to bare slabs, 43,072 (5.1%). The global treemap is 0.91 s of the 4.5 s
aggregated build, so layout is not the remaining bottleneck.

## 3. The thesis

**Decouple "render everything" from "analyze everything."**

Today they are welded into one pipeline, so asking to *see* the repo forces a full parse of it. But the
costs are nothing alike:

- Rendering 506,894 files costs **5.3 s** and 847k instances — GPU instancing does not care.
- Analyzing them costs **130 s and 6 GB**, and 94% of that work produces nothing (no C/C++ extractor).

The second thesis follows from the first: **a 500k-file checkout is not a big repo, it is a federation of
repos.** Chromium is literally that. Analyzing it globally is a category error — and the global algorithms
(call graph, LOC-weighted treemap layout, clustering) are exactly the ones that break.

## 4. The repo already declares its own structure

We infer structure by parsing half a million files. We do not need to. Measured in the Chromium checkout:

| signal | count | strength |
|---|---|---|
| **git submodules** (`.gitmodules`) | **273** | Definitive — separate repositories |
| `third_party/` children | 338 | Definitive — vendored projects |
| **build manifests** | **7,880** | Authored module boundaries |
| ↳ `BUILD.gn` | 7,409 | |
| ↳ `Cargo.toml` | 333 | |
| ↳ `CMakeLists.txt` | 72 | |
| ↳ `package.json` | 62 | |

All of it is available from the file listing we already have, plus one file read. Zero source parsing.

**Git history is the other unused signal.** `git log --numstat` over the last N commits yields, per pair of
directories, how often they change together. Co-change coupling is:

- **content-free** — one git invocation, no file reads;
- **whole-repo** — it covers the 94% of Chromium that has no extractor at all;
- **better evidence than a name-matched call graph** — it reflects coupling developers actually
  experienced, rather than the coincidence of two projects both defining `Init`.

Git also gives per-directory churn (hot vs dormant), author counts (ownership), and last-touched dates
(dead subsystems) — all directly useful as *visual encoding* at the top tier, which is the "see the system"
the board is for. Degrades gracefully: a shallow clone just falls back to manifest evidence.

## 5. Tiered, demand-driven analysis

Nothing global runs over 500k files. Every expensive algorithm runs *inside* a subsystem, bounded by that
subsystem's size — which is always ordinary-repo sized.

**Tier 0 — Skeleton. Target <2 s, zero file reads.**
From `git ls-files` alone: directory tree, per-dir file counts and byte totals. Render root subsystems as
slabs sized by weight. No parse, no call graph. You see the shape of Chromium immediately.

**Tier 1 — Subsystem map. Target <10 s, one git call.**
Detect subsystem boundaries (§4). Compute inter-subsystem ribbons from git co-change. Render the
archipelago of ~50 subsystems with real coupling. Still zero source parsing.

**Tier 2 — Enter a subsystem. On demand, bounded.**
Drill into `net/` → run today's full pipeline **scoped to that subtree**: includes, functions, call graph.
`net/` is ~5,700 files — a normal repo, where everything already works. Call resolution is scoped to the
subsystem plus its declared dependencies, which is both faster *and* more correct than the global graph.

**Tier 3 — file and function detail**, as today.

A directory becomes a **world** (a nested archipelago you enter) rather than an island when the evidence
says it is a container of projects, not a project:

- it is a vendor root (`third_party/`, `vendor/`, `external/`), or
- it contains ≥2 git submodules, or
- it has ≥N direct children carrying their own build manifest, or
- its children are mutually decoupled by the decoupling test `BaseClustering` already computes.

`third_party/` with 338 children and 273 submodules is the unambiguous case.

## 6. On the two specific proposals

**"If a slab has more than N files, process the first 100."** Worth separating by purpose:

- For **edges**: no. A 2% sample yields edges that are mostly wrong, because most endpoints are outside the
  sample. This project's bar is FP-free; a sampled call graph is the opposite.
- For **census** facts (language mix, size distribution, age): fine, if labelled as an estimate.
- For **rendering**: unnecessary. Aggregate geometry needs *counts*, which `git ls-files` gives for free.

The cost being avoided is per-file content reading, and the right lever is not to sample it but to **defer**
it until the subsystem is entered. Sampling buys a fraction; deferring buys all of it.

**"Represent it as a world."** Yes — §5, with a measured criterion rather than "has subfolders".

## 7. Increments

1. ~~Fan-out cap + struct edge key~~ — **landed**; removes the crash.
2. ~~Source-cache retention + total byte budget~~ — **landed**; 30 GB -> 1 GB.
3. ~~Scale gate on the whole-repo call graph~~ — **landed**; 890 s -> 75 s.
4. ~~Surface the gate in the UI~~ — **landed**: a persistent board banner ("Call links off past 60,000
   files · islands linked by imports", with Limit to 6,000 files); Find Callers and the MCP
   `find_callers` / `find_cycles` / `highlight_cycles` replies state the gate instead of answering from an
   empty graph; `get_repo_summary` reports `callGraph: built | off`. The live watcher now honours the gate
   too (it could rebuild the whole-repo graph on a save) and reloads in full when a batch crosses it.
5. ~~Tier 0 skeleton from the listing~~ — **landed** (2026-11-30), in two steps, each measured on Chromium first:
   - *A federation's islands come from structure.* Imports never move a Chromium island (100% of files on the
     same island with or without them, and by bytes vs LOC — the 52 top-level folders fill the island cap),
     yet every analysis change paid 3.7 s `CodeGraph.build` + 11.2 s clustering **on the main actor**. Past
     `aggregateAboveFiles`, islands now come from `BaseClustering.structural` (the same split/prune core as
     `cluster`, over a `DirectoryIndex`) and links from imports resolved without a graph: 3.5 s, identical bases
     and identical 565 links (`StructuralPartitionRealRepoTests`).
   - *Tier 0 paint.* `git ls-files -z --debug` gives every indexed path with its size in 0.26 s (the listing
     was 4.4 s, 3.6 s of it the untracked `--others` scan). `RepoSkeleton` partitions that with the same
     `structural` and builds a slab-only board from stand-ins, BESIDE the full load: preview at 2.6 s, real
     repo at 15.4 s (not delayed), same islands (`Tier0RealRepoTests`).
   - Still per-file at this tier (the next increment): the island layout is 1.5 s of main-thread work per
     scene change (`memberFileOffsets` over all 506,894 files) and the aggregated `BoardScene.build` 4.2 s
     off-main — for islands that are collapsed and draw no files. The full load still reads every file for
     LOC (~13 s) and whole-repo analysis still runs after it.
6. ~~Collapsed islands skip per-file geometry~~ — **landed** (2026-11-30), every step output-identical. Profiled
   first: 88% of the main-thread island layout and 53% of the scene build were one whole-board treemap,
   computed twice per scene change though only the file list changes it. Now: the treemap once per file list
   (`GlobalTreemap`, keyed on `layoutInputs` = repoVersion + skip overrides + noise mode); the mode offsets
   memoized on their true inputs (file list, mode, slabs/pins, and analysis only where it is read); collapsed
   islands are not disc-packed in the build. Chromium, per scene change: island layout (main) 1,396 ms → ~0,
   aggregated build (off-main) 1,461 → 276 ms; analysis landing (main) ~15 s → 2.4 s (links only).
   - Still on the main actor, once per load: the cold layout (5 s — structural partition, file-list filter,
     treemap, offsets) after the repo is set, and the 2.4 s import resolution when analysis lands.
7. ~~Per-load layout off the main actor~~ — **landed** (2026-11-30). The load (and each watcher batch) builds a
   `LayoutSeed` — Files tree, skip-filtered + noise-adjusted file lists, whole-board treemap, structural islands,
   island offsets — and the analysis task resolves the import links (`FederationLinks`); `AppModel` adopts them
   into its memos only on an exact match (same file array, the repo's real skip overrides — peeked without
   activating the project at launch/switch — and noise display), else computes as before. Also found: island
   positions were summed in Dictionary order (per-instance iteration → last-bit nondeterminism) — now sorted.
   Measured with a main-actor heartbeat over a whole Chromium open (`MainThreadStallRealRepoTests`): worst
   main-actor stall **5,009 ms → 118 ms**. Trade-off: the real repo now lands at ~20 s instead of ~15.6 s (the
   seed is built before `setRepo`), with the Tier 0 preview interactive throughout instead of a frozen UI.
   - Known limit: a watcher batch on a federation waits for its seed (~4 s, off-main) before the board updates.
8. Subsystem detection (submodules → vendor roots → manifests → tree fallback).
9. Git co-change coupling as the Tier-1 ribbon source.
10. ~~Enter an island: its own call graph~~ — **first slice landed** (2026-11-30). Past the gate, expanding an island
    (or MCP `enter_island`) builds the call graph of THAT island off the main actor (`IslandCallGraph`: its functions
    resolved against each other only), kept per island apart from the analyzer's `callEdges` and rebuilt when the
    analysis changes. Find Callers, `find_callers`, cycles, `get_repo_summary` and the banner all say where calls
    come from ("within tools") or why there are none (open the island / building / the island itself is past the
    limit) — never "no callers" about a graph that was not built. Chromium `tools/`: 6,667 files, 17,580 functions →
    92,924 call links in 0.65 s; opening it costs 0 ms on the main actor (`IslandCallGraphRealRepoTests`).
    - Limits, honestly: calls resolve WITHIN the island (resolving into its declared dependencies — GN `deps`,
      `Cargo.toml`, `package.json` — is the next step here); C/C++-only islands (`net/`, `base/`) have no functions
      to link (no C function extractor).
    - **Folder → island, recursively (large repos only)** — landed (2026-11-30). Principle (user): large repos map
      folders to islands; smaller repos keep INFERRING their islands from coupling (`cluster`) — the folder
      mapping never applies to them (pinned by `FolderIslandTests`). An island that is itself past the limit
      OPENS into islands of its sub-folders (`BaseClustering.openFolders` — the structural partition re-rooted at
      that folder, so it reads exactly like the top level); a sub-folder island can be opened in turn; a flat
      folder has nothing to split and just expands; closing merges back (Bases panel / MCP `close_folder`). The
      split, its links and its layout are computed off the main actor and adopted together. Chromium: opening
      `chrome` → 25 sub-folder islands (47 → 72) in 1.06 s off-main, 60 ms on the main actor; entering
      `chrome/browser` → 18,149 functions, 71,271 call links in 0.60 s.
11. Recursive worlds.

## 8. Open questions

- **Scoped call resolution**: cross-subsystem calls become invisible rather than over-linked. That is
  correct for `third_party`, but is it right for `base/` → `net/`? Probably resolve across *declared*
  dependencies (GN `deps`, `Cargo.toml`, `package.json`) and nowhere else.
- **History depth** for co-change: how many commits before the signal saturates? Needs measuring.
- **Persistence**: Tier 1 results are stable across sessions — do they belong in the MetaRepo snapshot?
- **Cap value 32** is measured-but-arbitrary. If scoped resolution lands (increment 10), multiplicity drops
  inside a subsystem and the cap may become nearly inert — which would be the healthy outcome.
