# Verbinal Code — MCP tools **HARD** QA test plan

A rigorous, adversarial successor to [`mcp-tools-test-plan.md`](mcp-tools-test-plan.md). That plan proves
**coverage** (every tool called once, sane result, state restored). This one proves **robustness**: that
every tool is *fast*, *safe under bad input*, *deterministic*, *concurrency-safe*, *mutually consistent*,
and that the server **cannot be made to hang or leak state**.

> **Why this exists.** A June-2026 sweep reported a "5-tool hang cluster" (`classify_node`, `list_paradigms`,
> `select_file`, `open_file`, `set_material`). None reproduced on a freshly-built binary — every one returns
> in well under a second (measured: `classify_node` 0.1–320 ms, `set_material` 0.5 ms). The report had run
> against a **stale/wedged app instance**, and the automation that should have caught the truth had two silent
> bugs: it read `find_nodes`'s result under the wrong key (`matches` vs `nodes`) so it **skipped** the very
> tool it accused, and it sent `set_spray`'s numeric `color` as a hex string. **A hard plan is one those
> mistakes can't survive:** it gates on build freshness, asserts latency budgets, distinguishes app bugs from
> harness bugs, and treats "no response" as a first-class, *liveness-cross-checked* failure — not a 4-minute
> guess. See [§14 Regression guards](#14-regression-guards-this-incident).

- **Surface:** 99 always-on tools + 2 edit-gated (`apply_edit`, `save_file`) = **101**. Authoritative list in the
  base plan's Appendix A.
- **Automation:** [`run_mcp_hard.py`](run_mcp_hard.py) implements the automatable checks below (budgets, the
  adversarial matrix, liveness, determinism, restoration diff, concurrency). This doc is the spec + the manual
  rows it can't reach.
- **Verdict vocabulary:** **PASS** / **FAIL** (app defect) / **HARNESS-BUG** (the test is wrong — fix the test,
  don't blame the app) / **SKIP (explained)**. A run is **GREEN** only when every tool is PASS or explained
  SKIP, every budget holds, the adversarial matrix is clean, and the post-run state equals the pre-run baseline
  **byte-for-byte**.

---

## 0. Test-environment contract (non-negotiable preconditions)

These exist because violating them is what produced **both** bogus reports — a stale/duplicate instance owning
the App-Group sidecar so the client reaches a wedged build. **The server now self-identifies**, so these checks
are runnable *from any client* (not just the on-machine harness): `initialize`'s `serverInfo` and
`get_current_view`'s `server` field both carry **`pid`**, **`build`** (the executable path — debug / release /
`.app`), and **`buildStamp`** (its mtime). Use them:

1. **FRESH BUILD, asserted.** The MCP catalog is compiled in; a stale running instance lies.
   - **From any client:** read `server.build` + `server.buildStamp`. Confirm it's the binary you expect (right
     path, recent stamp). A debug build when you rebuilt release, or a `buildStamp` older than your last
     rebuild, ⇒ **STALE** — rebuild + **relaunch**, don't trust a single result.
   - **On-machine (`run_mcp_hard.py`):** additionally fails fast if `tools/list` count `< 99`, or if any MCP
     source file's mtime is newer than `server.buildStamp` (`-32000 STALE_BUILD`).
2. **Single server (no duplicate-instance race).** Exactly one instance may own the sidecar; two dev builds
   (Xcode Debug + `swift run -c release`) racing it is the #1 cause of "it hangs for me." **Assert `server.pid`
   is identical on every call across the run** (the harness records the opening pid and re-checks it on each
   liveness probe). A pid (or `build`) that **changes mid-run** ⇒ the client is hopping instances ⇒ **kill all
   instances, relaunch exactly one**, re-run. (Two live instances = nondeterministic target = false positives.)
3. **Known repo + known scale.** Record `get_repo_summary` (files/functions/packages) in the header. Budgets in
   §3 are calibrated for a **mid-size repo (~850 files / ~5k functions)**; scale them with `--scale` for larger
   (budgets are ceilings = generous multiples of measured baselines, overridable per-env, like
   `PerfBenchmarkTests`).
4. **Baseline snapshot BEFORE anything mutates** (§12). Not just `get_current_view` — the *full* observable
   state: view + groups + legend + notes + sprays + skipped dirs + lights + projects.
5. **Restore in a `finally`**, then **diff against the baseline** and assert equality. A run that can't restore
   is a FAIL even if every individual tool passed.

---

## 1. The hang protocol (the headline method)

"It didn't respond" must never again mean "I waited 4 minutes and gave up." Replace it with a **bounded,
liveness-cross-checked** procedure that produces a verdict, not a vibe:

```
PER CALL:
  send request on connection A, start timer
  if response arrives ≤ SOFT_BUDGET(tool)      -> PASS (record latency)
  if response arrives ≤ HANG_CEILING (20 s)    -> SLOW  (record; FAIL only if a repeat is also slow)
  if no response by HANG_CEILING:
      on a SECOND connection B, call get_current_view with a 2 s timeout
        B stalls too                  -> the main actor is WEDGED        -> FATAL: SERVER_WEDGED (abort run)
        B responds fast -> server ALIVE; now DISAMBIGUATE using B's server.{pid,build,buildStamp}:
            §0.1/§0.2 NOT both green   -> INDETERMINATE: STALE/DUPLICATE INSTANCE  (NOT a tool defect)
            §0.1/§0.2 BOTH green       -> FAIL: HANG(tool)   (genuine, repro-on-a-verified-fresh-single-instance)
```

- **A live liveness probe is NOT enough to blame the tool.** This is the lesson of the 2026-06-25 HARD run:
  it correctly cross-checked liveness, saw the server answer `get_current_view` instantly, and concluded
  "tool-specific HANG → APP defect" — but a **retry on a refreshed environment made all five tools instant**.
  The hang was a stale/duplicate instance the whole time. So a tool-specific stall only escalates to **FAIL:
  HANG(tool)** once **build freshness (§0.1) and single-instance (§0.2) are CONFIRMED** via `server.{pid,build,
  buildStamp}`. If those are unverified or inconsistent, the verdict is **INDETERMINATE — STALE/DUPLICATE
  INSTANCE** (remediation: kill all instances, relaunch one fresh build, re-run). Never a 4-minute guess; also
  never a premature bug filing.
- **`HANG_CEILING = 20 s`** (override `HARD_HANG_CEILING_MS`). Twenty seconds is ~25× the slowest legitimate
  tool measured (`list_bases` cold ≈ 1.6 s); nothing real approaches it, so crossing it is a true anomaly — the
  probe + identity tell you *which kind*: wedged main actor, stale/duplicate instance, or (only with §0 green) a
  genuine tool hang.
- This is the single most important upgrade over the old plan, which had **no hang definition at all**.

---

## 2. Dual error contract (assert the RIGHT channel)

The server reports failure on **two** channels; a hard test asserts *which* one, because "it returned a string"
is not "it succeeded."

| Channel | Shape | Used for | Assert |
|---|---|---|---|
| **Protocol error** | JSON-RPC `error` `{code:-32602,…}`, no `result` | missing required arg; wrong-type arg; unknown tool | `error.code == -32602`; **no** `result` |
| **Tool-level graceful error** | `result.isError` *or* `result.content[0].text` carrying an error marker (`"error"`, `"unknown …"`, `"no such …"`, `"path escapes"`, `"could not read"`) | nonexistent id; enum violation; path escape; missing/oversized file | call returns; text matches the expected error phrase; **server still alive** (liveness probe) |
| **Success** | `result`, `isError:false`, payload shaped per spec | the happy path | shape + semantic checks |

> ⚠️ Most tool-level errors come back with `isError:false` and an error **string** — so a check that only looks
> at `isError` will pass a *failed* call. Hard checks parse the text.

---

## 3. Latency budgets (per-tool-class, grounded in measurement)

Measured on a ~850-file / ~5.3k-function repo, Apple-silicon release build. Ceilings are **generous multiples**
(catch algorithmic regressions, don't flake on hardware); each is env-overridable. **Cold** = first call after a
load/`sceneVersion` bump; **warm** = a repeat at the same analysis version.

| Class | Tools | Measured | SOFT budget | Notes |
|---|---|---|---|---|
| Trivial read / metadata write | `get_current_view`, `get_repo_summary`, `list_files`, `select_*`, `open_file`, `set_*` flags, camera, notes, spray | 0.1–60 ms | **250 ms** | Pure model/UI state. `set_material` must ≈ `set_background` (§14). |
| Structure query | `get_structure`, `get_node`, `find_nodes`, `get_dependencies`, `list_functions` | 1–20 ms | **500 ms** | Over the cached `codeGraph`. |
| Grammar | `classify_node`, `list_paradigms` | cold 320 ms / **warm <5 ms** | cold **800 ms**, warm **50 ms** | Cached per analysis. **Warm must be ≪ cold** (§14). |
| Diagnostics | `find_cycles` | 857 ms | **3 000 ms** | SCC over the call graph. |
| Relayout / bases | `set_bases`, `cluster_into_bases`, `list_bases`, `set_galaxy`, `set_plates`, `apply_onion_layout`, `*_collapsed` | 66 ms–1.6 s | **4 000 ms** | `list_bases` cold = partition build. |
| Re-analyze / reload | `reanalyze`, `load_repo`, `open_project`, `view_repo_at_commit` | ~1 s (kicks async) | **5 000 ms** | Returns when the work is *scheduled*; board catches up off the reply (the render-decoupling invariant — §11). |
| Capture | `capture_scene` | 58 ms @1280×800 | **5 000 ms** | Scales with pixels; cold pipeline warm-up on first call. |
| **Any tool** | — | — | **HANG_CEILING 20 s** | Crossing it triggers §1. |

**Cold/warm separation matters:** run each grammar/bases/structure tool **twice**; record both. A warm call that
isn't dramatically faster than cold means a cache regressed (the 320 ms-every-call bug this plan was born from).

---

## 4. Adversarial input matrix (every tool, hostile args)

For **each** tool, drive the cases below; after **every** call, fire the §1 liveness probe (a bad input must
never wedge the server). Expected = the §2 channel.

| Vector | Example | Expected |
|---|---|---|
| **Missing required** | `classify_node {}` | `-32602` |
| **Wrong type** | `set_spray {color:"#ff8800"}` (number wanted); `camera_zoom {delta:"x"}` | `-32602` |
| **Enum violation** | `set_background {style:"chartreuse"}`; `set_view_mode {mode:"hologram"}` | graceful error **or** documented coercion — assert the *actual* contract, and flag inconsistency (see note) |
| **Nonexistent id** | `classify_node {node:"fn:nope#x#9"}`; `get_node {id:"file:ghost"}`; `select_function {id:"zzz"}` | graceful `"no such …"`, `isError`/text; alive |
| **Path escape** | `read_file {path:"../../../../etc/passwd"}`; `{path:"/etc/passwd"}`; symlink-to-parent | `"path escapes the repository"`; nothing read |
| **Missing / oversized file** | `read_file {path:"ghost.ts"}`; a >400 KB file | graceful "could not read (missing, larger than ~400 KB, or not UTF-8)" |
| **Out-of-range number** | `find_nodes {limit:999999}`; `set_light_param {param:"key", value:1e9}`; negative dims `capture_scene {width:-5}` | clamped or graceful; never a crash/hang |
| **Empty / unicode / huge string** | `add_note {body:""}`; `show_info {text:"😀×10k"}`; 1 MB `body` | accepted or graceful-bounded; alive |
| **Malformed NodeID** | `get_node {id:"banana"}`, `{id:"fn:"}`, `{id:""}` | graceful error; alive |
| **Unknown tool / method** | `tools/call name:"nope"`; method `"frobnicate"` | `-32602` / `-32601` |
| **Bad frame** | a non-JSON line; an object with no `method`; an id but no method | `-32600` or silently-dropped notification; **next** valid call still works |

> **Known inconsistency to assert (not silently tolerate):** `set_background` rejects a bad enum gracefully, but
> `set_view_mode {mode:"hologram"}` **silently coerces to `file`**. The hard matrix records this divergence so a
> reviewer decides intent. (Candidate fix: validate the mode like backgrounds do.)

---

## 5. Determinism & idempotency

- **Byte-identical reads:** `get_structure`, `find_nodes`, `list_bases`, `find_cycles`, `list_paradigms`,
  `list_functions`, `classify_node(id)` — call **3×**, assert one distinct hash each. (All measured deterministic.)
- **Idempotent mutations converge:** `cluster_into_bases` ×2 → same base count + ids; `set_bases on` ×2 → same;
  `reset_plates`/`reset_layout`/`reset_legend`/`reset_lights` ×2 → second is a no-op (state already default);
  `set_dir_excluded(d,true)` ×2 → one entry, not two.
- **Order independence where claimed:** classification/paradigm output must not depend on call order relative to
  selection/camera ops (drive a shuffled sequence twice, compare).
- **Analysis stability:** on a static repo, `reanalyze` then `get_repo_summary` returns the **same** counts; the
  cached `classifications` after reanalyze are equal to before.

---

## 6. Cross-tool semantic consistency (the graph must agree with itself)

Truth checks that catch a tool drifting from the model the others report:

- **Count identity:** `get_repo_summary.functions == Σ list_functions(file).len == find_nodes(kind:function).total`.
  Same for files: `summary.files == list_files(limit:∞).len == find_nodes(kind:file).total`.
- **ID resolvability:** every id from `find_nodes` resolves via `get_node` (no dangling); `fn:` ids classify via
  `classify_node` without `"no such function"`.
- **Selection round-trips:** `select_file(F)` → `get_current_view.selectedFile == F` and `.tab` per the tool's
  contract; `clear_selection` → empty; `select_function(id)` → `.tab == code`.
- **Group math:** `create_group(members:[a,b])` → `list_groups` shows count ≥ 2; `add_to_group`/`remove_from_group`
  move the count by exactly ±|ids|; a rule group's *effective* count ≥ explicit count.
- **Bases ↔ groups:** after `cluster_into_bases`, the number of `"Base: …"` groups == `list_bases.len`; each base's
  hub flag is stable across `list_bases` repeats.
- **Cycles ↔ board:** `highlight_cycles(on)` outlines exactly the files in `find_cycles.fileCycles` that are on the
  board (the report's "4 files = 2 cycles × 2" sanity, generalized).
- **Construct ↔ shape:** `classify_node(id).shape` is the `Construct.shape.label` for the returned construct.

---

## 7. Concurrency & interleaving (the render-decoupling invariant)

The server serves connections **concurrently** and the serve loop is off-main precisely so a scene rebuild can't
starve a reply ("layout hangs the MCP server" was a real, fixed bug). Prove it stays fixed:

- **Overlap:** open 3 bridge connections; fire `get_current_view` on all three simultaneously → all return ≤ budget.
- **Heavy vs light interleave:** on connection A start a heavy op (`reanalyze`, `set_bases on`, `capture_scene
  4096×4096`); **immediately** on connection B fire `get_current_view` and `list_files` → **B must return ≤ its
  budget** while A is still working. A read blocked behind a relayout is a regression of the decoupling fix.
- **Mutation storm:** 50 rapid `set_background` toggles back-to-back → all ack ≤ budget, no growth in latency
  (coalesced render means model acks don't queue behind rebuilds), final state correct.
- **No lost replies:** N interleaved requests with distinct ids → exactly N matched responses, none dropped/misrouted
  (the bridge multiplexes one socket; assert id↔response integrity).

---

## 8. State integrity & full restoration

- **Complete baseline** (§0.4) hashed up front.
- After the full gauntlet + `finally` cleanup, re-snapshot and **diff**. Report any delta field-by-field. Specific
  leak detectors:
  - **Orphan groups:** `list_groups` returns exactly the pre-run set (no leftover `QA*`/`Base: *`).
  - **Residual overrides:** `legend` equals baseline (no stray category/instance style, no promoted dir).
  - **Unrevertable appearance:** `set_material`/`set_background`/lights back to baseline (the report's one *real*
    restore miss was material — assert it explicitly).
  - **Skipped dirs:** `list_skipped` empty/baseline.
  - **Notes & sprays:** none added survive.
  - **Camera & view:** pose within ε of baseline (camera is continuous — assert |Δaz|,|Δel|,|Δdist| < ε, not exact).
  - **Time-travel:** not left in a `view_repo_at_commit` state (`get_current_view.viewing == false`).
- **Disk untouched** (read-only run): `git -C <repo> status --porcelain` is **empty** before and after (no tool
  except the gated edit pair may write the working tree; `capture_scene {path}` and `apply_edit` are the only
  writers and are tested separately with explicit cleanup).

---

## 9. Capture integrity (`capture_scene`)

- **Valid PNG:** first 8 bytes == `89 50 4E 47 0D 0A 1A 0A`; decodes; dimensions == requested (±0).
- **Not blank:** pixel entropy / unique-color count above a floor (a board was actually drawn, not a clear buffer)
  — reuse the renderer's `lightPixels` idea: assert a non-trivial fraction of non-background pixels.
- **Size sanity:** bytes within `[10 KB, ~40 MB]` for the requested resolution; base64 round-trips.
- **Bounds:** `width/height` clamped to 16–4096 (request 5000 → ≤4096 or graceful error; request 8 → ≥16 or error).
- **Confined save:** `{path:"shot.png"}` writes **inside** the repo only; `{path:"../shot.png"}` / absolute →
  rejected; delete the file in cleanup. A headless/no-board state → `isError:true` text (not a crash).

---

## 10. Lifecycle, time-travel & reload

- `view_repo_at_commit(sha)` → board reconstructs (watcher paused); `return_to_live` → working tree restored, watcher
  resumes, `get_current_view` equals the pre-travel snapshot. Round-trip on **3 different commits**.
- `load_repo(currentRoot)` → clean re-analyze, summary unchanged, no duplicate project created.
- `open_project(currentId)` → re-opens same; `list_projects` count unchanged; switching to a *second* repo (if
  provided via `--repo2`) and back leaves both projects intact and the original board restored.
- **Watcher:** with `set_watch(on)`, touch a tracked file out-of-band → board reflects it (incremental); with
  `set_watch(off)`, the same touch does **not** rebuild. (Manual/guided; the harness can stage a temp-file touch in
  a throwaway repo only.)

---

## 11. Heavy-op-does-not-block-reply (explicit regression test)

A focused, scripted assertion of the §0/§7 invariant, called out because it's the architecture's load-bearing
property:

```
t0: connA.send(reanalyze)              # or set_bases on / capture 4096²
t1: connB.send(get_current_view)       # immediately, different connection
assert connB.reply.latency  ≤ 250 ms   # B not queued behind A's rebuild
assert connA.reply arrives, ≤ its budget
```

Run for each heavy op. Any B-latency spike that tracks A's duration = the decoupling regressed.

---

## 12. Baseline-snapshot spec (what "restored" means, exactly)

Capture and hash (stable JSON, sorted keys) **before** Phase 1:

```
view      = get_current_view            (repo, selectedFile/Function, tab, viewMode, is3D, people,
                                         watching, editMode, camera{az,el,dist,ortho}, viewing)
groups    = list_groups                 (ids + names + counts)
legend    = (reset markers)             via a no-op read where available; else assert via reset+diff
notes     = list_notes                  (ids)
sprays    = (per-file)                  none expected
skipped   = list_skipped
projects  = list_projects               (ids, current)
```

`restored == (snapshot_after ⊇ snapshot_before)` for discrete sets (no additions), and camera within ε. The
harness prints a **field-level diff** on any mismatch (so "material left glossy" names itself).

---

## 13. Edit surface (always listed; "Edit code" asks the person unless allowed — unattended: `VERBINAL_MCP_AUTOAPPROVE=1`)

- **Absent when ungated:** `tools/list` excludes `apply_edit`/`save_file`; calling them → `-32602` unknown tool.
- **Confinement (the security boundary):** `apply_edit` rejects `../escape`, absolute paths, and symlink-to-parent
  (`AppActions.confinedURL` — already unit-tested; re-assert end-to-end over MCP).
- **Round-trip:** `apply_edit(throwaway, X)` → `read_file(throwaway) == X`; `open_file` then `save_file` persists;
  **delete the throwaway** in cleanup; `git status` clean afterward.
- **Blast radius:** only the dedicated `qa_scratch_<rand>.txt` is ever touched; assert no other path changed.

---

## 14. Regression guards (this incident)

Hard, named assertions that would have turned the false report into an immediate, correct verdict — keep them green:

1. **No-hang, liveness-AND-identity-cross-checked (§1):** every one of `classify_node`, `list_paradigms`,
   `select_file`, `open_file`, `set_material` returns ≤ its budget. If ever not, the §1 probe must show the
   *server* alive **and** `server.{pid,build,buildStamp}` consistent + fresh (§0.1/§0.2) before the verdict can be
   "this tool" — otherwise it's **INDETERMINATE: STALE/DUPLICATE INSTANCE**. (Both 2026-06-25 reports hit this
   guard; the first blamed the tools, the retry on a fresh instance made all five instant. A live probe alone is
   not enough — confirm identity.) Never an unexplained 4-minute wait, never a premature bug filing.
2. **Grammar cache (warm ≪ cold):** `classify_node(id)` then 9 repeats → repeats' median **< 50 ms** and **< 10 %**
   of the first call. Same for `list_paradigms`. (Catches the "recompute `classifyAll` every call" smell: 320 ms→0.1 ms
   after the fix.)
3. **`set_material` ≈ `set_background`:** both are `@Persisted(onSet: sceneVersion+=1)` — their latencies must be
   within 3× of each other. A divergence means one grew synchronous work. (The report claimed material hung and
   background passed though they're mechanically identical — this guard makes that claim testable.)
4. **`find_nodes` schema contract:** the result has keys `total`/`returned`/`nodes` (a list). Any harness that reads
   `matches` is the bug — assert the key so the test can't silently skip. (The original harness skipped 11 tools this
   way.)
5. **Stale-build + single-instance tripwire (§0.1/§0.2):** the server self-reports `pid`/`build`/`buildStamp` in
   `initialize` and `get_current_view`. On-machine: MCP sources newer than `buildStamp` → `STALE_BUILD`, abort.
   Any client: `pid` must be constant across the run (a change = duplicate-instance hop) and `build`/`buildStamp`
   must be the expected fresh binary. (The root cause of BOTH false reports — and now diagnosable from the client,
   not just the harness.)
6. **Coverage floor:** the run must actually **execute** every always-on tool with a *valid, repo-derived* input —
   a SKIP is allowed only for a documented reason (single-commit repo; ungated edit). "Skipped because input
   derivation failed" is a **HARNESS-BUG**, never a pass.

---

## 15. Scale & soak (optional, `--scale` / `--soak`)

- **Scale:** run §3/§7 against a large repo (≥5k files). Budgets multiply by the documented factor; assert they
  still hold (ties into `PerfBenchmarkTests` §6 ceilings).
- **Soak:** 1 000-call random walk across all read + idempotent-mutate tools with cleanup between, watching for
  latency creep or RSS growth (leak detector). End state == baseline.

---

## 16. Verdict template

```
HARD QA — Verbinal Code MCP
Binary:  <path>   mtime=<…>   git=<sha><+dirty?>   STALE_BUILD check: PASS
Server:  verbinal-code @ <socket>   (single-instance: PASS)
Repo:    <path>   files=<…> functions=<…> packages=<…>   scale=1.0
tools/list: <N> (≥99)   edit-gated: y/n

§1  Hang protocol .............. PASS  (max single-call latency: <X> ms, ceiling 20 000)
§2  Error contract ............. PASS  (-32602: <n> cases · graceful: <n> cases)
§3  Latency budgets ............ PASS  (slowest: list_bases cold <X> ms / 4000)
§4  Adversarial matrix ......... PASS  (<n> cases, 0 wedges; liveness 100%)
§5  Determinism/idempotency .... PASS
§6  Cross-tool consistency ..... PASS  (count identity ✓, ids resolve ✓)
§7  Concurrency/interleave ..... PASS  (B-latency under heavy A: <X> ms / 250)
§8  State restoration .......... PASS  (baseline diff: ∅ · git status: clean)
§9  Capture integrity .......... PASS  (PNG ✓, non-blank ✓, confined ✓)
§10 Lifecycle/time-travel ...... PASS
§11 Heavy-op-no-block .......... PASS
§13 Edit (gated) ............... SKIP (ungated) | PASS
§14 Regression guards (1–6) .... PASS

FAIL:        <tool: vector: symptom: app vs harness>
HARNESS-BUG: <where the test was wrong>
GREEN?       <yes/no — all PASS or explained SKIP; baseline restored byte-for-byte>
```

---

## Appendix — what changed vs the base plan

| Dimension | Base plan | **Hard plan** |
|---|---|---|
| Hang definition | none | §1 bounded + **liveness cross-check** (20 s ceiling, not 4 min) |
| Latency | not measured | §3 per-class budgets, **cold vs warm**, regression guards |
| Bad input | not tested | §4 full adversarial matrix + per-call liveness |
| Error semantics | "no error" | §2 **dual channel** (−32602 vs isError/text) asserted |
| Determinism | 2 spot-checks | §5 byte-hash ×3 + idempotency convergence |
| Consistency | none | §6 count identity, id resolvability, group/bases/cycles math |
| Concurrency | none | §7/§11 interleave + decoupling-invariant test |
| Restoration | "set back" | §8/§12 hashed baseline + **field-level diff** + `git status` |
| Capture | "image returned" | §9 PNG magic/dims/non-blank/bounds/confinement |
| Build hygiene | a ⚠️ note | §0.1 **STALE_BUILD tripwire**, abort |
| Bug attribution | implicit | **HARNESS-BUG** is a first-class verdict (§14.4/§14.6) |
