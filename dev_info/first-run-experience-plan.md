# First-Run Experience — the "stranger's first 90 seconds" audit & plan

> 2026-07-07 · Audited on a **virgin clone of pallets/flask** (236 files, 83 .py) under **clean
> defaults** (renamed-binary trick → fresh domain; the dev machine's stored `VerbinalBases = 0`
> predates the archipelago-default flip and does NOT represent a new user). Captures via MCP
> `capture_scene` against the live app; findings verified in code.

**Goal.** A stranger opens their own repo and, within 90 seconds, *believes the map*: they can
say "that island is my `src`, that one is my tests, the big spires are my god-files" — and they
have committed one act of navigation (flew to an island) that felt earned. Everything that breaks
that belief is a bug here, even when the code is behaving as designed.

## What already works (don't touch)

- The archipelago read: octagon islands + bundled arched ribbons + hub fan-in is instantly legible
  as "places joined by roads". The metaphor lands with zero explanation.
- Empty state exists (icon + one-liner + Open Folder…), analysis progress phases exist, flask
  cold-load is effectively instant, and `--repo` / `VERBINAL_REPO` / cwd resolution all work.
- Clustering quality on flask is right: `src` (hub), `tests`, `docs`(+3 splits), `examples`, `·root`.

## Findings (severity order)

| # | Finding | Root cause (verified) |
|---|---------|----------------------|
| F1 | **No island has a name.** Eight anonymous islands; the map cannot say "this is YOUR repo". The single biggest spell-breaker. | Deliberate: `BoardScene.swift` ~927 captions user slabs only ("auto-bases stay anonymous → a NAMED island reads as 'mine'"). |
| F2 | **Home framing crops the archipelago** (an island cut at the frame edge; dead space opposite). | `Camera.frameDistance` is a hand-tuned affine (`extent*1.7+12`, "tuned for roughly-landscape aspect"), not a frustum fit. |
| F3 | **Focusing an island doesn't commit.** `focus_base` says "island framed" but only glides the *target*; distance stays at the whole-repo 104 — the subject fills ~4% of the frame. `camera_frame` same (center-only, never fits). | `focusPlate` → `pendingPlateRecenter` → `glideTarget` (zoom deliberately preserved for GUI island-hopping); no fit path on the MCP side; result strings overclaim. |
| F4 | **MCP tools silently no-op on wrong args.** `camera_orbit {"azimuthDeg":15}` → `"ok"`, nothing happens. Inconsistent: `focus_base` hard-errors (and wants `base` where every sibling reads `id`). | All-optional params default to 0/nil; no unknown-key check. |
| F5 | **The code-heart has no primacy.** `src` (9.5k LOC hub) renders visually equal to `docs/deploying` (785 LOC); 5 of 8 islands are docs/examples/tests wearing the same clothes as the product. | No hub emphasis or non-code de-emphasis in plate styling. |
| F6 | **No drag-drop.** Dropping a repo folder on the window/Dock does nothing (grep: no `onDrop`/`registerForDraggedTypes`). Empty state offers no recent projects (data exists via `list_projects`). | Never built. |
| F7 | **Zero control discovery.** Nothing tells a stranger drag=orbit, ⇧drag=select, F=frame, double-click=open. The RTS grammar is invisible until guessed. | No first-run hint surface. |
| F8 | `get_current_view` omits the camera **target** — an agent can't observe the one thing `camera_frame` changes. | Readout predates glide-only framing. |
| F9 | **Test litter:** 1,044 `VerbinalMigTests-<UUID>` defaults domains on the dev machine. | Migration tests create a fresh suite per run, never remove it. |

## Phases (each lands green: build 0-warn, native+ParserKit suites, MCP harness)

- **P1 — Island names** (F1). Auto-bases get the faceUp floor caption too, in a *muted* style
  (dimmer, smaller) so user-authored slab names still read as "mine" (keeps the original design's
  distinction, drops its cost). Snapshot + unit tests.
- **P2 — Real fit framing** (F2, F8). Corner-accurate frustum fit (FOV, aspect, elevation) with
  margin for load/home; `get_current_view` gains `target`. Camera-math unit tests.
- **P3 — The island-commit beat** (F3). `focus_base` flies to *fit* the island (message finally
  honest); `camera_frame` learns to fit. GUI click keeps its zoom-preserving glide (deliberate,
  good). Snapshot-verified composition.
- **P4 — MCP arg strictness** (F4). Unknown/empty-arg calls error instead of silently defaulting;
  `focus_base` accepts `id`; result strings audited for overclaim. Harness green.
- **P5 — Content primacy** (F5). Subtle hub emphasis + non-code island de-emphasis. No layout change.
- **P6 — Drag-drop + recent projects** (F6).
- **P7 — First-run hint chip** (F7). Once per install, dismissable, fades on first use.
- **P8 — Test hygiene** (F9). Suites clean up their domains; one-time litter sweep.

## Verification loop

Rebuild → relaunch fresh-domain instance on the flask clone → `capture_scene` before/after per
phase (shots in the session scratchpad; hero checks at 1600×1100) → full test suites + MCP
coverage harness → commit. Final pass re-runs the whole stranger script end-to-end on flask *and*
a second unseen repo, plus a large-repo load-time check.
