# QA 2026-12-02 — dev plan: fixes and missing features

**Source:** [qa_reports/qa_report_and_codeflow_spec.md](qa_reports/qa_report_and_codeflow_spec.md) and
[qa_reports/visual_qa_evaluation.md](qa_reports/visual_qa_evaluation.md), two captures. The tester ran a Debug build
(2026-12-03T03:28Z UTC) on this repository, in Functions view, with 7 custom slabs.
**Branch:** feat/scene-graph. One always-green commit per item. Pre-push gate before each push.
**Design rule (standing):** every UI decision cites Norman (signifiers, feedback, mapping, constraints, conceptual
model) and the NN/g heuristics. Each item below names the one it serves.

---

## 1. Triage: what the code says about each finding

Every finding was checked against the source before planning.
- **Confirmed** means the cause is in the code at the line given.
- **Repro first** means the symptom is plausible, but the cause must be measured before fixing.

| ID | Verdict | Cause in the code | Size |
| :-- | :-- | :-- | :-: |
| QA-01 white fog | **Confirmed, cause differs** | Islands mode already hides call arcs (`BoardViewport.swift:434`). The fog in the capture is the per-function **sky beams** and **import risers**. Ambient links blend additively at a fixed world width (`EdgePass.swift:77,108-113`), so 100+ beams converging on one island sum to white. Outside islands mode the call arcs add to it. | M |
| QA-02 giant ribbons/cages | **Confirmed** | `EdgePass` width is in world units (`halfWidth`, `EdgePass.swift:77`), and the cycle, commit and selection cages are EdgePasses too (`BoardViewport.swift:95-101`). Close up they grow without limit. | M |
| QA-03 slabs overlap | **Confirmed** | `createSlab` places the zone using the radius before the rule claims files (`AppModel.swift:2474`), then `autoFitRadius` grows it with the file count (`AppModel.swift:832`). Auto islands are laid out in a treemap that ignores the slab discs (`BoardLayout.swift:92-130`). Nothing separates them afterwards. | L |
| QA-04 slab name under buildings | **Confirmed** | The user-slab caption is centred on the plate (`BoardScene.swift:966`). Auto islands already print theirs on the water south of the island (`BoardScene.swift:975`). | S |
| QA-05 role colours too dark | **Repro first** | The colour does reach the glyph (`BoardLegend.swift:117-127`). The shader then desaturates albedo to 84 %, darkens edges by 32 % and scales by boxTint 0.82 (`Shaders.swift:126-135`). Dense clusters also take SSAO and shadow. Measure before choosing the fix. | M |
| QA-06 unlabeled capsules, discs, files | **Partly confirmed** | Hover cards exist for both: the capsules are **sky channels** and the discs are **underground packages** (`ContentView.swift:476-486`). What is missing is a label readable *without* hovering. The floor labels for packages sit behind the cylinders. | M |
| QA-07 reveal over-zooms | **Repro first** | `cameraFrame` fits with a fixed 0.6 pad and no top-HUD safe area (`AppActions.swift:304-309`). Measure the projected box on AppModel.swift first. | S |
| QA-08 selection lost on view switch | **Confirmed** | `toggleViewMode` sets `selection = []` (`AppModel.swift:2931`). | S |
| QA-09 Slabs panel clipping | **Confirmed** | The ColorPicker well is wider than its `frame(width: 28)` and overflows onto the name (`SlabsPanel.swift:208-210`, and again at `:295`). The `under` field shares the row equally and tail-truncates (`:220-222`). | S |
| QA-10 info banner over the pill | **Confirmed** | Four overlays each pick their own top offset: the HUD pills at 40, the info banner at 56, the scale notices at 56/96, and the agent snackbar (`ContentView.swift:124,148,230`; `RepoScaleBanners.swift:26`). | S |
| QA-11a "Sources" twice | **Confirmed** | Base names are the last path segment (`BaseClustering.swift:233,315`). | S |
| QA-11b "0 links" | **Repro first** | `fileEdges` prefers imports and falls back to calls only when no internal import resolves (`BaseClustering.swift:324-328`). Swift files in one module never import each other. Confirm with a test on this repository. | S–M |
| QA-12a code header cuts the filename | **Confirmed** | `.truncationMode(.middle)` on the whole path (`SourceView.swift:69-70`). | S |
| QA-12b avatar in mid-air | **Confirmed** | A devnion walks to a box on another island at plate height, across the water (`PeopleSystem.swift:222,254`). | S |
| QA-13 `apply_edit` needs the folder | **Confirmed** | It writes without creating the parent folder (`AppActions.swift:1256`). `AppModel.swift:1930` already shows the pattern. | S |

Sizes: **S** = under half a day, **M** = 1–2 days, **L** = 3–5 days.

---

## 2. Phase 0: a repeatable QA scene

The QA session cost the tester about 30 MCP calls, and every fix below needs that same scene. Build it once.

- `qa_test/run_qa_scene.py`, beside `run_mcp_hard.py`. It opens this repository, creates the 7 slabs from the report,
  applies the 5 role colours, then captures `capture_scene` and `capture_view` to `qa_test/out/`. It uses the existing
  harness env (`VERBINAL_MCP=1`, `VERBINAL_MCP_AUTOAPPROVE=1`, `VERBINAL_TERMS_ACCEPTED=1`).
- An offscreen test fixture with the same 7 slabs, so geometric checks such as slab overlap and label positions run
  in `swift test` without a window.
- **Done when:** one command reproduces the report's two captures, and the fixture loads in a test.

---

## 3. Phase A: small fixes (one session, six commits)

Independent, low-risk and cheap. QA-13 comes first, because it is what stopped the QA agent from writing its own
report.

| # | Fix | Principle | Test that fails today |
| :-- | :-- | :-- | :-- |
| A1 · QA-13 | `apply_edit` creates missing parent folders inside the repository. Keep the path-inside-repo guard. A new folder stays part of the same `newFiles` change, through Pending and permissions as now. | Error prevention (NN/g #5) | A new file under a missing folder is written, and the call is still classed as a change. |
| A2 · QA-09 | The swatch becomes a fixed 22 pt colour well that cannot overflow, with 8 pt before the name. Same fix on base rows (`:295`). `under` gets the flexible width and `contains` a fixed one. `under` shows its full path in `.help`, and the field is head-scrolled to the leaf when not focused. | Visibility of system status; recognition over recall (#6) | Snapshot of the row at 300 pt: the name frame does not intersect the swatch frame, and `under`'s visible text ends with the leaf folder. |
| A3 · QA-10 | **One top-centre HUD column** holds, in priority order: agent snackbar, info banner, scale notice, then the selection, mode and drag pills. Spacing is fixed, there are no absolute offsets, and overflow collapses the lowest-priority items first. | Gestalt common region; consistency (#4) | AX layout test: with all four up, no two frames overlap. |
| A4 · QA-12a | The code header shows the filename, which never truncates and wins layout priority, then a dimmed folder path that head-truncates (`…/App/`). The full path stays in `.help`. | Recognition over recall (#6) | At 240 pt the visible title ends with `AppModel.swift`. |
| A5 · QA-08 | View switch **maps** the selection instead of clearing it. Going to Files maps `fn:` → parent `file:`, deduplicated. Going to Functions keeps `file:` ids, which still exist there. The focus id is mapped the same way. | User control and freedom (#3) | Select 5 files, switch both ways: still 5, and they're the same ids. |
| A6 · QA-11a | Display names are disambiguated by the shortest unique path suffix (`ParserKit/Sources`, `native/Sources`). Display only: base ids, persisted keys and layouts are unchanged. The scene's island labels use the same names. | Match with the real world (#2) | Two bases named `Sources` show distinct names, and ids are byte-equal before and after. |

---

## 4. Phase B: the board reads at every distance (the P0s)

### B1 · QA-02 Lines in pixels, not world units (M)
- **Change:** `EdgePass` converts a pixel width to world units at each vertex:
  `w = px · 2·depth·tan(fov/2) / viewportHeight`. In orthographic view it uses the ortho height instead.
  - Clamp ambient links to 1–2.5 px and focus ribbons to 2–3.5 px.
  - Cages for selection, commit and cycle get 2–3 px.
  - The soft-glow falloff keeps its shape, because the ×4 widening becomes a pixel budget.
- **Uniforms:** `viewportHeight` is appended to the shared uniforms. They are append-only (see render-polish memory).
- **Also:** cage inflation becomes a fraction of the box plus a pixel floor, not a fixed 0.10 world units.
- **Principle:** aesthetic and minimalist design (#8). A connector is a signifier, not an object.
- **Test:** project a segment at near, mid and far distance in both projections; on-screen width stays inside its
  clamp. Before/after capture of `reveal_node AppModel.swift` with cycles on.

### B2 · QA-01 No fog by default (M)
Three parts, smallest first:
1. **Density-aware brightness.** Each ambient beam's brightness is divided by √(beams sharing its anchor), so a
   converging fan stays a fan. Its tight bright core is capped so it never stacks above 1.0 before bloom.
2. **Ego-first per-function beams.** In Functions view the per-function sky beams and the call arcs show only for the
   **selected and hovered** element and its island, like focus ribbons today. At overview distance each island shows
   **one bundle per channel or package**, not one ray per function. The per-kind toggles still override.
3. **Islands-off parity.** Outside islands mode the same ego-first rule covers call arcs, so the fix doesn't depend on
   the layout.
- **Principle:** signal-to-noise (#8). Show the relationships of what the person is looking at; the rest is one
  click away.
- **Test:** offscreen render of this repository in Functions view. Over any island, the share of near-white pixels
  is ≤ 2 %, and a known glyph keeps its colour (hue within 15° of its style).

### B3 · QA-04 Slab names in front, never under (S)
- **Change:** the user-slab name moves to the plate's **front apron**, the ring between the packed content disc and
  the zone rim, on the side facing the atlas read azimuth (the existing `labelsFlipped` rule).
  - When the apron is too thin, it moves to the water south of the island, as auto labels already do.
  - The subcaption follows the name.
  - "Named by me" stays distinct: bright ink for slabs, muted for auto islands.
- **Principle:** mapping. The label belongs to the plate, not to its contents.
- **Test:** for every slab in the 7-slab fixture, the label rect does not intersect the content disc.

### B4 · QA-03 Islands never overlap (L)
1. **Place with the final size.** `createSlab` with a rule first counts the files the rule would claim, then places the
   slab with `autoFitRadius(count)`. MCP `create_slab` and the panel's Add share this.
2. **Separation pass, deterministic.** A single `IslandSeparation.resolve` runs after layout.
   - **Slab discs are fixed** obstacles, because the person placed them.
   - **Auto islands** are pushed out by iterative pairwise relaxation in sorted order, then re-centred.
   - When two slabs overlap after growing, the **later-created** one moves along the centre line, and its new centre
     is persisted: the RTS "can't place here" nudge, applied after the fact.
   - `BoardScene` and `BoardLayout.baseFileOffsets` must call the **same** function, because both size from
     `discPlateRadius` (the SSOT note at `BoardLayout.swift:78`).
3. **Minimap** reads the same resolved discs.
- **Watch for:** the byte-determinism tests (seeded vs computed layout), and the plate-drag rubber-band invariant:
  every per-plate overlay must ride a moved island.
- **Principle:** constraints. The layout can't produce an impossible state.
- **Test:** 7-slab fixture: every pair of islands is at least `rA + rB + gap` apart. Same with 12 slabs and with
  random slab radii (property test, fixed seed). Seeded and computed layouts stay byte-equal.

---

## 5. Phase C: you can tell what you're looking at (the P1s)

### C1 · QA-05 Role colours read at mid-zoom (M, repro first)
- **Repro:** render the fixture with the 5 role colours. For each role, measure mean HSV saturation and value of its
  glyphs' top faces, then turn off SSAO, shadow and the albedo grade one at a time to find the term that kills it.
- **Likely fix:** glyphs with a user- or role-assigned colour get a small **colour-preserving floor**: a little
  self-illumination in their own hue plus less ambient-occlusion on top faces. Built-in-coloured glyphs keep today's
  look. Optionally, a "Semantic colours" switch in the Lighting panel for a stronger version.
- **Principle:** visibility. A colour the person chose must be the colour they see.
- **Test:** each of the 5 roles is ≥ 0.45 saturation and ≥ 0.35 value at mid-zoom, and they are pairwise
  distinguishable (ΔE ≥ 20).

### C2 · QA-06 Names without hovering (M)
- **Sky channels:** a small name pill floats above each capsule at mid-zoom, for example "Network" or "File system".
  Hover keeps its full card.
- **Packages:** the floor label moves to the camera-facing side of the cylinder, or becomes a billboard when it would
  be occluded.
- **Top files:** at mid-zoom the top N files by centrality per island get labels, placed greedily in screen space so
  no two overlap. N grows as you zoom in.
- **Built as projected SwiftUI overlays** (as the hover card is), so they're crisp, cheap at ≤ 40 labels, and readable
  through the accessibility tree. Assistants can then find them with the UI pointer, keeping agent parity.
- **Principle:** recognition rather than recall (#6).
- **Test:** label placement unit test (no overlaps, priority kept). AX test: the channel names are present at
  mid-zoom.

### C3 · QA-07 Framing that fits (S, repro first)
- **Change:** `cameraFrame` fits the box's **projected** bounds to 55–65 % of the viewport height **below** the top
  HUD column (its height comes from A3). The pad becomes a fraction of the box.
- **Test:** frame a 30-LOC file and AppModel.swift (3,368 LOC); both land within 55–65 % of the safe area.

### C4 · QA-12b Devnions stay on land (S)
- **Change:** a devnion's next target is on its current island. Crossing to another island is a short **hop** that
  fades out and back in, never a walk over water.
- **Test:** simulate 10 s of walking; feet height is always a plate's top face, or the devnion is fully faded.

### C5 · QA-11b Island links count what you see (S–M, repro first)
- **Repro:** run `BaseClustering.cluster` on this repository's CodeGraph and expect `links.count > 0`.
- **If it is the import-preference rule:** within one Swift module, bundle the call edges alongside the import
  edges, and keep imports as the stronger evidence.
- **The header says what it counts:** "12 islands · 9 island links". Ego arcs on a selection are never counted.
- **Test:** this repository's partition has more than 0 island links, and they match the drawn bundles.

---

## 6. Phase D: CodeFlow (missing feature: explain a feature in one call)

**Why:** explaining one feature took the QA agent about 30 calls. It **permanently changed the person's saved
layout**: 7 slabs, 5 styles, sprays and notes. That is a trust problem as much as a speed one.

| Task | What ships | Notes |
| :-- | :-- | :-- |
| **CF-01 Temporary view (lens)** · L | `ViewLens` = slabs + styles + dim set + link filter, applied **at build time on top of** the overlay and legend. It is never written to `overlay.json` or the legend. Exit restores nothing, because nothing was changed. **Keep** merges it in through the normal paths as one undoable change. | This alone fixes the "explain mutates my layout" problem. Every existing tool gains `lens: true`. |
| **CF-04 `present_code_flow`** · M | One call: `title`, `mode` (`ephemeral` \| `persist`), `lens`, `steps[]`. Every id is validated **before** anything changes, and unknown ids are returned in one list. One scene rebuild, then step 1. Companions: `code_flow_step`, `end_code_flow(keep:)`. | Ids: `file:` `fn:` `dir:` (exists in `StructureGraph`) plus `slab:<name>` and `base:` resolved to island focus points. **ToolClass:** ephemeral = view (no `why` needed); persist = a change (needs `why`, permissions, Pending). |
| **CF-03 Player** · M | A bottom-centre bar: ◀ · ▶/❚❚ · "Step 2 of 5" · caption · Speed · **Keep** · **Exit** (Esc). Keys: ←/→/Space/Esc. Each step flies the camera, highlights, and opens Code at the line. | Lives in the HUD system from A3, clear of the minimap. Every control is `pointable`, so an assistant can drive it by name. Principle: user control and freedom (#3); feedback. |
| **CF-02 Data flow** · L | A new `DataFlowPass`: beads travel along the step's edges, coloured per hop, with a projected "what travels" pill at each hop's midpoint and a "what it does" badge on each node. Everything outside the flow dims to 15 %. | With **Reduce Motion** on, it steps a static arrowhead highlight instead of moving beads. Never blocks MCP: animation state lives on the render side (MCP render-decoupling rule). |
| **CF-05 Saved flows** · M | `.verbinal-code/flows/<slug>.json`, committable, byte-deterministic like `overlay.json`. A **Flows** right-panel tab lists and replays them without an assistant. | Uses the repo-metadata store and the right-panel-tab convention. |

**Order:** CF-01 → CF-04 (steps = camera + highlight + caption) → CF-03 → CF-02 → CF-05. The first three are useful
before any animation exists.

---

## 7. Phase E: Git glow (missing feature: what's in flight, on the board)

Today the board shows past commits (amber cages, `highlight_commit`). It doesn't show the working tree.

| Task | What ships | Notes |
| :-- | :-- | :-- |
| **GIT-01 Status + changed functions** · M | `git status --porcelain=v2 -z`, plus `git diff -U0` and `git diff --cached -U0` hunks mapped to `file:` **and** `fn:` through function line ranges. Refreshed, debounced, from `WatchController` and on `.git/index` changes. Runs through `GitRunner`, off the main actor. | Works in the sandbox the same way `GitTimeline` does today. |
| **GIT-02 Glow channel** · M | A per-instance `gitGlow` (rgb × intensity, w = pulse phase) **appended** to the instance struct (stride 112 → 128; layout `static_assert`s updated). It is capped before bloom so the glyph's shape still reads. **Partly staged** = a split rim (gold + orange). | It replaces the History amber cages with the same glow, so one visual language covers both. |
| **GIT-03 Settings** · M | **Settings ▸ Git Glow**: per state, colour, intensity, Pulse and Show, plus Reset. A legend chip appears while the glow is on. Persisted per user. | Colour is **never the only cue**: staged is a steady rim, unstaged breathes (static under Reduce Motion), and the hover card says "Staged · 3 hunks". Default palette checked for colour-blind separation. |
| **GIT-04 History + MCP** · S | History scrubbing uses the glow. MCP gets `get_git_status` (a read) and `set_git_glow` (a view setting). A CodeFlow step can turn the glow on. | |

**Order:** GIT-01 → GIT-02 → GIT-04 → GIT-03.

---

## 8. Recommended sequence

1. **Phase 0 + A** (fixture, 6 small fixes): one session.
2. **Phase B** (P0 readability): B1 → B3 → B2 → B4. B1 makes B2 measurable, and B4 is the largest.
3. **Phase C** (P1): C3 → C4 → C1 → C2 → C5.
4. **Phase D** (CodeFlow), then **Phase E** (Git glow).

**Release fit:** do A–C before the App Store screenshots and review build. The board is what the product page and
the reviewer see first. D and E are post-1.0 features.

Every phase ends with the pointer harness, `qa_test/run_qa_scene.py` captures compared with the report's two, and
the pre-push gate.

---

## 9. Decisions needed

1. **Untracked files (GIT).** The report calls them "skipped", cold blue. I recommend treating them as **new working
   changes**: orange with a "new" badge. Cold blue would then mean ignored or `skip-worktree` files that are still on
   the board.
2. **Git glow on by default?** I recommend on when the repository has uncommitted changes, with a one-click toggle in
   the toolbar's lens group.
3. **CodeFlow `persist` mode.** Should an assistant be able to save a flow straight into the repository's
   `.verbinal-code/flows/` (a change: `why` + permission), or only the person, through **Keep**?
4. **The QA captures** (5 MB of PNGs in `qa_reports/`): commit them, or keep only the Markdown in git?
