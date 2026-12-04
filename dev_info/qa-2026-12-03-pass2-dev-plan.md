# QA pass 2 (2026-12-03) — dev plan: fixes and missing features

**Source:** [qa_reports/qa_pass2_report.md](qa_reports/qa_pass2_report.md), with two captures
([MVC flow, step 2](qa_reports/qa_pass2_mvc_codeflow.png) and
[the Clean Architecture attempt](qa_reports/qa_pass2_clean_arch_attempt.png)). The tester also saved a walk-through
at `.verbinal-code/flows/verbinal-code-mvc-architecture-view.json`.
- The tester ran a Debug build (2026-12-03T13:35Z) on this repository: 608 files, 180 MCP tools, and the 7 saved
  slabs from pass 1.
- All 11 pass-1 tickets were verified fixed.

**Revision 2 (same day), from the person's review:**
1. Take the slab decisions as recommended.
2. Build **no architecture into the app**. Every architecture (layered, hexagonal, MVC, onion, pipeline, microkernel,
   anything) is made by the person dragging structures in 3D, or by an assistant composing small tools.
3. Standard macOS keys work on the board, undo and redo included.

So:
- The tiers/onion/pipeline presets and the fixed "layer direction" from revision 1 are gone.
- Phase C is now one spatial model with flexible, composable tools, and a hand-on equivalent for each.
- Undo, redo and the standard keys come first in Phase C.

**Branch:** feat/scene-graph. One always-green commit per item. **Commits stay local:** nothing is pushed until the
GitHub Actions minutes are back. The pre-push gate is run by hand.

**Design rule (standing):** every UI decision cites Norman or an NN/g heuristic:
- Norman: signifiers, mapping, feedback, constraints, conceptual model.
- NN/g: #1 visibility of status, #3 user control and freedom, #4 consistency and standards, #5 error prevention,
  #7 flexibility and efficiency, #9 recovering from errors.

Engineering follows The Pragmatic Programmer:
- DRY: one representation of each fact.
- Orthogonality: placement, look, visibility and rules don't depend on each other.
- Reversibility: every change can be taken back.
- Tracer bullets: the thinnest end-to-end path first.
- Design by contract and crash early: a tool checks its input and says exactly what it did or why it didn't.
- Test ruthlessly.
- No broken windows: a small wrong thing found on the way gets fixed or written down.

---

## 1. Triage: what the code says about each finding

Every finding was checked against the source before planning.
- **Confirmed** means the cause is in the code at the line given.
- **Repro first** means the symptom is plausible but the cause must be measured before fixing.

| ID | Verdict | Cause in the code | Size |
| :-- | :-- | :-- | :-: |
| QA2-01 `Ln 1, Col 1` one character wide | **Confirmed — a regression from pass-1 A4** | The pass-1 fix gave the path `layoutPriority(1)` (`SourceView.swift:67`). The cursor label beside it has no `lineLimit` and no `fixedSize` (`:89-92`), so it gives up its width and wraps. The function label at `:84` can do the same. A4's test measured `PathTitle` alone, never the whole header row. | S |
| QA2-02 lens slabs empty behind saved ones | **Confirmed** | Slabs claim files top-down by `order` (`AppModel.swift:615`), and `createSlab` appends below every existing slab (`:2502,2518`). The temporary view restores the saved slabs on Exit but never sets them aside. Slabs already have an `enabled` flag (`:615`). | M |
| QA2-03 `flowOnly` still draws selection arcs | **Confirmed** | `flowOnly` only turns `showLinks` off (`CodeFlowActions.swift:130`). The selection's arcs ignore `showLinks` (`BoardViewport.swift:383-390`). | S |
| QA2-04 focus too close to see the flow arcs | **Confirmed** | A step frames its `focus` alone (`CodeFlowActions.swift:143,166-177`). | S |
| QA2-05a two highlights → "1 selected" | **Confirmed** | The step selects every highlight (`CodeFlowActions.swift:145-146`), then opening the code replaces the selection with one file (`AppActions.swift:335`, `AppModel.swift:1853`). | S |
| QA2-05b `openCode.line` lands on line 1 | **Repro first** | The editor acts on a reveal in the first update that sees it (`CodeEditorView.swift:145-147`). Suspected: the reveal runs on the old buffer, then the file switch pins the new file to the top (`:139-141`). | S |
| QA2-06 git glow: no "skipped" state, no colours over MCP | **Confirmed** | `set_git_glow` has no colour keys, and a wrong-typed value is silently ignored (`GitGlowActions.swift:27-38`). There's no skipped state (`GitWorkingState.swift:11-16`). Porcelain status doesn't report skip-worktree; `git ls-files -v` does. | S + M |
| QA2-07 `move_plate dy` ignored on slabs | **Confirmed, wider than reported** | Slabs drop `dy` (`AppModel.swift:1064-1069`). In island mode **no** island rises: heights apply only in galaxy or grid-plates mode (`:2828`), keyed by top-level folder (`:2853`). The tool still reports the move (`AppActions.swift:461`). | M–L |
| §3.2 hide unmatched islands | **Missing** | Nothing hides islands. The board's file list is built in one place, `displayRepo` (`AppModel.swift:1122`). | M |
| §3.3 architecture layouts + violations | **Missing as composable parts** | The only arrangement is Onion, for the older groups (`OverlayController.swift:60`). Violations use ranks **inferred** from link counts (`BoardScene.swift:1004-1031`); nothing can be declared. | see Phase C |

**Found while checking:**

| ID | What | Where | Size |
| :-- | :-- | :-- | :-: |
| X-1 | Spotlight dimming (original spec, CodeFlow item 3) was **never built**, and the pass-1 §10 list of deviations doesn't mention it. QA2-03 is that gap showing. The renderer dims outside one plate's footprint only (`Renderer.swift:753-758`). | spec `qa_report_and_codeflow_spec.md:111` | M |
| X-2 | `present_code_flow` silently drops keys it doesn't know (default `Codable`, `CodeFlowState.swift:12-46`). `links` is a free string, so `"flowonly"` does nothing. | `CodeFlowState.swift` | S |
| X-3 | Arrange ▸ Reset Plates is greyed out when only slabs moved: it checks `plateOffsets` alone, while slab moves are stored as centres. | `AppToolbar.swift:283`, `AppModel.swift:1077` | S |
| X-4 | **The separation pass moves a slab that was placed on purpose.** Any slab overlapping one created earlier is pushed off it (`IslandSeparation.swift:46-52,78-85`). Overlap is tested on flat discs, so two slabs stacked at different heights would be pushed apart too. | `IslandSeparation.swift` | in C2 |
| X-5 | **There's no undo on the board for the person.** Edit ▸ Undo, Redo, Copy and Select All are sent to whatever has focus (`AppDelegate.swift:221-227`), and only the code editor answers. The board has no handlers and no undo history, so a plate drag can't be taken back except by Reset Plates, which resets every plate. Assistants have `undo_last_change`, one step per call (`MCPServer.swift:621-636`); the person has nothing. | `BoardMTKView.swift:391-421` | in C1 |
| X-6 | The Move tool moves **one** plate, **on the ground**: the press arms the single active plate (`BoardMTKView.swift:130-137`) and the drag follows a ground point (`:230`). No height, no moving several islands together. Arrow keys always pan the camera (`:400-405`). | `BoardMTKView.swift` | in C6 |

Sizes: **S** = under half a day, **M** = 1–2 days, **L** = 3–5 days.

---

## 2. Phase 0: the pass-2 scene, and QA runs that leave the person's app alone

1. **`run_qa_scene.py --flow <file.json>`**
   - Plays a saved walk-through in the QA scene's throwaway clone and captures each step.
   - The tester's MVC flow, copied to `qa_test/fixtures/mvc-architecture-view.json`, is the acceptance scene for
     Phases A–B.
2. **QA runs keep their own settings.** Harness runs already keep their own project list (698143b). They still write
   the person's app settings: that is how pass 1 left "Islands: Bundles Only" off.
   - Add a development-only `VERBINAL_DEFAULTS_SUITE`, honoured only outside a packaged `.app`.
   - `AppModel(defaults:)` already takes the store as a parameter. List every other reader first.
   - **Done when:** a harness run leaves the app's settings domain byte-identical.

---

## 3. Phase A: small fixes (one session, six commits)

| # | Fix | Principle | Test that fails today |
| :-- | :-- | :-- | :-- |
| A1 · QA2-01 | The cursor label and the function label hold one line at their natural width. The function name tail-truncates before the path's folder gives way; the file name never truncates. | Visibility of status (#1). | The **whole header row** in a real AppKit host at 360 pt and 260 pt: `Ln …` on one line, header under 32 pt. |
| A2 · QA2-05a | A step opens its code first, then selects every highlight. | Match with the real world (#2). | MVC step 1 → 2 selected, and the code tab shows the opened file. |
| A3 · QA2-05b | Repro first. Suspected fix: a reveal carries its path and is applied only once that file's buffer is in. | Feedback (Norman). | A file that isn't loaded, opened at line 40 → caret on line 40, and line 40 visible. |
| A4 · QA2-06a | `set_git_glow` takes `colors: {unstaged, staged, new}` (`#RRGGBB`). A wrong type or unknown key **fails** and names the expected form; nothing changes. | Agent parity; crash early. | `colors: {staged: "#22C55E"}` works; `staged: "#22C55E"` fails. |
| A5 · X-2 | `present_code_flow`, `play_code_flow` and the Flows tab check every key: unknown keys fail with the known ones, and enums are checked. | Error prevention (#5); recovery (#9). | `lens: {hideUnmatched: true}` fails with "did you mean slabsOnly?"; `links: "flowonly"` fails. |
| A6 · X-3 | Reset Plates is enabled when **any** island was moved, raised or turned. | Visibility of status (#1). | Move a slab only → Reset Plates is enabled. |

---

## 4. Phase B: a walk-through shows what it says

| # | Change | Principle |
| :-- | :-- | :-- |
| **B1 · QA2-02** | In a temporary view, the flow's slabs **take the place** of the saved ones: the saved slabs are set aside (`enabled = false`) and come back exactly on Exit. In `mode: "persist"` the flow's slabs go **on top**. **Keep** (decided): the flow's slabs become the person's, above the saved ones, which come back below. Nothing is deleted. Keep's tooltip says "Adds these 4 slabs above your 7", and Keep is one undo step (C1). | Conceptual model: a walk-through's islands are the walk-through's. Reversibility. |
| **B2 · QA2-03** | While a walk-through says `flowOnly`, a selection still shows its rim, but not its link arcs. | Signal over noise (#8). |
| **B3 · X-1 spotlight** | Glyphs not in the step (its focus, highlights and hop endpoints) dim to about 20 %. This is a per-glyph value poked in place like the git codes, eased, and a cut under Reduce Motion. The lens option `spotlight: false` turns it off. | Attention follows contrast. Spec item 3. |
| **B4 · QA2-04** | A step frames the **union** of its focus, highlights and hop endpoints, with room for the arcs' height and the hop names. It keeps the top status column and the walk-through bar clear. | Visibility: the subject is on screen without zooming out. |

**Acceptance:** the MVC flow plays with the 7 saved slabs present. In every step:
- the 4 MVC slabs hold their files;
- only the hop arcs are lit;
- both hop names are on screen;
- after Exit, the 7 slabs are back byte-identical.

---

## 5. Phase C: any architecture — one spatial model, composable tools, the same by hand

**The conceptual model the person and the assistant share (Norman):** the board is a 3D space of **islands**. A base
and a slab are the same kind of thing to the person. Every island has the same properties:

| Group | Properties |
| :-- | :-- |
| Where | position x, y, z; turn (yaw, pitch, roll); size |
| Look | shape, colour, name, caption |
| Shown | shown, hidden, or collapsed |
| Meaning | tags (free words: `domain`, `port`, `ui`, `stage-2`…) |

Every property can be reached **three ways**, all through **one** model function per property (DRY):
- **by hand:** drag, keys;
- **by panel:** numeric and text fields;
- **by tool:** an MCP call.

What an architecture *is* belongs to the person or the assistant: where islands stand, what they're called and
tagged, which dependencies are allowed. The app provides the parts, never a fixed set of layouts.

### C1 · Undo, redo and the standard macOS keys on the board (X-5) — first, because Phase C adds power

- **One history of the board.** Every change to the authored work is one step: layout, slabs, rules, legend, marks
  and notes, by the person or by an assistant. It's recorded with the same before/after snapshots
  `undo_last_change` already uses (`MCPServer.swift:621-636`), so there's one mechanism, not two.
  - A gesture is one step, recorded on release. A tool call is one step. A batch (C4) is one step.
  - The unit of undo is the unit of intention.
- **⌘Z / ⇧⌘Z** follow focus, as in every Mac app (#4):
  - the board's history when the board has focus;
  - the editor's own text undo when the code has focus.
  - The menu names the step and who made it: "Undo Raise “Domain”", "Undo Arrange Islands (Claude)".
  - Redo re-applies it. A new change clears Redo.
  - Inside a temporary view, undo works within the view; Exit discards the view whole; Keep is one step.
- **Assistant undo stays as it is:** an assistant may take back only its own last change, and is refused if the work
  changed since. When it does undo, that step leaves the shared history too, so the person's menu never offers a
  step that's already gone.
- **Standard keys** (Apple HIG; they don't replace the existing letter keys):

  | Key | On the board |
  | :-- | :-- |
  | ⌘Z, ⇧⌘Z | Undo, redo (above) |
  | ⌘A | Select all glyphs; select all islands while islands are being picked (C6) |
  | ⌘C | Copy the selection as text: repo paths, one per line, or island names. Pasteable into a chat with an assistant. |
  | ⌫ / Delete | Remove the selected **slabs** from the layout, as an undoable step. Never touches a file on disk; on a file glyph or a base it does nothing, and the menu item is disabled. |
  | Esc | Cancel the live gesture and restore (exists); then clear the selection (exists) |
  | ⌘+, ⌘− | Zoom in, zoom out (View menu), following focus like ⌘Z; ⌘0 stays View ▸ Home (`AppDelegate.swift:296`), which already frames the board |

  - ⌘X, ⌘V and ⌘D stay **disabled** on the board. A key that seems to work but does nothing is worse than a
    greyed-out item (Norman: no false signifiers).
- **Tests:**
  - A slab drag then ⌘Z → the layout is byte-identical to before; ⇧⌘Z → the drag is back.
  - ⌘Z with the code focused undoes text, not layout.
  - ⌫ on a selected slab removes it; ⌘Z brings it back with its members.
  - ⌫ on a file glyph changes nothing.
  - A menu audit test: no two menu items share a key equivalent, and every Edit item validates against the board.

### C2 · Islands have a height, and a placed island stays placed (QA2-07, X-4) — the tracer bullet

- **One transform per island:**
  - It holds position (x, y, z), turn and size, keyed by the island's own id (base or slab), in the layout file.
  - It replaces the split between slab centres (`centerX/centerZ`) and base nudges (`plateOffsets`). Both migrate in.
  - The old layout file still loads, with a test.
- **Height in island mode.** The plate, its glyphs, its name, links and arcs, walkers, picking, plate focus and the
  minimap all follow y.
  - **Repro first:** whether island plates take their height from their files or are drawn at y = 0.
- **Placed means placed.** An island the person or an assistant positioned is never moved by the layout.
  - Auto islands and not-yet-placed slabs keep clear of placed ones (pass-1 B4), **in 3D**: islands overlap only
    when their discs overlap **and** their heights are within a plate's thickness. Stacked floors are allowed.
  - Two placed islands that collide are **allowed** but never silent: the tool result says "overlaps “Core” by 2.1",
    and the board outlines both. That's feedback without taking away control.
- **`move_plate` tells the truth.** It reports the island's position after the move, or fails with why. It keeps
  its relative meaning (dx/dy/dz).
- **Test:**
  - In island mode, `move_plate(slab:X, dy: 10)` lifts X's plate and glyphs by 10, and so does an auto island.
  - A slab placed over another at y = 12 stays exactly where it was put.
  - A placed slab is not moved by a later slab.

### C3 · Read and set any island: `list_islands`, `set_island`

- **`list_islands`** (read):
  - Per island: id, kind (base or slab), name, caption, tags, file count, x/y/z, turn, size, shape, colour, shown,
    placed, and its bounds.
  - The world's extents.
  - This is what lets an assistant **compute** any arrangement (rows, rings, stacks, spirals, a hexagon of ports
    around a core) instead of guessing.
- **`set_island`** (write):
  - **Absolute** values for any subset of the properties, on one island or a selection (`ids`, or `match: {kind,
    tag, name}`). Absolute and idempotent: the same call twice gives the same board.
  - Relative forms (`dx`, `dy`, `dz`, `dyaw`…) for nudges.
  - Ids are checked first, all unknown ones reported at once, and nothing changes on a failure.
- **The existing tools become thin wrappers** over the same model functions, so behaviour can't drift:
  `move_plate`, `rotate_plate`, `set_slab_geometry`, `set_island_style`, `set_plate_shape`, `set_base_collapsed`.
  They stay for compatibility, and each description points at `set_island`.
- **Test:** each property round-trips: `set_island` → `list_islands` returns it → the board draws it. A wrapper and
  `set_island` produce byte-identical layouts.

### C4 · Compose: `apply_changes` — many tools, one change

- `apply_changes(steps: [{tool, args}], why)` runs layout-class tool calls **in order, as one change**: `create_slab`,
  `set_island`, `set_dependency_rules`, `set_island_style`…
  - **All or nothing:** if a step fails, the work is restored from the snapshot taken before step 1, and the answer
    names the failing step and its reason.
  - **One approval**, by the highest class among its steps, through Pending and permissions as now. **One undo step**
    for the person and the assistant.
  - Steps that aren't layout-class are refused before anything runs: code edits, settings, projects. A batch can't
    smuggle a code edit past its permission.
  - The answer lists what each step did.
- This is where any architecture is built in one call: create the slabs, place them, tag them, declare the rules.
- **Test:** a 12-step batch → one undo restores everything. A batch failing at step 7 → the board is byte-identical
  to before, and the error names step 7. A batch containing `apply_edit` is refused untouched.

### C5 · Show and hide islands (§3.2)

- **Per island:** `shown | hidden | collapsed` (C3's property). Hidden islands leave the board with their links and
  walkers. They're applied in the one place the board's files are chosen (`displayRepo`), so layout, links and
  picking agree.
- **Slabs only** (decided: the slab default, under the name `slabsOnly`):
  - A standing filter that hides every island no slab claims, now and after a re-cluster.
  - Slabs panel toggle "Show slabs only", with what it hides ("11 islands · 197 files").
  - `lens.slabsOnly`.
- **A board with things missing must say so** (#1, #3): a status pill "3 islands hidden · Slabs only" whose click
  shows everything again.
- **Test:** slabs-only with 4 slabs → the board's files are exactly theirs, and turning it off puts every island back
  where it was.

### C6 · By hand, in 3D (X-6) — the person can do everything C2–C5 lets a tool do

| Gesture | What it does | Principle |
| :-- | :-- | :-- |
| Move tool, drag | Slides on the ground (exists) | Mapping |
| **⇧-drag** | Raises or lowers, with a vertical guide line and a live height readout ("y 12.0"). The Move pill says so: "drag · ⇧ raises · ⌥ tumbles". | Mapping, feedback, signifier |
| **Snapping** | To whole units and to other islands' heights and edges, with alignment guides (as in Keynote). Holding ⌘ while dragging turns snapping off (the macOS convention). | Constraints, feedback |
| **Several islands** | ⇧-click plates, or marquee them while islands are being picked, then move, raise or turn them together as **one structure**: one gesture, one undo step | Efficiency (#7) |
| **Arrow keys** | With islands selected and the Move tool on: ←→↑↓ nudge 1 unit on the ground relative to the view; ⇧ nudges 10; ⌥↑/⌥↓ raise or lower. Otherwise arrows pan the camera, as today. | Standards (#4: Keynote and Freeform nudge with arrows) |
| **Numbers** | The island card and each Slabs panel row show x, y, z, turn and size as editable fields. Typing a value is the same `set_island` call. | Precision; recognition rather than recall |

- Every gesture ends as **one** undo step (C1) and a C2 transform, so a hand-built structure and a tool-built one are
  the same data.
- **Tests:**
  - The press-intent seam (`BoardMTKView.pressIntent`) for ⇧ and ⌘.
  - A multi-island drag moves each selected island by the same vector, in one step.
  - Arrow nudges with the Move tool on move islands, and pan the camera without it.
  - A typed `y` equals `set_island(y:)` byte for byte.

### C7 · Meaning: tags and dependency rules — any architecture's rules, declared

- **Tags** on any island (`set_island(tags:)`; a tag field in the card and the Slabs row).
- **`set_dependency_rules(rules, default)`** (declarative; replaces the set):
  - Each rule is `{from, to, allow, why?}`.
  - `from` and `to` are selectors: an id, `tag:<t>`, `kind:slab|base`, or `*`.
  - `default` (`allow` or `deny`) covers links no rule names.
  - Examples:
    - **layered:** deny `tag:domain → tag:ui`;
    - **hexagonal:** deny `tag:domain → tag:adapter`, allow `tag:adapter → tag:port`;
    - **pipeline:** default deny, allow each `stage-n → stage-n+1`;
    - **MVC:** deny `tag:model → tag:view`.
  - No architecture is named in code. Saved in the layout file, so a team commits its rules with the layout.
- **`list_dependency_rules`**, and **`check_dependencies`**: each island link that breaks a rule, with the file-level
  imports or calls behind it and the rule's `why`.
- **On the board:** island links are coloured by the rules: a break is **red**, an allowed link is cool, a link no
  rule covers is neutral. With no rules declared, today's inferred colouring is unchanged byte for byte. It's the
  same colouring code with the verdict passed in.
- **For the person:**
  - a Rules section in the Slabs panel: from ▸ to ▸ allow/deny, added and removed by hand;
  - a footer "3 rule breaks", whose click selects the offending files;
  - the island card lists its breaks.
- **Test:**
  - A real `import` from a `tag:domain` island into a `tag:ui` island under the layered rule → red and listed; the
    reverse is not.
  - Default deny + one allow → only the allowed pair is not red.
  - No rules → the colouring bytes are unchanged.

### C8 · Walk-throughs compose from the same parts

- **`lens.changes`:** the same steps as `apply_changes`, applied inside the temporary view.
- **`step.changes`:** each step's own changes, applied **cumulatively from the view's start**, so ◀ goes back exactly
  and a saved flow replays the same. Example: "now the adapters rise".
- The existing lens keys (`viewMode`, `links`, `slabs`, `gitGlow`, `slabsOnly`) become shorthand that translates into
  changes. One path applies them all.
- **Test:** a 3-step flow raising one island per step: ▶▶◀ shows step 2's board byte for byte. Saved then replayed →
  identical frames.

---

## 6. Phase D · QA2-06b: the "skipped" git state

- `git ls-files -v -z`: tag `S` (skip-worktree) or a lowercase tag (assume-unchanged) → `GitChange.skipped`.
  - Glow code 6, cold blue `#38BDF8`, steady.
  - One appended uniform; `GPUUniforms` goes from 464 to 480, pinned by `GPULayoutTests`.
- It appears in the legend pill, the file card, Settings ▸ General ▸ Git glow, `get_git_status`, and
  `set_git_glow(colors.skipped, skipped: on/off)`.
- Untracked files stay "new" (orange), as decided in pass 1 and confirmed by this pass. Colours and visibility are
  the person's or an assistant's to change.
- **Test:**
  - Parser on canned `ls-files -v` output.
  - A real repository with `--skip-worktree` on one file → `.skipped`, and its GPU glow is blue.
  - Hiding it removes only it.

---

## 7. Phase E: verification and docs

- **Architecture recipes as tests**, the proof that the parts compose. Each is **one** `apply_changes` call in a test
  and in `docs/architecture-recipes.md`:
  1. layered with stepped tiers;
  2. hexagonal (a core ringed by ports and adapters);
  3. MVC;
  4. a left-to-right pipeline;
  5. a microkernel (core with plug-ins in a ring).
  - Each asserts its geometry, its rule verdicts on this repository, and that one ⌘Z restores the board.
  - The doc is what an assistant reads (`describe_app` links it); there's no code per architecture.
- `docs/agent-ui-parity.md`: rows for `list_islands`, `set_island`, `apply_changes`, `set_dependency_rules`,
  `list_dependency_rules` and `check_dependencies`, and the new `set_git_glow` and lens keys. Each row names the hand
  gesture or panel field that matches it. InteractionMatrixTests enforces it.
- Captures from `run_qa_scene.py --flow` (the MVC flow, and a recipe-built layered view) against the report's two.
- The pointer harness on screen, with the new key and menu targets; the full suite; the pre-push gate by hand; the
  Xcode app build.
- §10 status in this file lists **every** deviation from this plan, so a gap like X-1 can't go unlisted again.

---

## 8. Order and size

| Phase | Items | Size | Why here |
| :-- | :-- | :-: | :-- |
| 0 | `--flow` capture, settings isolation | S | Every later item is judged on the MVC scene. |
| A | A1–A6 | ~2 d | Cheap and independent; A1 is a regression from the last pass. |
| B | B1–B4 | ~4 d | The walk-through is what QA exercised. |
| C | C1 → C2 → C3 → C4 → C5 → C6 → C7 → C8 | ~17 d | Undo before power (C1). One island rising end to end before any tool depends on it (C2). Read and set (C3) before composing them (C4). Hands-on (C6) after the model it edits. Rules (C7) need tags (C3). Flows (C8) reuse C4. |
| D | skipped state | ~1.5 d | Independent; can move earlier. |
| E | recipes, docs, captures, status | ~2 d | Closes the plan. |

C is about 2 d for C1, 3 d for C2, 1.5 d each for C3 and C4, 1 d for C5, 4 d for C6, 2 d for C7 and 1.5 d for C8.

---

## 9. Decisions

**Decided by the person (2026-12-03):**
1. **Slab defaults:** Keep puts the flow's slabs above the saved ones and deletes nothing. The hide-unclaimed filter
   is `slabsOnly` ("Show slabs only").
2. **No architecture in the app.** Placement, tags and dependency rules come from the person (drag, panel) or an
   assistant (tools). Revision 1's layer direction and its "mvc" question no longer exist.
3. **Standard macOS keys on the board,** undo and redo included (C1).
4. The tester's MVC flow is copied to `qa_test/fixtures/` as the acceptance scene. Whether the repository ships it is
   the person's (or an assistant's) `save_code_flow` call, not something the plan commits.

**Defaults this plan uses unless the person says otherwise:**
- **⌘Z covers assistant changes too:** one history of the board, each step labelled with who made it. An assistant
  still undoes only its own.
- **Snapping is on while dragging,** and ⌘ turns it off (the Keynote convention).
- **Dependency rules default to `allow`:** a link no rule names is neutral, not red.
- **A collision between two placed islands is allowed and shown,** never prevented or silently fixed.
- **"Skipped"** means skip-worktree or assume-unchanged, in cold blue.

---

## 10. Status — complete (2026-12-03)

Every item above is built, tested and committed on feat/scene-graph — **locally only**: nothing pushed, because the
GitHub Actions minutes are out. 26 commits for this plan (2af2dbb…, see `git log`); every one local.

**Final checks:**
- Full suite: 1,200 tests, 0 failures (19 skips: the opt-in benchmarks and large-repository tests).
- The pre-push gate, run by hand: native tests, ParserKit tests, no tree-sitter in the binary, release perf budgets —
  all green.
- The Xcode app scheme builds with all of it.
- The on-screen pointer harness: **37 pass, 0 fail**, including 11 new checks for this plan's controls, found by
  their hand tags and pointed at as the person sees them: Slabs ▸ Show slabs only (`slabs.slabsOnly`), the rule
  breaks (`slabs.ruleBreaks`), the board's "islands hidden — Show all" pill (`board.hiddenIslands`), the focused
  slab's x / y / z / turn fields (by their spoken names), and set_island → list_islands round-tripping a height.
  The new menu items are checked on the RUNNING app too: `list_ui_targets(kind: "menu")` (added for this) reads the
  app's own menu bar in process — each item, its key, whether it is available now — and the harness finds Edit ▸
  Undo ⌘Z, Redo ⇧⌘Z, Select All ⌘A, Copy ⌘C, Delete, Go ▸ Zoom In ⌘+, Zoom Out ⌘− (7/7, live). That last run was made
  with the screen locked, so its accessibility part skipped (the menu needs none); the 37/0 run above was at the
  unlocked screen. What the keys DO on the board (⌘Z undoing a move, ⌫ only on a slab, arrows nudging) is checked
  in-process against the real board view (BoardHistoryTests, IslandHandsTests): a synthesized keystroke could land in
  whatever app is in front, so the harness never sends one.
- Last full suite: 1,201 tests, 0 failures (34 skips — the 19 opt-in ones plus 15 accessibility tests that skip
  while the screen is locked; all of them passed earlier at the unlocked screen).
- `run_qa_scene.py --flow`, 23/0 each, with the B acceptance checked on BOTH flows: after Exit the scene's 7 saved
  slabs come back exactly (list_slabs), AND the whole layout does — every island's place, height, turn, tags,
  shown / hidden, placed and colour (list_islands), slabs-only and the dependency rules.
  - the tester's MVC flow: `qa_test/out/pass2-final-mvc-architecture-view-step*.png`;
  - the layered recipe on this repository: `qa_test/out/pass2-final-layered-recipe-this-repo-step*.png`;
  - before any fix: `qa_test/out/pass2-before-step*.png`.

**Compared with the report's two captures:**

| The report's capture showed | Now (same scene, same flow) |
| :-- | :-- |
| MVC step 2 (`qa_pass2_mvc_codeflow.png`): the code header 8 lines tall, `L / n / 1 …` one character wide | One line: `…pp/AppModel.swift  Ln 40, Col 1  ƒ(x) 316` |
| …the code at line 1, though the step asked for line 40 | The editor centred on line 40, the caret on it |
| …the MVC slabs as empty plates beside the 7 saved ones | Model 11, Controller 18, View 59, MCP Adapter 30 files; the saved slabs set aside, and back exactly on Exit |
| …dozens of pale selection arcs over the flow's hops | Only the two hops, beaded, named "Published State" and "Agent Commands" |
| …the camera too close for the hops and their names | Both hops, both names and the step's islands in frame; the rest dimmed by the spotlight |
| The Clean Architecture attempt (`qa_pass2_clean_arch_attempt.png`): every slab flat on the water although move_plate answered "dy 20" | The layered recipe on this repository: the core at y 0, Application at 12, Presentation and Rendering at 24, each plate lifted with its files (packages hang below); move_plate / set_island answer where the island really is |
| …11 bare grey octagons scattered between the slabs | "Slabs only · 12 islands hidden (494 files) — Show all": only the five architecture slabs on the board |
| …a typed info banner standing in for a legend of the tiers | The tiers' rules declared (`set_dependency_rules`): island links coloured by them, breaks red, and the walk-through's captions explain each tier |

| Item | Commit | Evidence |
| :-- | :-- | :-- |
| 0 · pass-2 scene + settings isolation | 2af2dbb | `--flow` reproduced QA2-02 (MVC slabs 0 files); a harness run left the person's 27 settings unchanged. |
| A1 · QA2-01 header | 0580b3a | The REAL header row at the panel's 340 pt minimum stays ≤ 32 pt (172 pt on the old rules — put back to check). |
| A2 · QA2-05a highlights | 78aa920 | Two highlights + openCode → both selected, the opened file in the code tab. |
| A3 · QA2-05b line | 43b1ce9 | Reproduced first (caret 0, view at top); a reveal now waits for its file's buffer. |
| A4 · QA2-06a colours | 906f135 | `colors {…}` set; a bad one changes nothing, not even `on`. |
| A5 · X-2 strict flows | 79ac253 | Unknown keys at any depth and bad values named at once; broken saved flows listed with their problem. |
| A6 · X-3 Reset Plates | a55c3da | Enabled after a slab-only move (`hasPlateMoves`). |
| B1 · QA2-02 | 448f6a7 | Flow slabs on top, saved ones set aside; Exit byte-identical; Keep adds above, deletes none. |
| B2 · QA2-03 | d481ada | flowOnly: the selection lights no arcs. |
| B3 · X-1 spotlight | 1b701c8 | GPU: the step's file keeps its look, the other goes darker and greyer; kept across a new board. |
| B4 · QA2-04 | 0cccb08 | The fitted pose projects both hop ends, the arc top and its name on screen. |
| B acceptance follow-ups | d47527f, 74df60b, 55b6d12 | Found in the captures: arcs laid against the OLD board; a ghost banner sliding over the pill; names over the dimmed board and under the walk-through bar. All fixed, recaptured clean. |
| C1 · X-5 undo + keys | 6f544d7 | Move → ⌘Z byte-identical → ⇧⌘Z; loads no step; Keep one step; Delete only a slab; a menu audit: no two items share a key. |
| C2 · QA2-07, X-4 | 6dbac81 | A raised slab lifts its files and plate centre by 10, nothing else; placed islands never move; same-height overlaps named and ringed. |
| C3 · list/set_island | 97a915b | Every property round-trips; the old tool and set_island give the same bytes; eight bad calls change nothing. |
| C4 · apply_changes | 06a0da3 | 12 steps = one ⌘Z; a failure at step 7 byte-identical; code edits can't be smuggled in; a batch waits unless every kind is allowed. |
| C5 · §3.2 visibility | ee40ca8 | Slabs only leaves exactly the slabs' files; off puts every island back exactly; the pill says what's hidden. |
| C6 · X-6 hands | cc07678 | ⇧ raises, snapping to units / a named island's line, a structure turns about its centre, view-relative nudges, typed numbers = set_island. |
| C7 · rules | ab7bfec | A domain → ui call under the layered rule is red and named with its file and why; no rules = identical segments. |
| C8 · flow changes | 09eb75b | Three steps raising an island each; ◀ gives step 2 byte for byte; a broken step refuses the flow. |
| D · QA2-06b skipped | ca4e4e3 | A real `--skip-worktree` file is `.skipped`; cold blue on the GPU; an old saved style keeps its colours. |
| E · recipes | 9fe7bd0 | Five recipes, each one batch, geometry and breaks checked, one ⌘Z each; `architecture_recipes`; docs/architecture-recipes.md. |

**Decisions, as taken:** §9 as revised — slab defaults; no architecture in the app; Mac keys with undo/redo; ⌘Z covers
assistant steps (labelled), an assistant still undoes only its own; snapping on, ⌘ off; rules default allow; placed
collisions allowed and shown; "skipped" = skip-worktree / assume-unchanged. The tester's flow is a fixture
(`qa_test/fixtures/`); `.verbinal-code/flows/` stays untracked — whether the repository ships it is a `save_code_flow`
for the person or an assistant.

**Where the build differs from the plan, and why — every one:**
- **Triage, QA2-06 (A4):** wrong — the server already refused a colour passed where a switch is expected
  (`MCPServer.invalidArgument` type-checks every argument). The missing part was only the colours; the test pins both.
- **A1:** the tests measure at the right panel's real minimum (340 pt), not 260 pt: below 340 the fixed parts (file
  name, caret, jump bar) cannot fit, and the panel never goes there.
- **C2 storage:** NOT one transform record per island. A slab's ground position stays its centre (now with `placed`),
  height is the island's `plateOffsets[key].y` for every island, and a base is still nudged from its automatic spot.
  The one-model-function-per-property promise holds at the API (IslandModel.swift: every drag, field and tool goes
  through it), with far less migration risk. Consequence: a **base** has no "placed" — if the automatic layout shifts
  (files added), a moved base moves with its spot; slabs, which architectures are built from, never do.
- **C2:** an empty slab (no files) can't be raised — a plate takes its height from its files.
- **C6:** islands are added to the hand by ⇧-click only; marquee-selecting islands was not built. ⇧-click covers the
  need, and a marquee over plates would have to tell island picks from glyph picks in one gesture.
- **C6:** the plan put arrow nudges under "standard keys"; they are Move-tool-only (otherwise arrows still pan), as in
  Keynote, where arrows nudge only what is selected.
- **C8:** the older lens keys (`viewMode`, `links`, `gitGlow`, `slabsOnly`, `slabs`) are applied as before, not
  translated into changes: the lens's slabs have semantics no plain tool call has (on top, the person's set aside,
  back below on Keep).
- **E:** the recipes reach an assistant through a tool (`architecture_recipes`), not through `describe_app` linking a
  doc — a doc in this repository is invisible when the app is open on someone else's. The doc mirrors them, and a test
  keeps it naming every recipe.
- **D:** the file card says "Skipped (git ignores changes to it)", shorter than the plan's sentence.

**Found and fixed along the way:** set_slab_geometry / delete_slab / create_slab answered as if done when they did
nothing; resolveIslandKey returned unmarked errors and counted emptied bases (an ambiguous "Domain" in a batch); the
Flows tab threw a failed Play away; a ghost agent banner; hop arcs laid against the old board; names under the
walk-through bar; GitGlowStyle would have reset a saved style when a state was added; `Ln 1,204` thousands separator.
