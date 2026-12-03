# QA pass 2 (2026-12-03) — dev plan: fixes and missing features

**Source:** [qa_reports/qa_pass2_report.md](qa_reports/qa_pass2_report.md), with two captures
([MVC flow, step 2](qa_reports/qa_pass2_mvc_codeflow.png) and
[the Clean Architecture attempt](qa_reports/qa_pass2_clean_arch_attempt.png)). The tester also saved a walk-through
at `.verbinal-code/flows/verbinal-code-mvc-architecture-view.json`.
- The tester ran a Debug build (2026-12-03T13:35Z) on this repository: 608 files, 180 MCP tools, and the 7 saved
  slabs from pass 1.
- All 11 pass-1 tickets were verified fixed.
- This plan covers the 7 new findings, the 3 capabilities §3 of the report asks for, and 3 problems found while
  checking the code.

**Branch:** feat/scene-graph. One always-green commit per item. **Commits stay local:** nothing is pushed until the
GitHub Actions minutes are back. The pre-push gate is run by hand.

**Design rule (standing):** every UI decision cites Norman (signifiers, feedback, mapping, constraints, conceptual
model) or an NN/g heuristic. Engineering follows The Pragmatic Programmer:
- tracer bullets: the thinnest end-to-end path first;
- one source of truth (DRY);
- orthogonal pieces;
- crash early: a tool that cannot do what it was asked says so;
- no broken windows: a small wrong thing found on the way gets fixed or written down.

---

## 1. Triage: what the code says about each finding

Every finding was checked against the source before planning.
- **Confirmed** means the cause is in the code at the line given.
- **Repro first** means the symptom is plausible but the cause must be measured before fixing.

| ID | Verdict | Cause in the code | Size |
| :-- | :-- | :-- | :-: |
| QA2-01 `Ln 1, Col 1` one character wide | **Confirmed — a regression from pass-1 A4** | The pass-1 fix gave the path `layoutPriority(1)` (`SourceView.swift:67`). The cursor label beside it has no `lineLimit` and no `fixedSize` (`:89-92`), so it gives up its width and wraps a character per line. The function label at `:84` can do the same. A4's test measured `PathTitle` alone at 230 pt, never the whole header row, so it missed this. | S |
| QA2-02 lens slabs empty behind saved ones | **Confirmed** | Slabs claim files top-down by `order` (`AppModel.swift:615`), and `createSlab` appends below every existing slab (`:2502,2518`). The 7 saved slabs took every file first. The temporary view restores them on Exit (`ViewLens.swift`) but never sets them aside while it is up. Slabs already have an `enabled` flag (`:615`), which is the way to set them aside. | M |
| QA2-03 `flowOnly` still draws selection arcs | **Confirmed** | `flowOnly` only turns `showLinks` off (`CodeFlowActions.swift:130`). The selection's own arcs come from `linksBySelectable[selectedID]` and ignore `showLinks` (`BoardViewport.swift:383-390`). | S |
| QA2-04 focus too close to see the flow arcs | **Confirmed** | A step frames its `focus` alone (`CodeFlowActions.swift:143,166-177`); the hop endpoints and the arc's height are not in the box. | S |
| QA2-05a two highlights → "1 selected" | **Confirmed** | The step sets the selection to every highlight (`CodeFlowActions.swift:145-146`), then opens the code. `openFile` → `selectFile` replaces the selection with that one file (`AppActions.swift:335`, `AppModel.swift:1853`). | S |
| QA2-05b `openCode.line` lands on line 1 | **Repro first** | `revealInCode` asks the editor to reveal a line (`AppModel.swift:1935-1938`). The editor acts on the request in the first update that sees it (`CodeEditorView.swift:145-147`). Suspected: when the new file's text arrives in a *later* update, the reveal ran on the old buffer, and the file switch then pins the new file to the top (`:139-141`). Search hits work because their file is usually loaded already. Write the failing test first. | S |
| QA2-06 git glow: no "skipped" state, no colours over MCP | **Confirmed** | `set_git_glow` takes on, strength, breathing and per-state visibility, but not colours (`GitGlowActions.swift:27-38`). The Settings window can set colours, so an assistant can't do what the person can. A colour passed where a switch is expected is silently ignored and still reported as success. `GitChange` has no skipped state (`GitWorkingState.swift:11-16`). Porcelain status never reports `skip-worktree` or `assume-unchanged`; only `git ls-files -v` does. | S + M |
| QA2-07 `move_plate dy` ignored on slabs | **Confirmed, and wider than reported** | For a slab, `movePlate` updates only the X/Z centre and drops `dy` (`AppModel.swift:1064-1069`). In island mode **no** island rises, auto islands included: `memberFileElevations` runs only in galaxy or grid-plates mode (`:2828`), keyed by top-level folder rather than island (`:2853`). The tool still answers "moved … dy 20" (`AppActions.swift:461`). | M–L |
| §3.2 "slabs only" | **Missing** | Nothing hides the islands that no slab claims. The board's file list is filtered in one place, `displayRepo` (`AppModel.swift:1122`). | M |
| §3.3 layout presets | **Missing for slabs** | Arrange ▸ Onion Layout exists, but for the older *groups*, not slabs (`OverlayController.swift:60`, `AppToolbar.swift:278`). Slabs are placed by centre and then separated (pass-1 B4). | M |
| §3.3 violation overlay | **Half there** | Island links are already red when they point from the core outward, but the ranks are **inferred** from link counts (`BoardScene.swift:1004-1031`). Slab islands are in those links (`AppModel.swift:761`). Missing: layers the person **declares**. | M |

**Found while checking:**

| ID | What | Where | Size |
| :-- | :-- | :-- | :-: |
| X-1 | Spotlight dimming (original spec, CodeFlow item 3: "dim all non-participating buildings") was **never built**, and the pass-1 plan's §10 list of deviations doesn't mention it. QA2-03 is that gap showing. The renderer can dim outside one plate's footprint (`Renderer.swift:753-758`), but not per glyph. | spec `qa_report_and_codeflow_spec.md:111` | M |
| X-2 | `present_code_flow` accepts keys it doesn't know. `CodeFlowSpec` uses the default `Codable`, which drops unknown keys (`CodeFlowState.swift:12-46`). `lens.links` is a free string, so `"flowonly"` silently does nothing, and so would a `hideUnmatched: true` tried today. | `CodeFlowState.swift` | S |
| X-3 | Arrange ▸ Reset Plates is greyed out when only slabs were moved. It checks `plateOffsets` alone (`AppToolbar.swift:283`), while slab moves are stored as centres (`AppModel.swift:1077`). | `AppToolbar.swift:283` | S |

Sizes: **S** = under half a day, **M** = 1–2 days, **L** = 3–5 days.

---

## 2. Phase 0: the pass-2 scene, and QA runs that leave the person's app alone

1. **`run_qa_scene.py --flow <file.json>`**
   - Plays a saved walk-through in the QA scene's throwaway clone and captures each step (`<label>-step<N>.png`).
   - The tester's MVC flow, copied to `qa_test/fixtures/mvc-architecture-view.json`, is the acceptance scene for
     Phases A–B. It gives the before capture now, and the after capture once those phases land.
2. **QA runs keep their own settings.** Harness runs already keep their own project list (698143b). They still write
   the person's app settings: that is how pass 1 left "Islands: Bundles Only" switched off.
   - Add a development-only `VERBINAL_DEFAULTS_SUITE`, honoured only outside a packaged `.app`, like the other
     harness flags. `AppModel.shared` then uses that settings domain.
   - `AppModel(defaults:)` already takes the store as a parameter, and nothing in `App/` or `Shell/` reads
     `UserDefaults.standard` or `@AppStorage` directly. First list every other reader (the agent session store,
     the Terms acceptance).
   - **Done when:** a harness run leaves `defaults read` of the app's domain byte-identical.

---

## 3. Phase A: small fixes (one session, six commits)

| # | Fix | Principle | Test that fails today |
| :-- | :-- | :-- | :-- |
| A1 · QA2-01 | The cursor label and the function label hold one line at their natural width (`fixedSize`, `lineLimit(1)`). The function name tail-truncates before the path's folder gives way; the file name never truncates. | Visibility of system status (NN/g #1): the caret readout is status. | The **whole header row** in a real AppKit host at 360 pt and 260 pt: `Ln …` is one line, at most one line-height tall, and the header stays under 32 pt. It measures the composed row, which A4's test didn't. |
| A2 · QA2-05a | A step opens its code **first**, then sets the selection to every highlight, so both survive. | Match between system and the real world (NN/g #2): two named nodes, two selected. | MVC step 1 (2 highlights) → `selection.count == 2`, and the code tab shows the opened file. |
| A3 · QA2-05b | Repro first. Suspected fix: a reveal waits for *its* file. The request carries the path, and the editor applies it only once that file's buffer is in, never on the old buffer and never before the pin-to-top. | Feedback (Norman): the line named is the line shown. | Open a file that isn't loaded, asking for line 40 → after the buffer lands, the caret is on line 40 and line 40 is visible. |
| A4 · QA2-06a | `set_git_glow` takes `colors: {unstaged, staged, new}` as `#RRGGBB`, the same values Settings writes. A wrong type or unknown key **fails** and names the expected form; nothing changes. | Agent parity (`docs/agent-ui-parity.md`); crash early. | `set_git_glow(colors: {staged: "#22C55E"})` changes the colour; `set_git_glow(staged: "#22C55E")` is a failure, not a success. |
| A5 · X-2 | `present_code_flow` checks every key, including the lens's: unknown keys fail with the list of known ones, and `links` must be `flowOnly` or `all`. The same check runs on `play_code_flow` (saved files) and on the Flows tab, so a hand-edited flow file says what's wrong. | Error prevention (NN/g #5) and help users recover from errors (NN/g #9). | `lens: {hideUnmatched: true}` (before §3.2 lands) and `links: "flowonly"` each fail with nothing changed. |
| A6 · X-3 | Reset Plates is enabled when **any** island was moved: base offsets, slab centres or (after C1) heights. | Visibility of system status: the action is available when there's something to undo. | Move a slab only → Reset Plates is enabled. |

**Done when:** six commits; MVC step 2 shows its header on one line, two highlights stay selected, and the code is at
line 40.

---

## 4. Phase B: a walk-through shows what it says

| # | Change | Principle |
| :-- | :-- | :-- |
| **B1 · QA2-02** | In a temporary view, the flow's slabs **take the place** of the saved ones: the saved slabs are set aside (`enabled = false`) while it is up, and Exit gives them back exactly (the snapshot already holds them). In `mode: "persist"` the flow's slabs go **on top** (order above every saved slab), so they claim their files. Keep follows decision §9.1. | Conceptual model (Norman): a walk-through's islands are the walk-through's; the person's come back untouched. |
| **B2 · QA2-03** | While a walk-through says `flowOnly`, a selection still shows its rim, but not its link arcs. The arcs come back on Exit or with `links: "all"`. | Signal-to-noise (NN/g #8, aesthetic and minimalist design): only the declared hops move. |
| **B3 · X-1 spotlight** | While a step is shown, glyphs that aren't in it dim to about 20 %. "In it" means its focus, highlights and hop endpoints, and a focused island's files. This is a per-glyph value poked in place like the git codes, with no rebuild and an eased change. Under Reduce Motion it's a cut. The lens option `spotlight: false` turns it off. | Norman, attention: the eye follows the contrast. Spec item 3, which pass 1 left out. |
| **B4 · QA2-04** | A step frames the **union** of its focus, highlights and hop endpoints, with room for the arcs' height and the hop names. It keeps the top status column and the walk-through bar clear, using the C3 element fill of 60 %. A step with hops but no focus frames the hops. | Visibility: the step's subject is all on screen without the person zooming out. |

**Acceptance:** the MVC flow plays from `run_qa_scene.py --flow`, with the 7 saved slabs present. In every step:
- the 4 MVC slabs hold their files, and the saved slabs are hidden;
- only the hop arcs are lit;
- both hop names are on screen;
- after Exit, the 7 slabs are back byte-identical.

---

## 5. Phase C: architecture views

Built as a tracer bullet: C1 makes one island rise end to end before any preset depends on it.

### C1 · QA2-07: islands rise, in island mode

- **One place for height.** `plateOffsets[key].y` holds an island's height in island mode, for a base or a slab. The
  key is the island's own (`effectivePartition.keyByFile`), the same as for X/Z (`AppModel.swift:2808-2815`).
  `movePlate` on a slab keeps `dy` there.
- **Everything follows.** The plate, its glyphs, its name on the water, links and their arcs, walkers, picking,
  plate focus and the minimap.
  - **Repro first:** whether island plates take their height from their files, as grid plates do, or are drawn at
    y = 0. Capture it before changing it.
- **The person can do it too.** Each slab row in the Slabs panel gets a **Height** control beside its size slider.
  - It uses the same steps as `move_plate`.
  - Reset Plates clears heights, and the island's card shows its height when it isn't 0.
  - In the Move tool, ⇧-drag raises and lowers a plate. Its pill says so ("MOVE — drag · ⌥ tumbles · ⇧ raises").
- **Tools say what they did.** `move_plate` reports the island's position after the move. If the current layout
  can't move what was asked, it fails and says why.
- **Test that fails today:** in island mode, `move_plate(slab:X, dy: 10)` lifts every glyph of X and its plate by 10
  and leaves the other islands where they were. The same holds for an auto island.

### C2 · §3.2: slabs only

- `overlay.slabsOnly`: when on, files that no slab claims leave the board. Their islands, links and walkers go too.
  - It's one filter, applied where `displayRepo` is built, so layout, links and picking agree.
  - It's part of the layout, so it's saved with it. A temporary view's snapshot already restores it, and a
    committed layout carries it.
- **UI:**
  - a Slabs panel toggle, "Show slabs only", with a count ("hides 11 islands · 197 files");
  - a status pill while it's on ("Slabs only · 11 islands hidden"), whose click shows everything again. That's
    visibility of system status and user control and freedom (NN/g #1, #3): a board with things missing must say so.
- **Lens and MCP:** `lens.slabsOnly: true` (the report's `hideUnmatched`; decision §9.5), and `set_slabs_only(on)`.
- **Test:** with 4 slabs and slabs-only on, the board's files are exactly the slabs' files, and turning it off brings
  every island back where it was.

### C3 · §3.3: declared layers and arrangements

- **Layers.** A slab may declare `layer: Int`, where 0 is the core (domain) and higher numbers are further out.
  - Slabs panel: a Layer stepper per row, shown once any slab has a layer or the person picks an arrangement.
  - MCP: `create_slab(layer:)`, `set_slab_layer`.
- **Arrangements** (`arrange_slabs(layout:, spacing?, rise?)`, and Arrange ▸ Arrange Slabs ▸ …):
  - **Tiers:** one row per layer, core at the front; with `rise`, each layer stands `rise` higher (default 10:
    Domain 0, Controller +10, Presentation +20).
  - **Onion:** concentric rings, core in the centre, each ring optionally a step higher.
  - **Pipeline:** layers left to right, core first.
  - Slabs in one layer sit side by side in that row or ring, in panel order.
  - Arranging sets each slab's centre and height. B4's separation then keeps the auto islands clear, and slabs-only
    hides them.
  - Slabs with no layer are placed after the highest layer, so nothing is lost.
- **MVC** is Tiers with Model 0, Controller 1, View 2. It's a recipe in the tool's description, not a fourth layout
  (decision §9.4).
- **Lens:** `lens.layout: "tiers" | "onion" | "pipeline"` and `lens.slabs[].layer`, so one call stages a Clean
  Architecture walk-through.
- **Test:** 5 slabs in 3 layers + Tiers → each layer's slabs share a row, rows ordered by layer, heights 0/10/20; no
  two plates overlap; arranging twice gives the same result.

### C4 · §3.3: the layer-violation overlay

- When slabs declare layers, island links between two slabs take their colour from the **declared** layers, not
  the inferred ones:
  - inward (outer depends on inner): healthy, cool;
  - outward (inner depends on outer, e.g. *Model imports View*): **red**;
  - same layer: faint.
  - It's the same colouring code with the rank passed in, so there's one source of truth.
- **Explain it:**
  - `list_layer_violations` returns each offending link with the files and the import or call behind it.
  - The Slabs panel footer says "3 layer violations", and its click selects the offending files.
  - The Bases panel's violation swatch reads "against your layers" when declared layers drive it.
- **Test:**
  - Model (0) → View (2) through a real import is red and listed.
  - View → Model is not.
  - With no declared layers, the inferred colouring is unchanged byte for byte.

---

## 6. Phase D · QA2-06b: the "skipped" git state

- `GitWorkingReader` adds `git ls-files -v -z`: tag `S` means skip-worktree, a lowercase tag means assume-unchanged.
  Those tracked files are **skipped**.
  - `GitChange.skipped` with glow code 6, cold blue `#38BDF8` (the original spec's colour), steady, never
    breathing.
  - One appended uniform, `gitSkipped`. `GPUUniforms` goes from 464 to 480, and `GPULayoutTests` pins the offset.
- It appears in the same places as the other states:
  - the legend pill ("2 skipped");
  - the file card ("Skipped: git ignores changes to this file (skip-worktree)");
  - Settings ▸ General ▸ Git glow: colour and visibility;
  - `get_git_status`;
  - `set_git_glow(colors.skipped, skipped: on/off)`.
- **Test:**
  - Parser on canned `ls-files -v` output.
  - A real repository with `git update-index --skip-worktree` on one file → that file is `.skipped`.
  - The GPU glow is blue.
  - Turning it off removes only it.

---

## 7. Phase E: verification and docs

- `docs/agent-ui-parity.md`: rows for `arrange_slabs`, `set_slab_layer`, `set_slabs_only` and
  `list_layer_violations`, and for the new `set_git_glow` and `present_code_flow` keys. InteractionMatrixTests
  enforces it.
- Captures from `run_qa_scene.py --flow` for the MVC flow, plus a Clean Architecture flow: Tiers, rise 10,
  slabs-only. Compare them with the report's two captures.
- The pointer harness on screen; the full suite; the pre-push gate by hand; the Xcode app build.
- §10 status in this file: each item's commit and evidence, as in the pass-1 plan, and **every** deviation from this
  plan, so that a gap like X-1 can't go unlisted again.

---

## 8. Order and size

| Phase | Items | Size | Why here |
| :-- | :-- | :-: | :-- |
| 0 | `--flow` capture, settings isolation | S | Every later item is judged on the MVC scene; QA runs must stop changing the person's settings. |
| A | A1–A6 | ~2 d in S items | Cheap and independent. A1 is a regression from the last pass. |
| B | B1–B4 | ~4 d | The walk-through is what QA exercised, and B1 blocks everything shown in it. |
| C | C1 → C2 → C3 → C4 | ~8 d | Presets need height (C1). Violations need declared layers (C3). C2 is independent and lands between them. |
| D | skipped state | ~1.5 d | Independent: can move earlier if wanted. |
| E | docs, captures, status | ~1 d | Closes the plan. |

---

## 9. Decisions — each with a recommended default, so work can start

1. **Keep, after a walk-through that set the saved slabs aside.** *Recommended:* the walk-through's slabs become the
   person's, **above** the saved ones, and the saved ones come back below them. Nothing is deleted, and Keep's
   tooltip says "Adds these 4 slabs above your 7". *Alternative:* Keep replaces the saved slabs. That matches what was
   on screen, but deletes the person's work without asking.
2. **What "skipped" means.** *Recommended:* tracked files git was told to ignore changes to (skip-worktree,
   assume-unchanged), in cold blue. Untracked files stay "new" in orange, as decided in pass 1 and confirmed by this
   pass ("3 new" works). Ignored and excluded files aren't on the board, so they can't glow.
3. **Layer direction.** *Recommended:* 0 is the core. A dependency from an inner layer to an outer one is a violation;
   outer to inner is healthy; same-layer links are allowed.
4. **"mvc" as a layout name.** *Recommended:* no. MVC is Tiers with three layers. A fourth name that does the same
   thing as Tiers would only add something to learn (NN/g #4, consistency).
5. **`hideUnmatched` vs `slabsOnly`.** *Recommended:* `slabsOnly`, the name the panel uses ("Show slabs only"). A5's
   strict keys make `hideUnmatched` fail with "did you mean slabsOnly?" rather than be ignored.
6. **The tester's MVC flow** (`.verbinal-code/flows/…mvc-architecture-view.json`, untracked). *Recommended:* copy it to
   `qa_test/fixtures/` now as the acceptance scene. Commit it at `.verbinal-code/flows/` once Phase B makes it
   render right, so the repository ships its own architecture walk-through in the Flows tab.
