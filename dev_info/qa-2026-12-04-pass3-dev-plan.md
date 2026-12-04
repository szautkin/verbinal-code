# QA pass 3 (2026-12-04) — dev plan: fixes and missing features

**Source:** [qa_reports/qa_pass3_report.md](qa_reports/qa_pass3_report.md), with three captures:
[Clean Architecture, step 1](qa_reports/qa_pass3_clean_arch.png),
[the 5W+1H story, step 6](qa_reports/qa_pass3_story_step6.png) and
[the clipped name over the slab below](qa_reports/qa_pass3_decal_clip_bleed.jpg).
- The tester ran a Debug build (2026-12-04T12:56Z) on this repository: 643 files, 188 MCP tools.
- All 7 pass-2 tickets were verified fixed.
- The tester's two walk-throughs were not saved (`.verbinal-code/flows/` still holds only pass 2's). Phase 0 rebuilds
  them from the report.

**What this pass found.** Pass 2 gave islands a height. Pass 3 shows what goes wrong once islands stand above each
other:
- names printed in mid-air, over the island below;
- stacked islands running into each other;
- a camera that ends up behind a tier;
- a name lookup that can't tell a set-aside slab from the one on the board.

The report's Part 3 asks the board to explain itself at a glance:
- names with numbers;
- a card that explains an island;
- status pills that answer when clicked;
- a key.

**Branch:** feat/scene-graph. One always-green commit per item. **Commits stay local:** nothing is pushed until the
GitHub Actions minutes are back. The pre-push gate is run by hand.

**Design rule (standing):** every UI decision cites Norman or an NN/g heuristic:
- Norman: signifiers, mapping, feedback, constraints, conceptual model.
- NN/g: #1 visibility of status, #3 user control, #4 consistency, #5 error prevention, #6 recognition rather than
  recall, #7 flexibility, #8 minimalist design, #9 recovering from errors.

Engineering follows The Pragmatic Programmer:
- DRY: one representation of each fact.
- Orthogonality.
- Reversibility.
- Tracer bullets.
- Crash early: a tool says exactly what it did or why it didn't.
- Test ruthlessly.
- No broken windows.

Standing decisions still hold:
- No architecture is built into the app.
- Everything the person can do by hand, an assistant can do by tool, and the reverse.
- Mac keys and undo work on the board.

---

## 1. Triage: what the code says about each finding

Every finding was checked against the source before planning.
- **Confirmed** means the cause is in the code at the line given.
- **Measured** means the numbers were taken, not estimated.

| ID | Verdict | Cause in the code | Size |
| :-- | :-- | :-- | :-: |
| **QA3-01** `lens.changes`: "ambiguous" | **Confirmed, and wider than reported** | `resolveIslandKey` lists every slab, set aside or not (`AppActions.swift:1096`). A walk-through sets the person's slabs aside by turning them off (`CodeFlowActions.swift:177-180`), so the saved "Analysis" and the view's "Analysis" both match. **The wider, silent half:** step ids (`focus`, `highlight`, hop ends) go through a second resolver, `islandKey`, which takes the **first** slab with that name (`CodeFlowActions.swift:241-247`). That's the set-aside one. So the step frames, spotlights and draws its hop arcs (`BoardViewport.swift:483`) against an island that isn't on the board, and no error appears. | S |
| **QA3-02** elevated names bleed onto lower slabs | **Confirmed; the cause differs from the report** | The name is not left at y = 0. It is printed at the island's own height, "on the water" just in front of the plate (`BoardScene.swift:992-1009`, `elev + 0.04`). On the water that is right. Above the water there is nothing under it: the name hangs in the air. Seen from above, it lies over whatever is lower, because decals are hidden only behind nearer things (`DecalPass.swift:6-8`). | M (with spec A) |
| **QA3-05** the camera behind an underground disc | **Confirmed: three causes. "Not dimmed" is wrong.** | (1) A step keeps whatever angle the camera had: framing changes only the target and distance (`CodeFlowActions.swift:268-270`, `Camera.swift:423`). So step 1 looks different after step 6 than when first reached. (2) Nothing checks what stands between the camera and the step. (3) The spotlight **does** mark packages as outside the step (`Renderer.swift:309`), but it dims by darkening and greying. An opaque thing made darker is the black wall in the report. | M–L |
| **QA3-06** names clipped, captions jagged | **Confirmed, measured** | The caption is fitted to its 512-px texture at a 100-pt reference size, then drawn smaller with the same fixed 14-pt letter spacing (`SprayTexture.swift:162-166`). Measured: "HUMAN UI SHELL" draws 566 px wide, so 27 px is cut from each side, taking the H and the L. "APP ORCHESTRATOR" is 600 px: 44 px cut from each side. Names longer than about nine letters clip. The jaggies have a second cause: a one-line name in a square 512² texture uses only a thin band of it, sampled with no mipmaps (`DecalPass.swift:68`). | S |
| **QA3-03** `check_dependencies` repeats file pairs | **Confirmed, and wider** | One row per call or import edge (`DependencyModel.swift:40-43`). The tool keeps the first 50 rows (`DependencyActions.swift:64`), so repeats push real pairs out of the answer. The island card's break rows count edges as files: "36 files" for 3 pairs (`DependencyRulesSection.swift:98`). | S |
| **QA3-04** title cut short; backticks shown literally | **Confirmed** | The walk-through bar is capped at 600 pt (`CodeFlowPlayer.swift:28`). Captions are plain strings (`:94`). | S |
| **QA3-07** several `under` folders per slab | **Missing** | `GroupRule.under` is one string (`SceneOverlay.swift:213`), shared by slabs and groups. **Also:** the server's argument check skips any schema whose `type` is a list (`MCPServer.swift:1018`). "A string or an array" must be taught to the check, not just declared. | M |
| **Spec A** name pill | **Missing; the parts exist** | The board's names are already real text drawn over it, with precedence and keep-clear rules (`BoardLabelsOverlay`, `BoardLabels.place`). They name sky channels, packages, files and hops. Islands aren't among them. | M |
| **Spec B** slab card | **Partly exists, in two drifting copies** | `PlateCard` (bases) has why-it's-an-island and links in and out. `SlabCard` (slabs) has a file count and its claim rule, and no links (`PlateCard.swift`). Neither shows tags, functions, git state, rule breaks, cycles or landmark files. | M–L |
| **Spec C** clickable status pills | **Missing** | The status column is read-only by construction (`BoardTopHUD.swift:64`). Only the hidden-islands pill takes a click. | M |
| **Spec D** board key | **Missing** | The git pill is the only key on the board. | M |

**Found while checking:**

| ID | What | Where | Size |
| :-- | :-- | :-- | :-: |
| X-1 | **Stacked islands run into each other.** A plate's packages hang 6 units below it (`Glossary.swift:12`) and its buildings rise above it. Settling and the collision rings treat two islands 4 or more apart in height as clear (`IslandSeparation.swift:89,98,110`). In the step-6 capture, the upper tier's packages stand inside the lower tier's buildings, and no amber ring says so. | `IslandSeparation.swift` | M |
| X-2 | **A temporary view doesn't put tier visibility back.** `ViewLens.Snapshot` doesn't save `visibleTiers` (`ViewLens.swift:26-37`). A flow that hides the underground with `set_tier_visibility` in `lens.changes` leaves it hidden after Exit. | `ViewLens.swift` | S |
| X-3 | **Two resolvers for island names**, with different rules: `resolveIslandKey` (tools) and `islandKey` (flow ids). This is the root of QA3-01's silent half. | as QA3-01 | in A1 |

Sizes: **S** = under half a day, **M** = 1–2 days, **L** = 3–5 days.

---

## 2. Phase 0: the pass-3 scenes, measured before any fix

1. **Two fixtures rebuilt from the report**, played in the QA scene's throwaway clone. The QA scene's saved slabs
   include "Analysis", so the collision in QA3-01 reproduces as reported.
   - `qa_test/fixtures/clean-arch-3-tiers.json`:
     - view slabs on three tiers (y 0, 12, 24), one of them named "Analysis";
     - `lens.changes: set_island(id: "Analysis", …)`;
     - `slabsOnly`;
     - the two hops from the capture, "Agent Commands" and "CodeGraph".
   - `qa_test/fixtures/story-5w1h.json`:
     - eight steps;
     - twelve slabs on three tiers whose footprints overlap, as in the step-6 capture;
     - hops "3-Strata Geometry" and "60fps Metal Frame".
2. **`code_flow_step` reports what the camera sees:** `view: {azimuth, elevation, visible, blockedBy}`.
   - `visible` is the share of the step's subject with a clear line to the eye.
   - It comes from a pure function, `StepView.visibility`. That function casts rays from points on the step's
     parts and hop ends to the eye, against the board's pick boxes, and names what blocks them.
   - This is the tracer bullet for C1–C2, and feedback for the author from day one (Norman).
3. **`run_qa_scene.py` records today's numbers in §11:**
   - QA3-01: the `lens.changes` result.
   - QA3-05: `visible` for every step, arriving in order and arriving 1 → 6 → 1.
   - QA3-06: ink within 8 px of a caption texture's edge, for every island name.
   - QA3-02: names printed above the water with nothing under them.
   - X-1: islands whose height ranges overlap where their footprints do.
   - QA3-03: duplicate rows in `check_dependencies`.

**Done when:** every P1 shows as failing, in numbers.

---

## 3. Phase A: small fixes (six commits)

| # | Fix | Principle | Test that fails today |
| :-- | :-- | :-- | :-- |
| **A1 · QA3-01, X-3** | One resolver, `AppModel.resolveIsland(_:)`, used by every tool, every flow id and the hop ends. Islands **on the board** come first. A set-aside or turned-off slab answers only when nothing on the board has that name. An exact match beats a case-insensitive one. Two islands on the board with one name still fail and list both ids. | Consistency (#4): one name means one island everywhere. Crash early. | QA scene plus a view slab "Analysis": `lens.changes` `set_island(id: "Analysis", y: 12)` raises the view's slab; `focus: "slab:Analysis"` frames it and its hop arc is drawn. Two enabled "Analysis" slabs → ambiguous, both ids named. |
| **A2 · QA3-06** | The caption's letter spacing scales with its size, and it is measured as drawn, with a margin. The texture's shape follows the line: wide, not square, and the decal quad takes the same aspect. Mipmaps, and anisotropic sampling. | Legibility; visibility (#1). | "HUMAN UI SHELL" and "APP ORCHESTRATOR" have no ink within 8 px of either edge (today 27 and 44 px are cut). The caption texture has a full mip chain, and the sampler uses it. |
| **A3 · QA3-03** | A break lists each file pair once with its count: `{from, to, edges}`, heaviest first, up to 50 pairs, plus the totals. The panel and card say "3 file pairs · 12 calls". | Signal over noise (#8). | Two calls between one pair → one row, ×2. 60 edges over 3 pairs → 3 rows, totals 60. |
| **A4 · QA3-04** | **Title:** the bar grows to fit its title, up to the board's width less its margins. The title gives way last: "Temporary view · not saved" shortens to its icon first. The full title is the tooltip and the accessibility label. **Backticks:** shown as code in titles, step titles, captions and hop names. A flow file comes from a repository, so it is untrusted: a markdown link shows as text and is never clickable. | Visibility (#1). Match the real world (#2): code looks like code. | A 70-character title on a 1,020-pt board is not truncated. "`VerbinalCode mcp`" becomes a monospaced run, without the backticks. "[x](https://…)" has no link. |
| **A5 · X-2** | The temporary view saves tier visibility and puts it back on Exit. | Reversibility; user control (#3). | A view hides the underground; after Exit, all three tiers are on. |
| **A6 · QA3-07** | **Rule:** `under` takes one folder or several (a string or an array); a file matches if it is under any of them. One folder is still written as a string, so existing files don't change. Each folder must exist, or the call fails with a "did you mean". **Server check:** the argument check learns list types (today it skips them). **By hand:** the Slabs panel shows each folder as a removable token, plus "Add folder…". **Proof:** the layered recipe gives Presentation two folders. | Flexibility (#7); error prevention (#5). | `under: [a, b]` claims both. An overlay with one `under` re-encodes byte-identically. `under: 5` fails. A misspelled folder fails with a suggestion. Groups take the same. |

---

## 4. Phase B: island names readable from anywhere (QA3-02, spec A)

**B1 · A name pill for every island.**
- **What it is:** a new `.island` kind in `BoardLabels`, ahead of channels in precedence. It is anchored at the
  plate's front rim, at the island's own height.
- **What it says:** "● App Orchestrator · 15 files · 5.4k LOC".
  - The dot is the island's colour.
  - A small red dot is added when the island breaks a dependency rule.
- **Why real text:** it is crisp at any zoom and angle, never clipped, and in the accessibility tree, so an assistant
  reads what the person sees.
- **Placement:** the existing rules keep pills off each other and off the board's chrome.
  - Under a spotlight, islands outside the step keep their pill at lower contrast: they still orient.
- **Interaction:**
  - Hovering a pill shows the island's card; a click pins it.
  - Pills are the only part of the overlay that take a click; a drag that starts elsewhere still orbits.
- **Harness:** each pill is tagged `island.<key>`.

*Principle:* recognition rather than recall (#6); knowledge in the world (Norman).

*Test:*
- One pill per island on the board, at its plate's height; a hidden island has none.
- A 30-character name fits.
- Pills never overlap each other or the chrome.
- Under a spotlight, the pills of islands outside the step are dimmed.

**B2 · Lettering only where there is a floor.**
- A name or caption is printed on the water only for an island standing on it: height 0, not tumbled.
- An island above the water is named by its pill alone. Nothing is printed in the air.
- With pills on, the water lettering is off by default and stays a setting: Settings ▸ Board ▸ "Print island names
  on the water" (decision 1). When on, it uses A2's fixed texture.

*Principle:* mapping to the physical world: paint needs a surface.

*Test:*
- A slab raised to 16 gets no water label.
- GPU snapshot: the top of the slab below looks the same whether the upper slab's name is printed or not. This
  fails today.

---

## 5. Phase C: a step shows its subject, from any direction (QA3-05, X-1)

**C1 · A step looks the same however you reach it.**
- Each step has its own view direction:
  - `camera: {azimuth, elevation}` when the author gives one;
  - otherwise, the direction the walk-through opened with, kept with the flow like its `base`.
- Framing then fits target and distance, as now.
- The bar gains "Use this view for this step", the by-hand equivalent. `code_flow_step` and `save_code_flow` carry
  the camera too.
- The new key is checked strictly, like every other flow key (pass-2 A5).

*Principle:* consistency (#4). The camera is part of what a step says.

*Test:* steps 1 → 6 → 1 give step 1 the same pose both times.

**C2 · Nothing stands between the camera and the step.**
- From that direction, `StepView.visibility` (Phase 0) checks the step's subject.
- If something blocks it, nearby directions are tried in order: azimuth ±20°, ±40°, ±60°, then 10° and 20° higher.
  The first that shows everything wins; failing that, the one that shows the most.
- An authored camera is never turned. The result says what blocks it, as feedback to the author.
- `StepView.choose` is pure and tested without a window.

*Principle:* visibility (#1); feedback.

*Test:* on the story fixture, step 1 reached from step 6 has `visible` 1.0. Phase 0 records today's value.

**C3 · Under the spotlight, what isn't the step's moves aside instead of turning black.**
- Packages and sky channels of islands the step isn't about fold away.
  - The fold is eased; under Reduce Motion it cuts.
  - Folded things can't be picked.
  - Those of the step's own islands stay.
- Surface glyphs dim, as now.
- **How:** a build-time flag bit marks what hangs off an island. The vertex shader scales it toward where it hangs,
  by the spotlight amount it already has. No new uniform.
- **Opting out:**
  - `lens.spotlight: false` turns all of this off;
  - `set_tier_visibility` in `lens.changes` hides whole tiers, now put back on Exit (A5).

*Principle:* attention follows contrast, and an opaque thing made darker is still in the way.

*Test:*
- GPU snapshot at full spotlight: a package under an island outside the step covers 0 pixels; one under a step island
  is drawn.
- Picks skip folded instances.

**C4 · X-1 · Islands have a real height range.**
- An island spans from the bottom of its packages (when the underground tier is shown) to the top of its tallest
  building (and its sky channels, when shown).
- Settling and collision checks compare these ranges instead of |Δy| < 4.
- Unplaced islands move clear.
- Placed islands still never move: their collisions are ringed and named, e.g. "Application's packages reach into
  Domain's buildings by 2.3".
- `list_islands` reports each island's range.
- ⇧-drag gains one more snap: "just clear of the island below".
- The five recipes are checked to stand clear.

*Principle:* constraints with feedback. A collision is allowed and shown, never silently fixed (pass-2 decision).

*Test:*
- Two placed slabs stacked over each other 8 apart → a named collision; 20 apart → none.
- With the underground off, 8 apart is clear when the buildings fit.

---

## 6. Phase D: the card explains the island (spec B)

**D1 · One summary: `islandSummary(key)`.**
- name, kind, colour, tags;
- purpose: its caption (decision 5);
- numbers:
  - files, functions, LOC;
  - its files by git state;
  - rule breaks in and out;
  - cycles inside it;
- landmark files: the top 3 by the board's own landmark measure (links touching the file; ties go to LOC), the same
  measure that picks which file names the board shows;
- connections in and out: island, weight, rule verdict.

The pill's numbers, the card and the tool all read this one function. Assistants get it from
`list_islands(ids:, detail: true)` (decision 6).

*Principle:* DRY.

*Test:*
- On the QA scene, the numbers equal the partition's.
- Landmarks follow the board labels' order.
- Connections equal `effectivePartition.links`.
- `detail` for an unknown id fails.

**D2 · One card for every island.** `PlateCard` and `SlabCard` become `IslandCard`: a base and a slab are the same
kind of thing (pass-2 Phase C). Each keeps its editing rows.
- **Header:** colour dot, name, tag chips, SLAB or HUB.
- **Purpose line.**
- **Numbers strip:**
  - "15 files · 412 functions · 5,383 LOC";
  - then git counts, in the glow's colours;
  - then "2 rule breaks" in red, or "0 cycles".
- **Landmarks:** three files. A click opens one in the Code tab and frames it.
- **Connections:** in and out. A click focuses that island. A break shows red, with its rule's why.
- **Actions:** Focus · Show files · Explain.
  - Show files selects the island's files; the selection pill then lists them (E1).
  - Explain expands why this is an island (for a base, the clustering reason; for a slab, what it claims), plus the
    rules its tags fall under and its breaks. It also offers "Copy for an assistant" (decision 4).
- **Hover** shows the header, numbers and purpose. **Pinned** shows everything.

*Principle:* progressive disclosure; recognition (#6); one conceptual model.

*Test:*
- The card for a base and for a slab on the QA scene: every section present, with accessibility labels.
- A landmark click opens the file.
- The pinned card fits the board's height.

---

## 7. Phase E: status pills answer when clicked, and the board has a key (spec C, D)

| # | Change | Assistant equivalent |
| :-- | :-- | :-- |
| **E1** | "N selected" opens a list of the selected files and functions (name, folder). Clicking one frames it and opens its code. Clear empties the selection. A chevron on the pill shows that it opens. | `get_current_view` (selection) |
| **E2** | The git pill opens its files grouped by state, in the glow's colours. A click flies to the file and opens it. "Git glow settings…" is at the foot. | `get_git_status` |
| **E3** | The slabs-only pill says what's shown as well as hidden: "Slabs only · 12 slabs (310 files) · 11 hidden (333 files) · Show all". | `list_islands` |
| **E4** | **A key chip** at the bottom right of the board. It collapses, and the app remembers that. It lists only what is on now: **heights** in use, each with its islands' shared tags or names ("24 · ui, mcp — 12 · app — 0 · domain"); **link colours** when rules exist (allowed, no rule, break); **during a walk-through**, the beaded hop and "dimmed = not in this step"; **collision rings**, when there are any. Git stays out: its pill is already its key (decision 8). | `get_current_view` returns the same entries, so an assistant can say what the colours mean |

Each pill now takes clicks on its own; the gaps around it still pass clicks through to the board.

*Principle:* visibility of status (#1); recognition (#6); minimalist (#8): only what is active.

*Tests:*
- The popovers' rows equal the selection and the git status.
- A row click frames and opens.
- The key's entries for each state: rules on and off, walk-through, collisions.
- Pills take clicks; the gaps between them don't.

---

## 8. Phase F: verification and docs

- **Flow captures:**
  - The two pass-3 fixtures run through `run_qa_scene.py --flow`, with every Phase 0 number now passing.
  - Exit is still byte-identical on all four fixtures: these two and pass 2's two.
- **Pointer harness:** the island pills (`island.*`), the selection and git lists, the key chip, and the bar's full
  title.
- **Docs:**
  - `docs/agent-ui-parity.md`: rows for `list_islands` detail, the step camera, the key, and the pill lists.
  - `docs/architecture-recipes.md`: several folders per slab, and heights that clear packages.
- **Checks:** the full suite, the pre-push gate by hand, the Xcode app build.
- **§11 status:** every deviation from this plan, and a table against the report's three captures.

---

## 9. Order and size

| Phase | Items | Size | Why here |
| :-- | :-- | :-: | :-- |
| 0 | fixtures, `StepView.visibility`, today's numbers | ~1 d | Every later item is judged on these scenes. |
| A | A1–A6 | ~3 d | Cheap and independent. A1 and A2 are P1. |
| B | B1 → B2 | ~2.5 d | P1 (QA3-02). The pill must exist before the water lettering can step back. |
| C | C1 → C2 → C3 → C4 | ~4.5 d | P1 (QA3-05). A fixed direction (C1) before searching around it (C2). C4 needs the ranges C2's rays already use. |
| D | D1 → D2 | ~3 d | The pill's numbers (B1) start as D1's. B1 ships with a minimal count, then reads D1. |
| E | E1–E4 | ~3 d | Independent of C. E4's heights use C4's ranges. |
| F | captures, harness, docs, status | ~1.5 d | Closes the plan. |

About 18 days in all. The P1s (QA3-01, -02, -05, -06) are done by the end of C.

---

## 10. Decisions

**Defaults this plan uses unless the person says otherwise:**
1. **Island names:**
   - Pills replace the lettering on the water by default.
   - The lettering stays as a setting. It is fixed (A2) and printed only where there is water (B2).
2. **The spotlight folds** the packages and sky channels of islands outside the step, instead of darkening them.
3. **Step camera:**
   - It is the authored camera, or else the walk-through's opening direction.
   - The search turns at most 60° and lifts at most 20°.
   - An authored camera is never turned, only reported on.
4. **"Explain this slab"** explains from facts in the card. The app can't start an assistant's turn: MCP is called by
   the assistant. So the action offers "Copy for an assistant".
5. **The purpose line is the island's caption.** No new description field (YAGNI).
6. **Assistants read the card** through `list_islands(detail: true)`, not a new tool. 188 tools are enough.
7. **Height ranges:** placed islands still never move; their collisions are shown and named.
8. **The key chip leaves git** to the git pill.

---

## 11. Status — complete (2026-12-04)

Every item above is built, tested and committed on feat/scene-graph — **locally only**: nothing pushed (the GitHub
Actions minutes are out). 19 commits for this plan, 310a8cc … d6bd1e1, and this status (see `git log c77b9cb..`).

**Final checks:**
- Full suite: 1,272 tests, 0 failures (19 skips: the opt-in benchmarks and large-repository tests).
- The pre-push gate, run by hand: native tests, ParserKit tests, no tree-sitter in the binary, release perf budgets —
  all green.
- The Xcode app scheme builds with all of it.
- The on-screen pointer harness: **54 pass, 0 fail**, with 10 new checks for this plan's controls, found by their
  hand tags and pointed at as the person sees them: an island's name pill (`island.<key>`, spoken "Pointer slab,
  1 file · 1 LOC"), the selection pill that opens its list (`board.selection`), the git pill that opens its files
  (`board.git`), the board's key (`board.key`), the walk-through bar's whole title and its "Use this view for this
  step" button (`codeflow.useView`), and `code_flow_step(use_current_view:)`.
- `run_qa_scene.py --flow` on all four fixtures — **every step of every one sees all of its subject**, and after Exit
  the scene's slabs and the whole layout are back exactly:
  - `clean-arch-3-tiers` (pass 3): 24 / 0 — presents (it was refused), check_dependencies 174 rows, 174 distinct;
  - `story-5w1h` (pass 3): 45 / 0 — steps 1–8 at 100 %, step 1 the same pose after step 6;
  - `mvc-architecture-view` (pass 2's, the tester's): 26 / 0;
  - `layered-recipe-this-repo` (pass 2's): 27 / 0 — 113 break rows, 113 distinct.
  Captures: `qa_test/out/pass3-final-*`; before any fix: `qa_test/out/pass3-before-*`.

### Before and after

| What | Before (Phase 0) | After |
| :-- | :-- | :-- |
| QA3-01 | clean-arch refused: "Analysis" ambiguous | presents; `lens.changes` places the view's own "Analysis"; the step's focus, spotlight and hop ends aim at it (A1) |
| QA3-05, in order | step 3 19 %, step 4 0 %, step 8 90 %; one fixed angle | every step of both fixtures 100 % (C2, C3) |
| QA3-05, 1 → 6 → 1 | step 1 framed elsewhere the second time (and the first time 30 units off) | the same pose both times, on its file (C1) |
| QA3-06 | 7 of 16 names clipped (up to 44 px a side) | none: no ink within 8 px of a caption's edge, for any name (A2) |
| QA3-02 | 8 of the story's raised names printed in the air | none in the air; every island named by its pill at its own height (B1, B2) |
| QA3-03 | (not reachable) | 174 rows, 174 distinct; "N file pairs · M calls" (A3) |
| X-1 stacked | not said | stacked islands whose packages reach into the buildings below are rung amber and named in words ("…'s packages reach into …'s buildings by …"), and the key says what the ring means (C4, E4) |

**Compared with the report's three captures** (same scenes, rebuilt as fixtures — `qa_test/out/pass3-final-*`):

| The report's capture showed | Now |
| :-- | :-- |
| Clean Architecture step 1 (`qa_pass3_clean_arch.png`): the bar's title cut at "(3 Tie…" over an empty board | The whole title on one line; the bar as wide as it needs, up to the board |
| …no island named anywhere on the board | Every island in sight named by a pill with its numbers ("MCP Adapter · 32 files · 8.0k LOC"), the ones outside the step faded, a red mark on those that break a rule |
| …"2 selected", "1 new", "Slabs only · 12 islands hidden" — read-only | "2 selected ⌄" and the git pill open their lists; "Slabs only · 5 slabs (143 files) · 14 hidden (515 files)"; a key top right: the three heights and what stands at each, the beaded hop, the fade, the collision ring |
| The 5W+1H story, step 6 (`qa_pass3_story_step6.png`): the upper tier's black package discs standing in the lower tier's buildings | Other islands' packages folded away under the spotlight; the step's own island keeps its packages; the stacked pairs rung and named |
| (The report) stepping 1 → 6 → 1 swung the camera behind an underground disc | Step 1 looks the same however it is reached, and sees all of its files |
| The name bleeding onto the slab below (`qa_pass3_decal_clip_bleed.jpg`): "IUMAN UI SHELI" across App Orchestrator | No name in the air; with water lettering turned on, names are whole, mipmapped, on the water only |

| Item | Commit | Evidence |
| :-- | :-- | :-- |
| 0 · scenes + StepView | 310a8cc | Both fixtures rebuilt; `get_current_view.codeFlow.view` measured every number in the table above before any fix. |
| A1 · QA3-01, X-3 | 074cd0f | A view slab named like a saved one: `lens.changes`, focus, hop ends and spotlight all reach the view's; two on the board still fail, naming both. |
| A2 · QA3-06 | 2f731cd | Four long names, no ink within 8 px of the edge (27 and 44 px were cut); caption textures carry mipmaps. |
| A3 · QA3-03 | 8210bef | Three calls over one pair → one row ×3; the panel says "2 file pairs · 4 calls". |
| A4 · QA3-04 | 81d09ee | `code` → a code run without its backticks; a caption's link is text; the 70-character title fits a 748-pt bar. |
| A5 · X-2 | 24a11bd | A view hides the underground; Exit gives it back (and a person's own hidden tier stays hidden). |
| A6 · QA3-07 | 4a7cf5c | `under: [a, b]` claims both; one folder re-encodes byte for byte; `under: 5` / `["a", 5]` named; "src/rendr" → "did you mean src/render". |
| B1 · spec A | 2494883, e99e917 | One pill per island, at its own height, on the rim nearest the viewer; a 30-character name fits; hidden islands have none; a covered rim tries the others; the step's islands first. |
| B2 · QA3-02 | 4220f6e | A slab raised to 16, or tipped, prints no name; one on the water keeps it; off by default. |
| C1 · QA3-05, X-4 | 76334fd | 1 → 2 → 1 lands on the same pose after the person orbits away; a step waits for its board. |
| C2 · QA3-05 | 936a93f | A plate across the line of sight: the view turns until it sees everything; a step's own camera is kept and the block reported. |
| X-5 | 6b418c0 | Two islands stacked over each other: each owns the packages hanging under it. |
| C3 · QA3-05 | bdcd01f | GPU: under the spotlight another island's package leaves its spot to what is behind it; the step's island keeps its own; folded ones can't be picked. |
| C4 · X-1 | 822f9ff | Packages 6 deep over 2-tall buildings, 7 apart → "reach into … by 1.0"; 20 apart, or no packages, or the underground off → clear; ⇧-drag snaps just clear; the five recipes stand clear. |
| D1 · spec B | a488515 | Files, functions, lines, git, breaks, cycles inside, landmarks and connections on a fixture; `list_islands(ids:, detail:)` gives the same. |
| D2 · spec B | bbc6165 | Base and slab, one card; pinned taller than hovered and under 600 pt; Explain's rules and "Copy for an assistant". |
| E1–E4 · spec C, D | d6bd1e1 | The selection's rows (a function at its line), git groups by state, the slabs-only counts, the key's lines for rules on/off, heights, a walk-through; get_current_view's `key`. |

**Decisions, as taken:** §10's eight defaults, all as written.

**Where the build differs from the plan, and why — every one:**
- **A2:** the canvas is 1024 × 512 (2:1), not a narrower strip: one-to-two-letter names keep the size they had.
- **A3:** `check_dependencies`'s `files` changed shape — `{from, to, calls}` objects instead of "a → b" strings. The
  tool's description says so; nothing in the app read the strings.
- **A6:** the folder check covers create_group, update_slab and a walk-through's slabs too, and the Slabs panel
  refuses a folder with no files the same way (with the suggestion). `find_nodes` keeps its single `under`.
- **A1:** `slab:<name>` now names only a slab and `base:<name>` only a base (before, either prefix searched both).
- **B1:** the pill's numbers come from one pass over every island (`islandPillInfo`), not from D1's summary per
  island — a summary per island per build would walk the repository once per island. Same partition, same rule
  breaks, so the numbers agree. An island whose whole rim is covered by an island above it (clean-arch step 1:
  App Controller under MCP Adapter) has no pill: a name over a covered island misled (pass-3 capture).
- **B2:** the setting lives in the toolbar's Overlays menu beside "Names on the Board" (there is no Settings ▸ Board),
  not in Settings. The Tier-0 preview (a very large repository while it loads) still letters names on the water: it
  has no model to make pills from yet. The planned GPU snapshot ("the slab below is unchanged") was not written — the
  model test proves no name is emitted above the water, which is the cause.
- **C1:** X-4 (found in Phase 0) is fixed here: a step frames once the board it shows is current.
- **C3:** the package NAMES on the water go with the packages under any spotlight (the existing rule already took
  package names off the board's labels under a spotlight).
- **C4:** reach uses file-view building heights and ignores sky channels (slender, and folded under the spotlight).
  Only placed slabs collide, as in pass 2; automatic islands are moved clear instead.
- **D1:** a landmark is measured by the calls or imports touching the file (from the analysis) — the board labels'
  count of drawn links needs a built board, which tools don't have; the same idea. "Cycles inside" are the cycles
  among the island's own files (the call graph cut to its inside), not components that run through neighbours.
- **D2:** `PlateCard.swift` now holds `IslandCard` (the file name kept for history).
- **E4:** the key sits top right, not bottom right: the bottom has the minimap and the walk-through bar, now as wide as
  its title. Names on the board keep clear of it.
- **F:** the pointer harness checks the pills and the key by their hand tags and pointing, not by opening their
  popovers (that needs a click the harness doesn't synthesize); the lists' rows are checked in-process.

**Found and fixed along the way:** X-4 and X-5 (above); an island's pill sat on the island over it, and took that
island's own spot (e99e917); the server's argument check skipped any schema whose `type` was a list (fixed in A6).

### Phase 0 — today's numbers, before any fix (2026-12-04)

Measured with `run_qa_scene.py --flow` on the two rebuilt fixtures (`qa_test/out/pass3-before-*`), the step view
from `get_current_view.codeFlow.view` (StepView: the step's glyph tops, rays toward the camera, against every other
island's plates, buildings, packages and channels).

| What | Before |
| :-- | :-- |
| QA3-01 | `clean-arch-3-tiers`: present_code_flow refused — "lens.changes: … island name “Analysis” is ambiguous". Nothing shown. |
| QA3-05, in order | `story-5w1h`: steps 1, 2, 5, 6, 7 see all of their subject; **step 3 sees 19 %** (blocked by Human UI Shell's, Metal Renderer's and App Orchestrator's packages), **step 4 sees 0 %** (MCP Adapter's packages), **step 8 sees 90 %** (Scene Builder, Metal Renderer's packages). The camera never turns: every step at azimuth 40.1°, elevation 28.6°. |
| QA3-05, 1 → 6 → 1 | Step 1's pose differs: target (0.3, 3.9, 20.5), distance 17.1 the first time; (−29.2, 17.4, 5.6), 20.7 after step 6. |
| QA3-06 | 7 of the fixtures' 16 slab names clip: APP ORCHESTRATOR 44 px each side, APP CONTROLLER 29, METAL RENDERER 28, HUMAN UI SHELL 27, SCENE BUILDER 19, DOMAIN CORE and MCP ADAPTER 8 (texture 512 px). |
| QA3-02 | Every island raised above the water has its name printed in the air: 8 of the story's 12 slabs, 3 of clean-arch's 5. |
| QA3-03 | Not reachable before A1 (the clean-arch flow, the one with rules, is refused by QA3-01). |

**Found by measuring:**
- **X-4 · The first step is framed against the board before the view's changes land.** Step 1's first target was
  30 units from the file it is about (AppDelegate.swift, on App Orchestrator at x −30, y 12): `showCodeFlowStep(0)`
  frames at once (`CodeFlowActions.swift:58`), while the board the lens and its changes make is still being built
  off the main thread. The same holds for any step whose `changes` rebuild the board. In C1: a step is framed once
  the board it shows is in.
- **X-5 · A package or channel belongs to the first island whose footprint holds it, at any height**
  (`BoardScene.swift:245-253`). With islands stacked, an upper island's packages can count as the lower one's: a drag
  of the upper island leaves them behind, and the spotlight (C3) would fold the wrong ones. Fixed with C3 (6b418c0):
  the nearest plate above a package (below a channel) owns it.
