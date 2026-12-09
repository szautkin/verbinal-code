# Focus → Dissect a slab · devnion toggle · Blueprint presenters — dev plan

Date: 2026-12-08 · Branch: `feat/scene-graph` · Local commits only (no push)

Three notes from the user:

1. Improve the flow from the overview (Optimized or Detailed) to **focus on one slab and dissect it**.
2. **Turn devnion walking on and off** from the bottom-right view panel, with an icon that looks like our little dudes.
3. A **second kind of dude, holding a pointer stick instead of a laptop**, for Blueprint mode only.

Grounding: Norman (discoverability, signifiers, mapping, feedback, a way back) and NN/g (#1 visibility of status, #3 user control and freedom, #4 consistency, #6 recognition rather than recall).

---

## What exists today (measured in code, 2026-12-08)

| Gesture | What it does now |
|---|---|
| Click an island | `selectPicked(.base)`: `focusPlate` glides the camera **target** (no fit). It also **selects every file on the island** (254,893 on Chromium's third_party, shown as a haze) and opens the Slabs tab. |
| Double-click an island | **The same as a click.** `openInCode(.base)` → `selectPicked`; nothing deeper happens. |
| Right-click an island | Select / focus, Move / rotate, plate shape. In Optimized: Ungroup / Regroup super-shape clusters. |
| Island card (hover or pin) | Focus (fit), Show files, Explain, Copy for an assistant; landmarks; links in and out (jump). |
| Going into an island | MCP only: `enter_island` reads the island's files on demand (federations) and builds its call graph. A too-large island opens into folder islands (`openFolder`), which re-lays out the whole archipelago. Optimized: double-click a super-shape to ungroup it, one cluster at a time. |
| Inside an island | Districts (folders) are packed as neighbourhoods, coloured, and named by zoom, but they **can't be picked, focused, or separated**. |
| The way back | `camera_back` (B), Center & Fit (F). No "where am I / step out". |
| Devnions | `showPeople` (View menu ▸ "Little Developers ✨", MCP `set_people`). Ambient walkers roam file and function boxes within their island; an MCP read sends one to look (`walkerVisit`). There is **one kind**: a hoodie, glasses, and an open laptop (`PersonMesh`, parts 0–7). |
| Bottom-right panel | Projection globe · Detailed / Optimized (cathedral / house) · zoom ± · Center & Fit. |

**The gap.** Getting from "the world" to "inside one slab, part by part" is either invisible (MCP-only verbs) or global (folder islands relayout everything). Clicking already makes a 250k-file selection. There is no stage, no next level, and no way back.

---

## The flow we want: a map you zoom into, one level at a time

Four levels, each reached the same way and left the same way (consistency, mapping):

```
World ──click──▶ Island (focused) ──double-click / Dissect──▶ Island dissected ──click a district──▶ District ──double-click a building──▶ Code
  ▲                    │                          │                                   │
  └────────── Esc / B / breadcrumb "World › chrome › browser" steps out one level at a time ──────────┘
```

- **Focused** (one click): the camera *fits* the island, the other islands dim (`focusDim`) and their names quiet, the island card pins, and a breadcrumb appears. **No mass selection**: focusing is not selecting. "Select its files" stays one click away in the card.
- **Dissected** (double-click, the card's **Dissect**, the context menu, Return, or MCP):
  - **The stage**: the other islands fold away, the same fold a walk-through step uses.
  - **Detail where you look**: in Optimized, this island alone draws Detailed, while the rest of the world stays folder shapes.
  - **Feedback**: a federation reads the island's files on demand, and the island says so ("reading 5,698 files…", then "N functions · M calls").
  - **Districts become things**: hover outlines one, click focuses it.
  - **Explode**: the districts separate into floating sub-plates, an exploded CAD view, animated with the rebuild morph. This is the literal *dissect*.
- **District** (click a district): the same mechanics one level down. The camera fits the district, the sub-districts are named, and the district card shows files, lines, landmarks and links inside the island.
- **Building** (double-click a file): open it in Code, as today.

**Way back** (freedom, #3): Esc and B step out one level, a breadcrumb segment jumps to that level, and the camera returns to the pose it had there.

---

## Phases (each one committed, always green)

### Phase 1 — Devnion toggle in the bottom-right panel (small)

- **Icon**: `DevnionIcon`, a drawn `Shape` like `CathedralShape` (SF Symbols has no minifig): a boxy head with a glasses band, a hoodie body and the laptop. In the Blueprint layer it draws the presenter, with the stick instead of the laptop.
- **Placement**: a single toggle under the cathedral/house pair. Lit cyan when on, like the projection globe's active state. Tooltip: "Little developers walk the code — on" (Blueprint layer: "Architects point at the plan").
- **Wiring**: binds `showPeople` (persisted; View menu, Settings and `set_people` stay in sync, one source of truth). Toggling off removes the walkers at once, with a short fade.
- **Parity**: add a row to `docs/agent-ui-parity.md`; `get_current_view` gains `people: on/off` (it already reports `people`).
- **Tests**: toggle round-trip, MCP parity matrix, and a snapshot of the panel (the icon reads at 15 pt).

### Phase 2 — Blueprint presenters: the dude with a pointer stick

- **Mesh**: `PersonMesh.makePresenter()`. It shares the body (legs, torso, head, glasses), has **no laptop**, holds one arm raised with a **long thin pointer stick**, and wears a light cap so it reads as "the architect" at a glance.
  - New part tags: `pointer` (8) and `cap` (9). These are appended so `PersonVertex.part` keeps its meaning.
- **Animation** (vertex shader, by part):
  - an idle sway;
  - a **point**: the stick arm lifts toward the target and taps twice;
  - a slight lean;
  - the stick tip glints softly (emissive), with no laptop screen glow.
- **Who appears where** (one kind per ground, never mixed on one piece):
  - Blueprint layer: **presenters only**, walking between blueprint parts (`slab:bp-*`) and containers. They stop beside a part and point at it.
  - Code layer: laptop developers, as today.
  - Both layer: presenters on blueprint parts, developers on code islands. *(Decision D3.)*
- **Behaviour hooks**:
  - when an assistant reads or edits a blueprint part (MCP), a presenter walks to it and points (the presenter's `walkerVisit`);
  - during a blueprint walk-through or code-flow hop, one presenter stands at the current hop and points along the wire.
- **System**: `PeopleSystem` gains a `Kind.presenter` and a second mesh and pipeline pass (same instance layout). Board targets for presenters are built from blueprint picks with `PeopleSystem.targets(of:)`, off-main as today.
- **Tests**: mesh bounds (the stick stays within the footprint budget); presenters appear only on blueprint ground; a toggle-off clears both kinds; snapshot.

### Phase 3 — Focus is a fit, not a mass selection

- A single click on an island: `focusPlate(fit: true)`; others dim and their labels quiet; the card pins; the breadcrumb appears.
- Stop selecting all the island's files on focus. The card's **Show files** (and ⇧-click, today's additive path) still selects them.
- `focus_base` (MCP) follows the same rule. It answers the island's numbers instead of "N files selected". *(Decision D4: this changes a long-standing behaviour.)*
- A **breadcrumb bar** (top left, under the window title, clear of the status column): `World › chrome`. Each segment is a button; Esc and B step out.
- `FocusPath` model (world / island / district / file) is the single source of truth for the breadcrumb, Esc, `get_current_view.focus` and `camera_back` per level.

### Phase 4 — Dissect: the island becomes the stage

- **Entry**: double-click an island (today a no-op beyond select), the card's **Dissect** button, the context menu "Dissect “chrome”", Return when focused, MCP `dissect_island`.
- **Isolate**: the other islands fold away (the spotlight fold, flag `0x200`, eased) and their names go. The camera fits the island with room for the exploded view.
- **Detail where you look**: in Optimized, the dissected island is pinned Detailed. It joins `streamingPinnedIslands`, and its folder super-shapes give way to buildings. The rest stay shapes. *(Engine: an island-level override set in the build request.)*
- **Read on demand**: on a federation, `enterIsland` → `analyzeIslandOnDemand` (exists). Progress shows on the island pill and the card ("reading 5,698 files…" → "312 functions · 1,048 calls"). An island over the call-graph limit reads district by district as each district is focused, not as a whole.
- **Explode** (toggle in the card and the context menu, `dissect_island(explode: true)`; *Decision D2*):
  - districts at the first meaningful level, the same set the labels name, become **sub-plates**;
  - each is pushed out from the island centre along its own direction, proportional to its distance, and lifted a little;
  - it glides there with the existing morph;
  - layout only: no file moves on disk, nothing is persisted.
  - Implementation: per-district offsets layered on `memberFileOffsets` for the dissected island only, plus per-district plate stand-ins so each sub-plate has a ground.
- **Exit**: Esc / B / breadcrumb `World`. The fold eases back, the explode collapses, and the camera returns.

### Phase 5 — Districts you can pick, focus, and read

- **Picks**: a district has a pick target (`HoverTarget.district(island, path)`). Its box is the union of its files, already computed for its label; it's a backdrop pick, so a building on top still wins.
- **Hover**: a thin outline around the district's footprint, the same `EdgePass` the selection uses, plus its pill (name · files).
- **Click**: focus the district. The camera fits it, sibling districts dim, the breadcrumb reads `World › chrome › browser`, and the **district card** shows files, lines, landmarks, git changes, and links in and out within the island.
- **Double-click**: dissect the district (sub-districts explode), recursively down to the depth the tint and the names already use (5).
- **MCP**: `focus_district`, `list_districts(island)`, `step_out`. These go in the parity doc, and `get_current_view.focus` reports the path.

### Phase 6 — Validate on real repos

- **Chromium (Show all, both modes)**: World → third_party → dissect → blink → web_tests → a file and back.
  - Main thread stays at the ~55 ms floor and the GPU under 10 ms.
  - The read progress is honest.
  - Esc returns every level.
- **verbinal-code (small)**: the same flow. A small island explodes into its folders, and presenters appear in the Blueprint layer.
- Captures for each level go in `dev_info/qa_reports/`; memory gets updated.

---

## Decisions for you

- **D1 — Order.** I'd ship Phase 1 (toggle) and Phase 2 (presenters) first: small and independent. Then Phases 3 → 5 (the flow), and Phase 6 to close.
- **D2 — Explode on by default when dissecting?** I'd say **off**: dissect isolates and goes Detailed, and *Explode* is one click away (card and menu). An exploded view is striking but moves things; the person should ask for it.
- **D3 — The Both layer.** Presenters on blueprint parts and developers on code islands at the same time? Or presenters only in the Blueprint layer (your note: "blueprint mode only")? I'd go with **Blueprint layer only**, to match your note.
- **D4 — Focus stops selecting the island's files.** It's a behavioural change (click, `focus_base`), and it removes the 250k-file selection that drowned big islands. "Show files" stays one click away. OK?
- **D5 — Double-click on an island becomes "Dissect".** Today it only re-selects. OK?

---

## Status — 2026-12-08: all six phases shipped (local commits, not pushed)

| Phase | Commit | What shipped |
|---|---|---|
| 1 | `05a2155` | Devnion toggle under the render pair (drawn `DevnionIcon`; the Blueprint layer shows the architect). |
| 2 | `f7ea547` | The architect: hard-hat cap, raised pointer stick with a glowing tip; Blueprint layer only (D3); stands on parts and points. |
| 3 | `2f9ea74` | Focus is a fit, not a selection (D4); `FocusPath` + breadcrumb; Esc / B / ‹ step out; `step_out`, `get_current_view.focus`. |
| 4 | `0698543` | Dissect (double-click, D5; card; menu; Return; `dissect_island`): the island is the stage, opens in place, reads on demand. Explode (off until asked, D2) re-packs each district on its own plate. |
| 5 | `833152d` | Districts are things: pieces and big-island footprints pick, hover-outline, focus (breadcrumb panel: numbers + landmarks), dissect recursively; `list_districts`, `focus_district`. |
| 6 | (this) | Validated on Chromium (both modes) and verbinal-code; fixes below. Captures + run logs: `qa_reports/2026-12-08-dissect/`. |

**Where the build differs from the plan.**
- *Isolate*: shipped first as "the rest recedes to grey"; since 2026-12-09 (follow-up below) the rest of the world **folds away and is not drawn**.
- *Explode* draws no slab for the exploded island: the pieces are the island. An emptied slab only showed the water's quad fighting its top face.
- A folder holding ≥ 90% of an island is split into its own folders (verbinal-code's `native/Sources` → Shell, Render, MCP…); one at 83% (blink in third_party) stays the hub.
- The district card is a panel under the breadcrumb (numbers, git changes, three landmark files). **Not done:** links in and out *within* the island.

**Measured on Chromium, Show all (main-thread wait = MCP round trip; floor ≈ 55 ms).**
- Detailed:
  - before the Phase 6 fixes: dissect 1.86 s, focus blink 1.2 s, a 4.4 s wait after going into web_tests;
  - after: dissect 0.26 s, focus 0.27 s, every other step at the floor.
  - One ~1.9 s stall remains, once, when blink's on-demand read lands. It's the existing cost of any federation read landing: links are re-bundled and the partition re-applied on the main actor.
- Optimized: every step 54–165 ms.
- GPU:
  - Optimized: 2.9–9.5 ms;
  - Detailed: 8.7–17.4 ms (the densest district close-ups exceed the 10 ms target; the receded world was still drawn — no longer, see the 2026-12-09 follow-up).
- verbinal-code: every step 51–75 ms; GPU 3.4–7.8 ms.

**Phase 6 fixes.**
- The pinned card's per-frame scan of 500k picks.
- The Slabs panel sorting 254k paths, and rebuilding the code graph for a row icon, on every render.
- 500k UserDefaults reads in `computeIslandReaches`.
- `islandFiles` listed twice and uncached.
- A district read under one already being read.
- A district read's re-classification, now done off the main actor.
- Labels narrowed to the focused district.
- The island card unpinned inside a district.
- The progress bar centred on the layer switch.
- Honest answers for folders with nothing to take apart.

**Next, if wanted.**
- ~~Cull (not just grey) the receded world in Detailed.~~ Done 2026-12-09, below.
- Move the federation's link re-bundle off the main actor.
- District card links in and out.

## Follow-up 2026-12-09 — the rest of the world off the stage

The user asked: when we dissect and explode a slab, can the other slabs stop being drawn, to offload the system?

**What it does.**
- Dissecting an island takes every other island off the stage:
  - its plate, buildings, packages and sky channels **fold away** on the spotlight's ease (the same fold packages already used, now bit `0x1000`);
  - once folded, `cull_instances` leaves them out of **every** list: camera, shadow map and floor reflection (`GPUCullParams.offStage`).
- Stepping out unfolds the world on the same ease. Under Reduce Motion it cuts.
- A focused district's sibling districts still recede to grey: they are the stage's own context, not the world.
- What isn't an instance goes the same way, all from one footprint, `Renderer.stageBox` (no second scan of the picks):
  - the ground shadow under each plate;
  - the amber collision rings;
  - painted names (an island's own by owner, the rest by where they are painted);
  - slab outlines;
  - links.
- Devnions walk only on the stage (`PeopleSystem.setStage`). Walkers elsewhere leave; an assistant's read off the stage sends no one into the void.
- Pick, hover, fit and `pickBoxes` skip the off-stage world.
- The minimap keeps the whole map: the stage is lit, the rest is an outline only.

**Why not rebuild the board without the other islands?** A rebuild costs seconds on Chromium and loses the instant way back. The fold + cull is free to enter and leave; only the instance memory stays.

**Measured.**
- `HugeWorldRenderProbeTests.testDissectedStageBudgets`: Chromium's real board, offscreen 1600×1000, every pass. World on vs off the stage, interleaved A B A B, median of 10.
  - A mid-size island (`tools`) with the big ones behind it: **2–4× less GPU**.
    - Framed low: 7.8 → 2.3, 9.3 → 2.5, 5.2 → 2.4, 3.9 → 2.1 ms.
    - Close-ups: 5.4 → 3.5, 7.2 → 4.6, 6.3 → 4.5 ms.
  - third_party (half of Chromium, so the stage is the cost): framed low 27.7 → 22.0, 26.2 → 21.0, 31.2 → 24.9, 24.1 → 20.6 ms. Its close-ups had nothing else in view: unchanged.
  - Part of the saving shows with the **same** count on camera (253,526 → 253,525): the world was still drawn into the shadow map and the reflection.
- Live (`dissect.py`, Detailed, instances the camera draws):
  - district 290,042 → 253,535;
  - web_tests 325,920 → 293,693;
  - exploded 322,805 → 293,712;
  - blink apart 303,458 → 275,314;
  - back at the world: 543,485 both times.
- Live GPU ms aren't comparable across runs: another Verbinal (a Debug build from Xcode) shared the GPU during this one.
- Captures (before/after) and the run: `qa_reports/2026-12-09-offstage/`.

### Follow-up 2 (same day) — every connection, and the architects' size

The user saw strings trailing a dissected island when moving it, asked whether every connection had been considered, and
asked for Blueprint devnions in the code layer's proportion and one devnion icon for both layers.

**Not every connection had been considered.**
- The live drag re-took ALL links and ground shadows when it began, so the world's links rode back in, stretched.
- A selected file's beams were never limited to the stage.
- Drag snapping lined up with islands no longer drawn.
- And clipping a link piece by piece left the near half of every link to a folded island hanging over the stage.

**Fixed by rule, not by producer.**
- Every line overlay that is plain geometry clips itself to the stage (`EdgePass.clip`, set in one place, `rebuildStageOverlays`): links, selection beams, cycle cages, walk-through arcs and beads, district and selection outlines, drag guides.
- A live drag of the stage clips to where it was ∪ where it is (`GroundRect.carried`), so its own lines ride along.
- A link is judged WHOLE: `LineSeg.joinsNext` marks the pieces of one line. The arc, floor-routed, strand, beam and walk-through producers set it; ride, rotation and dimming keep it.
- Owned overlays (collision rings, slab outlines, painted names) go by their island's key.
- Ground shadows come from one `stagedGlows`, the drag's included.
- Snapping sees only the stage.
- Checked on Chromium: the dissected island moved with a file selected. The before/after captures are `chromium-moved-dissected-{before,after}.jpg`.

**Architects.**
- They stood on TOP of each part's hologram. The ghost's pick runs from its base up, and the walk table read its top. Now they stand at the foot.
- They were developer-sized (1.7) beside ~10-high holograms. Now they are `PeopleSystem.partShare` (0.6) of the median part, as a developer comes to about half of the buildings the eye reads. Matched by eye on side-by-side renders (`architect-at-a-part.jpg`, `developer-among-buildings.jpg`).
- Their stride, arrival radius and stand-off scale with them.
- The bottom-right toggle shows the developer on every layer. Its tooltip still says who walks (architects on the Blueprint layer). The 3D figures stay distinct.

