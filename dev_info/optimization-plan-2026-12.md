# Verbinal Code — optimization plan, from first principles

Date: 2026-12-09 · Branch: `feat/scene-graph` · Status: **analysis done, plan for sign-off** · Local commits only

## 0. Your notes, answered

| Your note | What the analysis found |
|---|---|
| "In dissect, the Files/Functions toggle does not change the shapes" | The toggle works for Swift, JS/TS, Python and Rust, in all three states: world, dissected and exploded (checked on verbinal-code). Chromium's islands are C++ and Java. **No function reader exists for C/C++/Java/Go/C#/Kotlin**, so those files stand as file buildings in both views. Nothing tells you why. |
| "Something still blocks the UI, like popover rendering" | Five causes, measured. (1) Every scene build renders the package-label textures **on the main thread**: 420–535 ms per toggle or dissect. (2) Each floating card is rebuilt **every display frame**, even when nothing moves. (3) The file card scans the whole file list on every frame. (4) One model object with 107 published properties re-renders 76 views on any change. (5) The 3D view never stops drawing: **21% CPU while idle**. |
| "If we analysed the repo once, why redo it on every open?" | We do redo it. (1) **Big repos (past 60,000 files) keep no analysis at all.** The app defers their whole-repo parse (17.5 s on Chromium if run) and reads islands on demand instead. Every dissect or entry of an island re-parses its files in every session: third_party is 254k files. (2) Small repos keep an all-or-nothing snapshot: **one changed file throws it away** and everything is parsed again. (3) Every open also lists the whole tree with git's untracked scan (3.3 s on Chromium) and counts lines by reading files. *(Corrected 2026-12-09: the first version said every Chromium open re-parses 507k files. The app defers that; what repeats is the on-demand island reads.)* |
| "Why only half way — where is the first-principles approach?" | Earlier passes fixed the step in front of them: crash, stall, budget. They never asked what the minimum work is. §1 asks that, and the plan follows from the answer. |

## 1. First principles

1. **A derived fact is computed once per distinct input, then kept.** The cost of an open or a change should scale with *what changed*, never with the size of the repo.
2. **Key by content, not by session.** Git already hashes every tracked file. `git ls-files -s` gives all 507k blob ids in **0.12 s**. That is our cache key, at no cost.
3. **A cache must be cheaper to read than to recompute, and readable in pieces.** One big JSON document decoded whole is the opposite. It is why big repos got no cache: encoding it spiked memory by 2–3 GB.
4. **The main thread does only work proportional to what is visible**, never to the repo. A frame is 8–16 ms.
5. **Draw only what changed.** A SwiftUI view redraws when *its* data changes. The GPU draws when the *picture* changes, not 60 times a second regardless.
6. **No work for what isn't shown.** This is already the policy for analysis tiers on huge repos. Extend it to labels, cards, the minimap and the git scan.
7. **Every stage has a budget a test enforces.** A regression fails the gate; nobody has to notice it by hand.

## 2. What an open computes

```
files on disk ──► list (git) ──► stat + line count ──► per-file parse ──► repo-wide derivation ──► layout ──► scene ──► GPU
                                   (each file)          functions,          call graph, I/O,         islands,   instances
                                                        imports, I/O        federation links          treemap,
                                                                                                      offsets
```

| Stage | Depends on | Changes when | Today: computed |
|---|---|---|---|
| File list | git index + untracked files | add, delete, checkout | every open, with a whole-tree untracked scan |
| Line counts | each file's content | that file is edited | every open (read, or estimated as bytes / 42) |
| Per-file parse | each file's content + extractor version | that file is edited | every open on big repos; every open after any change on small ones |
| Call graph, I/O, links | all per-file results | any parse result changes | with the parse, whole repo |
| Islands, treemap, offsets | file list + settings | the file list or settings change | every open |
| Scene | all of the above + view state (mode, dissect, explode…) | any of them | the **whole world** on every change |
| Git highlight | working tree vs HEAD | edits, commits | whole tree, on open and after every change batch |

Almost nothing in this table changes between two opens of the same checkout, yet almost everything is recomputed.

## 3. Measurements

### 3.1 The open pipeline
Measured with `OpenPipelineProbeTests`, a release build, compute only.

| Stage | verbinal-code (769 files) | Chromium, 6,000 | Chromium, all 506,924 |
|---|---:|---:|---:|
| List + stat (+ line count) | 178 ms | **4,701 ms** | 5,858 ms |
| Analysis, cold | 269 ms | 155 ms | **17,452 ms** |
| Snapshot on disk | 0.4 MB | 0.3 MB | **none** (skipped past 60k files) |
| Reopen, nothing changed: decode the snapshot | 75 ms | 44 ms | n/a: **re-analyses, 17.5 s** |
| Reopen, nothing changed: re-read source for the watcher | 55 ms | 247 ms | n/a |
| Reopen, **one** file changed | 335 ms (full re-parse) | 194 ms (full re-parse) | 17.5 s |
| Partition (islands) | 2 ms | 13 ms | 1,932 ms |
| Treemap + offsets | 1 ms | 10 ms | 1,263 ms |
| Scene build (functions view) | 179 ms | 48 ms | 5,154 ms (804,596 instances) |
| GPU prepare | 39 ms | 19 ms | 481 ms |
| **Cold open, compute** | **0.67 s** | **4.9 s** | **32.1 s** (and every reopen pays about the same) |

### 3.2 Git, on Chromium

| Command (what the app runs) | Time | Alternative | Time |
|---|---:|---|---:|
| `ls-files --cached --others --exclude-standard` (listing) | **3,341 ms** | `ls-files -s` (index only; with blob ids) | **120 ms** |
| `status --porcelain=v2 --untracked-files=all` (git highlight) | **4,352 ms** | `--untracked-files=no` | 1,581 ms |
| `diff -U0` (whole repo, git highlight) | **1,635 ms** | diff of only the changed paths | ~ms |
| `ls-files -v` (git highlight) | 135 ms | — | — |

The git highlight refresh costs about **6.1 s** per run on Chromium. It runs on open and after every change batch. Git's untracked cache and fsmonitor are both off in that checkout.

### 3.3 The live UI
Measured with `uiprof.py`. It runs scenarios on the release app; a 4 Hz main-thread ping catches stalls, `ps` gives CPU, and `/usr/bin/sample` records the main thread. The ping's floor is 55 ms.

| Chromium, 6,000 files | Worst main-thread stall | App CPU | Main-thread samples say |
|---|---:|---:|---|
| Idle, nothing open | 107 ms | **21%** | `Renderer.draw` every frame; the decal pass; bloom |
| Idle, island card pinned | 58 ms | **31%** | `TimelineView` → `anchoredCard` → `IslandCard.body` + `cardRoom`, **every frame** |
| Orbiting, card pinned | 56 ms | 28% | same |
| Idle, file card pinned | 55 ms | **31%** | same, plus a whole-list `repo.files.first { … }` per frame |
| Toggling Files / Functions | **535 ms** | 17% | `applyBuiltBoard` → `packageDecals` → `SprayTextureCache.renderImage`: **~98% of the busy main time** |
| Dissect / step out | **427 ms** | 23% | the same label textures; `islandGeometry` + `cardRoom` |

### 3.4 The live UI, whole Chromium (Show all)

| Chromium, all 506,924 files | Worst main-thread stall | App CPU | GPU per frame | Main-thread samples say |
|---|---:|---:|---:|---|
| Idle, nothing open | 55 ms | **15%** | **12.1 ms** (×60/s, ~73% busy) | the frame loop |
| Idle, island card pinned | **155 ms** | **34%** | 15.3 ms | the card every frame, plus `islandReaches`, `layoutInputs` and settings reads (`@Persisted`) inside it |
| Orbiting, card pinned | 55 ms | 26% | 7.3 ms | same |
| Toggling Files / Functions | 55 ms | 77% | 12.6 ms | the whole-world rebuild, off the main thread (busy, not stuck) |
| Dissect / step out | **322 ms** | **90%** | 8.4 ms | about 0.65 s per dissect: `SlabsPanel.effectiveCounts` recounted in its body (183 ms); `Renderer.setIsolation` writing ~250k off-stage flags one by one (186 ms); `enterIsland` → `analyzeIslandOnDemand` started on the main thread (133 ms); a `dimmedBasesForBuild` cache miss (144 ms) |

Separately, the person's own Verbinal (a Debug build) sat at **48% CPU** after ~10 h, open on a repo and presumably idle.

## 4. Findings

Each finding is measured, with its root cause and where it lives.

| # | Finding | Root cause | Where |
|---|---|---|---|
| F1 | Big repos keep no analysis: every island read on demand (dissect, enter) re-parses its files each session; a Reanalyze re-parses all 507k (17.5 s) | The snapshot is one JSON document; encoding millions of symbols spiked memory, so it is skipped past 60k files | `Analyzer.run` (`!skipCallGraph` guard on save), `AppModel.parseOnDemand` |
| F2 | Small repos: one changed file → everything parsed again | Validity is a whole-repo fingerprint (every path + size + line count) | `RepoSnapshot.isValid` |
| F3 | The warm path re-reads source for the watcher | The call graph and the incremental update need masked source lines | `Analyzer.run` warm branch; `IncrementalAnalysis` |
| F4 | Listing costs 3.3 s on Chromium | `--others --exclude-standard` walks the whole tree for untracked files | `RepoLoader.lsFilesArgs` |
| F5 | Line counts are re-derived on every open | The 6k path reads each file; the full path estimates bytes / 42 | `RepoLoader.statFile` / `statFileFast` |
| F6 | The git highlight costs 6.1 s per refresh on Chromium | `--untracked-files=all` + a whole-repo `diff`, on open and per change batch | `GitWorkingState` |
| F7 | Any view change rebuilds the whole world (5.2 s at Chromium scale) | `BoardScene.build` has no per-island reuse | `BoardViewport.applyScene` |
| F8 | **420–535 ms main-thread stall per toggle or dissect** | Package-label textures are rendered on the main thread in `applyBuiltBoard`. The cache holds 96 × ~1 MB, which thrashes on Chromium's label set | `BoardViewport.packageDecals`, `SprayTextureCache` |
| F9 | A floating card costs ~10 points of CPU even with the camera still | `anchoredCard` wraps placement **and content** in `TimelineView(.animation)`, so the card body and room scoring re-run every display frame | `ContentView.anchoredCard` |
| F10 | Whole-repo scans inside view bodies | `ScreenCard`: `repo.files.first { $0.path == path }`; `livePinnedFile`: `repo.files.contains`. Both are linear in the file count, per evaluation (507k entries) | `ScreenCard.swift:25`, `ContentView.swift:372` |
| F11 | Any model change re-renders 76 views | `AppModel` is one `ObservableObject` with 107 `@Published`. Drag readouts, progress beats and hover all invalidate everything | `AppModel` |
| F12 | The app never idles: 21% CPU, the GPU at 3–4 ms × 60 fps | `MTKView` draws continuously; the minimap redraws on a 30 Hz timer | `BoardViewport.makeNSView`, `MinimapView` |
| F13 | Functions only for Swift / JS-TS / Python / Rust (your note 1) | A deliberate scope in `FunctionExtractor.language(forPath:)`. ParserKit already lexes C, C++, C#, Java, Go, Kotlin…, and has tree-sitter oracles to validate against | `FunctionExtractor` |
| F14 | Memory and time spent on repeated strings | Every `FunctionSymbol` stores its file path; its `id` is built by string interpolation on each access (used in sets and dictionaries on hot paths) | `FunctionSymbol` |
| F15 | ~86 ms main-thread hitch when an assistant starts or stops | `AVAudioPlayer` is created and played on the main thread | `AgentActivity.sound` |
| F17 | Dissect on whole Chromium spends about 0.65 s on the main thread | The Slabs panel recounts every island in its body. The off-stage world is marked by writing ~250k per-instance flags. The island's on-demand read starts on the main thread. The dimming memo misses when the set of read islands changes | `SlabsPanel.effectiveCounts`, `Renderer.applySpotlight`, `AppModel.enterIsland`, `dimmedBasesForBuild` |
| F16 | Even the small-repo snapshot decodes whole | gzip + `JSONDecoder` of the entire analysis: 75 ms for 0.4 MB; a non-starter at scale | `MetaRepoStore.load` |

## 5. The plan

Every phase is committed separately and always green. Each is measured before and after with the same probe and profile script (§3), so every claim is a number.

### Phase A — Stop the UI waste (felt immediately, low risk)
- **A1 · Label textures off the main thread.**
  - Render package and caption labels on the build queue with the scene, into one texture atlas.
  - Cache keyed by text and colour, sized to the label set (no 96-entry thrash).
  - The main thread only swaps them in.
  - Target: toggle and dissect stall **535 → < 50 ms**.
- **A2 · Cards move only when the camera moves.**
  - Placement follows `cameraClock` ticks, not `TimelineView(.animation)`.
  - The card's content is a separate view that redraws only when its data changes.
  - Target: a pinned card adds **~0% CPU** while idle (today +10 points).
- **A3 · No whole-list scans in views.** `RepoModel` gets a path → entry index, built once per file list. The file card and the pin check become O(1).
- **A4 · Draw only when the picture changes.**
  - A frame governor: the view is paused and wakes on camera, scene, selection or hover changes, or while an animation runs.
  - Ambient motion (dust, git-highlight breathing, walking devnions) runs at a throttled rate and stops after a quiet minute.
  - The minimap redraws on change, not at 30 Hz.
  - Target: idle CPU **21% → < 3%**, idle GPU frames → 0.
- **A5 · Assistant cue sound off the main thread** (a pre-warmed player on a background queue).
- **A7 · Dissect without main-thread sweeps.**
  - The stage becomes one GPU uniform: the cull compares each instance's island index against it, with no per-instance writes.
  - The Slabs panel's counts are memoized per board version.
  - The island read starts from a detached task.
  - The dimming memo is keyed so reading one island doesn't invalidate the rest.
  - Target: dissect on whole Chromium **~650 ms → < 50 ms** on the main thread.
- **A6 · Say why the toggle can't change an island (Norman: feedback).**
  - When the shown island's language isn't read, the toggle's tooltip and a one-time notice say: "C/C++ and Java files stand as buildings in both views — their functions aren't read yet."

### Phase B — Compute once, reuse (the analysis cache)
- **B1 · A per-file analysis store.**
  - **Key**: the git blob id for clean tracked files; size + modification time + inode for edited and untracked files. Plus the **extractor version of that file's language**.
  - **Value**: the file's functions, imports, I/O references and line count, plus each function's **called names**, so the call graph never needs the source again.
  - **Store**: SQLite (WAL) in the project's Application Support folder. It's indexed, incremental, safe after a crash, and read row by row, never "decode the world". (§6 decision 1.)
- **B2 · Open = list → look up → parse only the misses.**
  - Targets: Chromium (all) warm analysis **17.5 s → ≤ 1.5 s**; verbinal-code warm **≤ 50 ms**.
  - One changed file → **one file parsed** (today: the whole repo).
  - A branch switch re-parses only files whose content differs (blob ids).
- **B3 · Repo-wide results cached by the hash of their inputs.**
  - Covers partition (1.9 s), treemap + offsets (1.3 s), federation links, per-island call graphs and island summaries.
  - Recomputed only when what they read changes.
- **B4 · No source re-read on open.** The call graph comes from the cached called names; the watcher reads only changed files. This retires the 256 MB source cache.
- **B5 · Retire `RepoSnapshot`.** The store serves the warm paint for every repo size, federations included. A per-language version bump re-parses that language only.

### Phase C — Git and listing
- **C1 · List from the index** (`ls-files -s`, **0.12 s** with blob ids).
  - Untracked files come from a background scan and join the board when it lands, with a visible "finding new files…" status.
  - Target: Chromium listing **3.3 s → 0.12 s** to first paint.
- **C2 · Line counts from the store.** Only new or changed files are read.
- **C3 · Git highlight in proportion to the change.**
  - `--untracked-files=normal`; diff only the changed paths; reuse C1's untracked scan.
  - Offer git's untracked cache and fsmonitor for big repos as an **opt-in**: they change the repo's git config and start a daemon (§6 decision 2).
  - Target: refresh **6.1 s → ≤ 0.5 s**.

### Phase D — Rebuild only what changed in the scene
- **D1 · Per-island scene chunks.**
  - Each island's instances are built as a chunk keyed by its inputs. A change re-emits only the islands it touches; buffers update by range.
  - Toggling Files/Functions → only expanded islands. Dissect → the stage only. A drag → the moved island only.
  - Target: dissect and toggle rebuild **5.2 s → ≤ 0.3 s** at Chromium scale.
- **D2 · Persist the chunks** so a reopen paints without building. Measure after D1 whether it's worth it.

### Phase E — State and data representation
- **E1 · `AppModel` → `@Observable`.**
  - macOS 14 is already the target. Views then redraw only for the properties they read.
  - Hot transient state (drag readout, hover, progress) moves into small objects of its own.
  - To migrate: 1 Combine publisher and 13 `objectWillChange` sends.
  - Measure SwiftUI body evaluations per drag frame, before and after.
- **E2 · Intern paths and ids.**
  - A file is an `Int32`; a function is `(file, name, occurrence)`; id strings are made only at the edges (UI, assistant).
  - Measure memory (RSS) on whole Chromium, before and after.

### Phase F — Functions for C/C++/ObjC/Java/Go/C#/Kotlin (your note 1)
- **F1 · A token-based function reader over ParserKit's lexers.** It matches braces and recognises declaration heads.
  - Validated against the tree-sitter oracles at the existing **no-false-functions bar**.
  - C/C++ first (most of Chromium's source), then Java, Go, C#, Kotlin.
- **F2 · Ships as a per-language extractor version**, so with Phase B only those files are re-parsed, once.

### Phase G — Measurement as a gate
- **G1 · Budgets for each finding, in the existing perf gate.**
  - Covers warm open, one-file change, idle frames (0), toggle stall, pinned-card idle cost, and list time.
  - The probe (`OpenPipelineProbeTests`) and the UI profile (`uiprof.py`) are the tools.
  - Synthetic fixtures keep it local and CI-free; real-repo runs are env-gated.

### Order, and what it buys

| Step | Reopen, verbinal-code | Reopen, Chromium (all) | Toggle / dissect stall | Idle CPU |
|---|---:|---:|---:|---:|
| Today | 0.67 s cold / ~0.4 s warm | ~32 s (no cache) | 420–535 ms | 21% |
| A | — | — | < 50 ms (dissect on whole Chromium too) | < 3% (whole Chromium: 15% and a GPU busy ~73% today) |
| A + B + C | ~0.25 s | **~7 s** (list 0.1 + analysis ≤ 1.5 + derived ~0.3 + scene 5.2) | — | — |
| + D | — | **~2–3 s** (if D2 persists the scene) | dissect/toggle rebuild ≤ 0.3 s | — |

The numbers after "today" are targets, to be proven by the same probe. Recommended order: **A → B + C → D → E → F**. A is days and felt at once. B + C remove the re-analysis you asked about. F rides on B's per-language invalidation, so it costs one re-parse of those files, once.

## 6. Decisions for you
1. **The store: SQLite (recommended) or a custom memory-mapped file.** SQLite: indexed, incremental, crash-safe, available on every Mac, a few days' work. Custom: maybe 2× faster reads, much more to get right.
2. **Git's untracked cache and fsmonitor on big repos.** They make status ~10× faster, but change the repo's git config and run a background daemon. Opt-in per repo (recommended), always, or never?
3. **Ambient motion when idle.** Throttle dust, breathing and devnions to 30 fps and stop them after a quiet minute (recommended), or keep them at full rate?
4. **Phase F earlier?** It answers note 1 directly, but costs one full re-parse of the affected files unless Phase B lands first.

## Status

**Decisions (2026-12-09).**
1. SQLite for the store.
2. Git's untracked cache and fsmonitor are opt-in per repo.
3. Ambient motion is left for **last** ("we need great look"), so A4 moves to the end.
4. F moves up: the order is A → B + C → F → D → E → G → A4.

### Phase A — done (A4 deferred, by decision 3)
Measured with `qa_test/run_ui_profile.py`, release build, same scenarios as §3.3 and §3.4.

| Chromium, 6,000 files | Worst stall before → after | CPU before → after |
|---|---|---|
| Idle, nothing open | 107 → 55 ms | 21% → 12% |
| Idle, island card pinned | 58 → 55 ms | **31% → 8%** |
| Orbiting, card pinned | 56 → 55 ms | 28% → 9% |
| Idle, file card pinned | 55 → 55 ms | **31% → 8%** |
| Toggling Files / Functions | **535 → 55 ms** (the ping's floor) | 17% → 9% |
| Dissect / step out | **427 → 101 ms** | 23% → 9% |

| Chromium, all 506,924 files | Worst stall before → after | CPU before → after |
|---|---|---|
| Idle, nothing open | 55 → 55 ms | 15% → 9% |
| Idle, island card pinned | **155 → 55 ms** | 34% → 19% (the rest is the 60 fps frame loop: A4) |
| Toggling Files / Functions | 55 → 55 ms | (the whole-world rebuild, off-main: Phase D) |
| Dissect / step out | **322 → 213 ms** (the remaining island-member sort moved off-main after this run) | 90% → 75% |

What changed:
- **A1.** Labels are painted on the build queue, and the cache is bounded by bytes (384 MB), so a board's whole label set fits. The main actor only looks them up.
- **A2.**
  - Cards and the minimap re-render on camera ticks, not every display frame.
  - The card's lean comes through the environment (`holoYawDegrees`), read by `HoloPanel` only.
  - `IslandCard` is `Equatable`, so its content redraws only on its own data.
- **A3.** `AppModel.fileEntry(_:)` is an O(1) path index, built once per file list.
- **A5.** The assistant cue plays on its own queue.
- **A6.** Switching to Functions says, once per place, when C/C++, Java… files stay buildings; the toggle's tooltip names them. Big repos count off-main.
- **A7.**
  - The dissect stage is **one index**: each instance carries its island's index (`GPUInstance.island`, made off-main), and the shaders and cull compare it with `u.spotlight.z`. There are no per-instance writes.
  - The picker hides off-stage picks by that index.
  - The Slabs panel reuses the memoized counts.
  - An island's members and unread files are worked out off-main.
  - The dimmed set is computed off-main on big repos.
- Also: the two remaining compiler warnings are fixed, so the build has zero warnings.

### Phases B + C — done (`OpenPipelineProbeTests`, release)

| | Before | After |
|---|---|---|
| verbinal-code: reopen, nothing changed | 130 ms | **14 ms** |
| verbinal-code: one file changed | 335 ms (everything re-parsed) | **16 ms** (that file) |
| Chromium 6,000: listing | 4,701 ms | **1,010 ms**; 736 ms with kept line counts |
| Chromium 6,000: reopen / one change | 291 / 194 ms | **19 / 19 ms** |
| Whole Chromium: dissect third_party again | 9.8 s every session | **0.35 s** |
| Whole Chromium: all 186k analysable files | 18.4 s | **1.15 s** (store: 299 MB on disk) |

What changed:
- **The store.** A per-file SQLite analysis store (`AnalysisStore`, `FileRecord` with called names) keyed by the file's stamp (size, mtime, inode) and a per-language analysis version.
  - Every read goes through it: the open (`Analyzer.run`), on-demand island and district reads, the watcher, and island call graphs.
  - The call graph re-links from kept called names: no source re-read, and the source-line cache is retired.
  - `RepoSnapshot` is retired, and its file is deleted.
- **Listing.**
  - A big repo lists from git's index; its untracked files are found after the board is up.
  - The watcher never walks a big tree.
  - The listing takes kept line counts.
- **Git.**
  - The git highlight diffs only changed files with functions.
  - **Faster Git for This Repository** (View menu) is opt-in, and offered when git is slow.

Next found: whole-Chromium listing is now 4.4 s of `lstat` over 507k files. Git's index already has every file's stat (0.23 s) — use it, and `lstat` only what `git status` reports as changed.

**Left:** F (C/C++… functions) → D (per-island scene chunks) → E (`@Observable`, interned ids) → G (budgets as gates) → A4 (idle animation, last).

### Rules added by the user (2026-12-09 evening) — standing, for every phase
1. **Detail only on the stage.**
   - "We should not have detailed / exploded slab with simplified… remove simplified ones, offload, focus on the selected one."
   - In the simplified world, going into an island (opening it, opening one of its shapes) dissects it. Streaming freezes while a stage is up.
   - Commit `4539a6e`.
2. **Topology set in stone.**
   - "The same repo… with default settings should draw/render the same topology… no randomness."
   - `TopologyIsSetInStoneTests` pins the map of a fixed repository; every run is a fresh process with a fresh hash seed.
   - `qa_test/topology_stability.sh <repo> [6000|all] [runs]` fingerprints a real repo in several processes.
   - Checked: verbinal-code and Chromium-6000 are byte-identical across 3 processes, and verbinal-code across two clones at different paths.
3. **Heavy analysis first, then draw once.**
   - "Do not render at the same time, show loading state, analysis state and when it's ready render."
   - Dissecting an unread island reads it first, in slices through the store, with "Reading <island> · N%" in the bar and "reading…" in the breadcrumb. The stage opens when the read lands: one rebuild. Stepping out calls it off.
4. **Test like the person uses it.**
   - "You do not run tests with show all files… zoom in/out, pan, drag… explode, drag, move, pan and zoom; repeat; be brutal."
   - The brutal pass (scratchpad `brutal.py`, to move into `qa_test/`) runs on all of Chromium, in both modes: focus → dissect → zoom → pan → orbit → explode → move → un-explode → step out, on several islands, repeated.
   - At every step it records the drawn count, a concurrent main-thread ping and a capture.
   - It can't fake a live mouse drag (no synthesized input): `move_plate` covers the move and the rebuild, not the drag preview.

## Appendix — how it was measured
- `native/Tests/VerbinalCodeTests/OpenPipelineProbeTests.swift`:
  `VERBINAL_SCALE_REPO=<repo> [VERBINAL_SCALE_CAP=6000|all] swift test -c release --filter OpenPipelineProbeTests`
- Scenario profiler: `qa_test/run_ui_profile.py BIN REPO OUT [showall]`. Main-thread samples are aggregated with `qa_test/agg_main_thread.py FILE`.
- Git timings: each command run once on a warm file cache, Chromium checkout, 2026-12-09.
- The Files/Functions check: `togglecheck.py`, captures in both modes, world / dissected / exploded.
