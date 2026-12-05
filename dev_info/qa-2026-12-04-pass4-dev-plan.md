# QA pass 4 (2026-12-04) — dev plan: fixes and missing features

**Source:** [qa_reports/qa_pass4_report.md](qa_reports/qa_pass4_report.md), with two captures:
[Clean Architecture with the pills and the key](qa_reports/qa_pass4_clean_arch.png) and
[the island card cut off at the bottom](qa_reports/qa_pass4_island_card_cutoff.jpg).
- The tester ran a Debug build of commit `898914b` (2026-12-04T22:54Z) on this repository: 643 files, 188 MCP tools.
- All 7 pass-3 tickets were verified fixed, with the underground and sky tiers on and stepping 1 → 2 → 3 → 1.
- The pass-3 features were verified live: the name pills, the key, the status pills, `list_islands` reach.

**What this pass found:**
- **One P1 bug:** the island card hangs far below its island and is cut off at the bottom of the window.
- **One P1 feature:** a "Center & Fit" button on the board.
- **Three polish items:**
  - Exit keeps the walk-through's selection.
  - `open_ui` can't open the status pills' lists.
  - The key's heights all wear the same dot.

**Branch:** feat/scene-graph. One always-green commit per item. **Commits stay local:** nothing is pushed until the
GitHub Actions minutes are back. The pre-push gate is run by hand.

**Design rule (standing):** every UI decision cites Norman or an NN/g heuristic:
- Norman: signifiers, mapping, feedback, constraints.
- NN/g: #1 visibility of status, #3 user control, #4 consistency, #6 recognition rather than recall, #8 minimalist
  design.

Engineering follows The Pragmatic Programmer: DRY, crash early, test ruthlessly, no broken windows.

---

## 1. Triage: what the code says about each finding

Every finding was checked against the source before planning.
- **Confirmed** means the cause is in the code at the line given.
- **Repro first** means the symptom is plausible but its cause must be measured before fixing.

| ID | Verdict | Cause in the code | Size |
| :-- | :-- | :-- | :-: |
| **QA4-04** the island card far below its island, cut off | **Confirmed in part; the clipping is repro first** | **The long tether:** the placement solver prefers a slot near the anchor by only 40 points per slot, while every square point it covers on another island costs one point (`CardPlacement.swift:46,50`). On a crowded board, every near slot covers some island, so a slot at the board's edge wins, across the board on a long tether. **Avoided in the wrong place:** islands are avoided at the height range 0…6 (`ContentView.swift:278`), so islands raised to 12 or 24 are avoided where they are not and covered where they are. **Chrome it doesn't know:** the card keeps off only a 48-point top strip and the minimap (`ContentView.swift:268-269`), not the status column (three pills tall in the capture), the key, or the walk-through bar. **The clipping, repro first:** the card is clamped to the board's frame using a measured size that starts as a guess (260 × 300) and is corrected after layout (`CardPlacement.swift:74,90`). Suspects: the pinned card's real height lagging that measurement, or the board's frame reaching under the activity bar. Phase 0 measures which. | M |
| **QA4-05** a "Center & Fit" button | **Partly exists** | Go ▸ Home (⌘0) and F (frame the selection, else Home) exist (`AppDelegate.swift:298`, `BoardViewport.swift:234-245`), but there is no button on the board. Home is the framing saved when the repository was loaded (`Camera.saveHome`, `BoardViewport.swift:1075`). After islands move, "Slabs only" hides most of them, or a walk-through lays out its own, Home frames a board that is no longer there. The fit fills the whole viewport (`Camera.fitPose`) and ignores the status column, the key, the minimap and the walk-through bar. | M |
| **QA4-01** Exit keeps the step's selection | **Confirmed, and wider** | The temporary view's snapshot has no selection (`ViewLens.swift:26-38`). **Wider:** it has no island in focus either. A step about one island makes it the board's focus (`CodeFlowActions.swift:223`, pass-3 C1), and after Exit that island stays in focus with the others dimmed. | S |
| **QA4-02** `open_ui` can't open the status pills' lists | **Confirmed** | `board.selection` and `board.git` are tagged without `opens` (`BoardStatusLists.swift:28`, `GitGlowViews.swift:44`), and their popovers aren't registered as presentations. The toolbar's popovers are (`AppToolbar.swift:318-319`: `pointable(…, opens:)` + `uiPresented`). | S |
| **QA4-03** the key's heights look alike | **Confirmed** | Every height entry is the same pale dot (`BoardKey.swift:39`). | S |

Sizes: **S** = under half a day, **M** = 1–2 days.

---

## 2. Phase 0: reproduce the cut-off card, measured

1. **An island's card opens for an assistant, as it does for the person.** This is parity, and it is also how the
   harness can pin a card without synthesizing a click.
   - The pinned card is registered as a presentation, "Island Card".
   - An island's name pill is tagged `opens: "Island Card"`, so `open_ui island.<key>` presses it once, as a click
     would. `close_ui "Island Card"` unpins it.
2. **`run_qa_scene.py` checks where the card lands.** It pins a card on every island in the fixtures, at each
   walk-through step, and reads the card's frame from the accessibility tree. It records three things:
   - whether any part of the card falls outside the board's visible area (above the activity bar, clear of the
     walk-through bar, the status column and the key);
   - the tether's length;
   - whether the card covers its own island.
3. Today's numbers go in §10 before any fix. The likely cause of the clipping (the size lagging, or the board's
   frame) is named from them.

**Done when:** the cut-off card reproduces in numbers.

---

## 3. Phase A: the island card stays beside its island and on screen (QA4-04)

| # | Change | Principle | Test that fails today |
| :-- | :-- | :-- | :-- |
| **A1** | **The card has a safe area:** the board minus the activity bar, the walk-through bar (while up), the status column, the key and the minimap, each at its **real frame** (the bar's and the key's are already reported; the status column and minimap report theirs too). The card is clamped inside it on both axes, as a hard limit. | Visibility (#1): a card cut off says nothing. | A pinned card at the bottom of the board, or under the bar, ends inside the safe area. |
| **A2** | **Placed at its measured size, never a guess.** The card is laid out before it is shown (invisible for its first frame), then placed. When it grows (hover to pinned), it is placed again before it is drawn larger. | Feedback (Norman): what is drawn is where it will stay. | A card grown from 120 to 420 points stays within the safe area in the same frame. |
| **A3** | **Near first.** The gap to the anchor goes from 26 to 18 points. The score weighs distance from the anchor against what the card covers: covering a little of another island beats crossing the board. The card never covers its own island or any chrome. Below the anchor first, then above, then the sides; a card too tall for below flips above or to the side. | Mapping (Norman): a callout sits by what it labels. | Islands on every side: the chosen slot is within 40 points of the anchor, not an edge slot. A card taller than the space below flips above. |
| **A4** | **Islands avoided where they are,** at their own height range (pass-3 C4's reach), not 0…6. | — | An island raised to 24: its projected box is where its plate is drawn. |

These are pure solver tests (`CardPlacementTests`), plus Phase 0's on-screen check, now passing on all four
fixtures.

---

## 4. Phase B: "Center & Fit" (QA4-05)

**B1 · One "fit what is shown".**
- **What it frames:** the box of what is drawn now. Hidden islands are not drawn, so "Slabs only" fits the slabs;
  in a walk-through, the view's own islands; under the spotlight, nothing folded counts.
- **How:** the box is fitted into the board's safe area (A1's: between the status column and the bar, beside the
  key and the minimap), centred there. It is seen from the home angle (decision 1).
- **Who uses it — one function (DRY):**
  - Go ▸ Home (⌘0);
  - F with nothing selected;
  - `camera_reset`;
  - the button.
- Home stops being a pose saved at load.

*Principle:* user control and freedom (#3): one step back to "I can see everything", from anywhere.

*Test:*
- The fitted pose projects every drawn island inside the safe area, with "Slabs only" fitting only the slabs.
- Home, F (nothing selected), `camera_reset` and the button give the same pose.
- After an island moves, Home frames where it is now.

**B2 · The button.**
- Bottom right of the board, opposite the minimap, so the bottom row reads minimap · bar · fit. The walk-through
  bar leaves room for it.
- An icon button labelled "Center & Fit", with the tooltip "Center & Fit — F, ⌘0", tagged `board.fit`.
- It is part of the board, so it stays at the board's corner whether the inspector is open or not.

*Principle:* a signifier for a hidden key (Norman); recognition over recall (#6).

*Test:* the harness finds `board.fit` on screen. After the camera is sent far away, `camera_reset` puts every island
back in view. The button sits right of the bar and never overlaps it.

---

## 5. Phase C: polish

| # | Change | Principle | Test |
| :-- | :-- | :-- | :-- |
| **C1 · QA4-01, wider** | The temporary view saves the selection and the island in focus. Exit puts both back; Keep keeps what is on the board. The file open in the Code tab stays (decision 2). | Reversibility; Exit puts back what was (pass-2 decision). | Nothing selected, no focus → a walk-through selects two files and focuses an island → Exit: nothing selected, no focus, nothing dimmed. |
| **C2 · QA4-02** | "N selected" and the git pill are tagged `opens: "Selection"` and `opens: "Git Changes"`, and their popovers are registered as presentations, so `open_ui` and `close_ui` reach them as they reach the toolbar's. The island card follows Phase 0. | Agent parity: what the person can open, an assistant can. | `list_ui_targets` lists both pills with `opens`; `open_ui "Selection"` shows the list and `close_ui` closes it. |
| **C3 · QA4-03** | Each height in the key gets a stepped mark: a small stack of bars, one per height in use (at most 5), with its own lit. The top tier lights the top bar, the ground the bottom one. `get_current_view`'s key says the tier too: "height 24 — top of 3". | Recognition (#6): the mark says where in the stack, at a glance. | Three heights → three different marks; the key's lines in `get_current_view` carry the tier. |

---

## 6. Phase D: verification and docs

- **X-1 · captures show cards where they are:** while `capture_view` renders, the cards drop their 3-D tilt (one frame,
  flat), so the capture shows the card at its real place; the screen keeps the look.

- `run_qa_scene.py --flow` on all four fixtures, with Phase 0's card checks passing for every island and step. Exit
  must still restore the layout exactly; the selection and the focus are now checked too.
- The pointer harness: `board.fit`, the pills' `opens`, and the island card through `open_ui` / `close_ui`.
- `docs/agent-ui-parity.md`: rows for the fit button and the island card's `open_ui`.
- The full suite, the pre-push gate by hand, the Xcode app build.
- §10: every deviation, and a comparison with the report's two captures.

---

## 7. Order and size

| Phase | Items | Size | Why here |
| :-- | :-- | :-: | :-- |
| 0 | the island card through `open_ui`, the harness's card check, today's numbers | ~0.5 d | The clipping's cause is measured, not guessed. |
| A | A1 → A2 → A3 → A4 | ~2 d | P1. A1's safe area is what B1 fits into. |
| B | B1 → B2 | ~1.5 d | P1. Uses A1's safe area. |
| C | C1, C2, C3 | ~1 d | Independent and small. |
| D | captures, harness, docs, status | ~0.5 d | Closes the plan. |

About 5.5 days.

---

## 8. Decisions

**Defaults this plan uses unless the person says otherwise:**
1. **"Center & Fit" looks from the home angle** (the map view the board opens with), from wherever the camera is —
   the report's "from any position, zoom or tilt". Keeping the person's current angle instead is the alternative.
2. **Exit restores the selection and the island in focus;** the file open in the Code tab stays (the person may be
   reading it).
3. **A card would rather cover a little of another island than cross the board**; never its own island, never any
   chrome.
4. **An assistant can open and close an island's card** (`open_ui` / `close_ui "Island Card"`), as the person does by
   clicking its pill.

---

## 9. Found while checking

Folded into the items above:
- **Exit leaves the step's island in focus** (QA4-01's wider half), in C1.
- **Islands are avoided at the wrong height** (QA4-04), in A4.
- **Home is the load's framing** (QA4-05), in B1.

---

## 10. Status — complete (2026-12-04)

Every item above is built, tested and committed on feat/scene-graph — **locally only**: nothing pushed (the GitHub
Actions minutes are out). 11 commits for this plan, 7086bab … and this status (see `git log 3f9921b..`).

**Final checks:**
- Full suite: 1,283 tests, 0 failures (19 skips: the opt-in benchmarks and large-repository tests). One run in
  between reported 2 accessibility failures while the person's own app quit beside it; the runs before and after
  are clean.
- The pre-push gate, run by hand: native tests, ParserKit tests, no tree-sitter in the binary, release perf budgets — all green.
- The Xcode app scheme builds with all of it.
- The on-screen pointer harness: **63 pass, 0 fail**, with this plan's checks: the Center & Fit button (`board.fit`),
  `camera_reset` from far away putting the islands back in view, Go ▸ Center & Fit on ⌘0 (read from the running
  app's menu), an island's card pinned and unpinned through `open_ui` / `close_ui "Island Card"`, and the
  selection's list through `open_ui` / `close_ui "Selection"`.
- `run_qa_scene.py --flow` on all four fixtures — every card in sight pinned, at the first and last step: **whole, on
  screen and clear of the chrome**; every step sees all of its subject; Exit puts back the whole layout and now the
  selection too:
  - `clean-arch-3-tiers`: 26 / 0 (step 2: no island pill in sight from its camera — its islands under the tier above);
  - `story-5w1h`: 48 / 0 (step 1 the same pose after step 6);
  - `mvc-architecture-view`: 29 / 0 (19 cards);
  - `layered-recipe-this-repo`: 30 / 0.
  Captures: `qa_test/out/pass4-final-*`; before any fix: `qa_test/out/pass4-before-*`.

### Before and after (the cards, on screen)

| Fixture, step | Before (phase 0) | After |
| :-- | :-- | :-- |
| clean-arch, 1 | 4 cards, **all under the walk-through bar**, at one spot; up to 322 pt from their island | all 4 whole and clear; 0, 2, 20, 20 pt from their island's pill |
| clean-arch, 2 | under the "Slabs only" pill | no pill in sight from this step's camera (its island under the tier above) — no card to pin |
| story, 1 | 258 pt away | 4 pt |
| story, 8 | UI Pointer's under the key and the pill; 338, 385 pt | all 7 clear; 0 ×4, 20, 20, and 423 pt (an island in focus that fills the view) |

**Compared with the report's two captures:**

| The report's capture showed | Now |
| :-- | :-- |
| `qa_pass4_island_card_cutoff.jpg`: Shell UI's card on a long leader line, cut off at the bottom of the window after its numbers | The card sits beside its island (most within 20 pt of its name pill), whole: never below the activity bar, never under the walk-through bar, the key or the status pills; in a board too short for it, its lower part scrolls |
| `qa_pass4_clean_arch.png`: the key's three heights in one pale dot | Each height a stepped mark — top, middle, ground — and "top of 3" for VoiceOver and `get_current_view` |
| (the report) after Exit, Step 1's "2 selected" still up | Nothing selected and no island in focus after Exit, as before the walk-through |
| (the report) no way back to the whole world but the menu | A Center & Fit button at the board's bottom right: what is shown, framed clear of the pills, the key, the minimap and the bar |

| Item | Commit | Evidence |
| :-- | :-- | :-- |
| 0 · cards measured | 7086bab | The island card is a presentation; `open_ui island.<key>` pins it; the harness measured every card in sight (table above). |
| A1–A4 · QA4-04 | a9aa953 | Solver tests: below first, flip above, chrome never covered, near beats far, its own island avoided before others, the safe area hard on both axes, hysteresis. On screen: every card whole and clear. |
| B1, B2 · QA4-05 | 8ee455d | The box lands inside the free part of the view (orthographic and perspective); Home, F (nothing selected), `camera_reset`, `navigate_to "home"` and the button give one pose; it follows the islands when they move. |
| C1 · QA4-01 | 3ee9216 | Exit: nothing selected and no focus, as before; what the person had selected comes back; Keep keeps. |
| C2 · QA4-02 | eeb9225 | `open_ui "Selection"` presses the pill and shows the list; `close_ui` closes it (a real window, in-process). |
| C3 · QA4-03 | daca846 | Two heights, two marks; "top of 2", "2nd of 3 from the top"; the `tier` in `get_current_view`. |
| D · X-1, harness isolation | 585f509 | A window capture waits for the cards to lie flat; a harness run's app and bridge use their own MCP folder. |
| D · the suite's sidecar | 0d75703 | The whole suite leaves the person's MCP socket file as it was. |

**Decisions, as taken:** §8's four defaults, as written.

**Where the build differs from the plan, and why — every one:**
- **A3:** "covering a little of another island beats crossing the board" took weights, not a rule: a point of distance
  costs 25, a square point of another island 0.03, of its own 0.06. With its own island in focus and filling the view,
  covering some of it is unavoidable, and a card may still sit 120–230 pt away; most sit within 20 pt of the pill.
- **A2:** a pinned card is never taller than the free band between the board's top and bottom chrome (found in the
  final run, in a shorter window: a card as tall as the board could only sit on the walk-through bar); its lower part
  scrolls. The card is placed at its measured size with 6 % of room for its 3-D lean (it draws slightly beyond its
  layout box). `ViewThatFits` was tried for the scrolling lower part and dropped: a scroll view takes all the room it
  is offered, so every card became as tall as the board — the lower part is measured instead, and scrolls only when
  it must.
- **B1:** the board's room (its bounds and its controls' frames) became one function shared by the cards and the fit
  (`AppModel.boardRoom`); `navigate_to "home"` joined the fit too (it mirrored the menu item). The menu item is now
  "Center & Fit" (it was "Home").
- **D, X-1:** fixed by flattening the cards for one redraw while `capture_view` draws (about 80 ms of flat cards on
  screen during an assistant's capture), with an image tool that may wait (`VerbinalTool.liveRich`).
- **Found and fixed along the way, not in the plan:**
  - **The harness took over the person's assistants' MCP socket file** (one shared file): during a run their Claude
    Desktop bridges could reach the throwaway app, and after it the file pointed at a dead socket. A run now keeps to
    its own folder (`VERBINAL_MCP_DIR`, development builds only). The file on this machine was put back by hand.
  - **The test suite deleted that file on every run** (a round-trip test wrote and cleared the real one), cutting a
    running app off from its assistants — the pre-push gate included. It now uses its own folder.
  - The key's tag and frame were its fold button's (X-2) — fixed in A1.

### Phase 0 — measured before any fix (2026-12-04)

Every island card in sight pinned as the person pins it (`open_ui island.<key>`), its frame read from the
accessibility tree, at the first and last step of both pass-3 fixtures (board 1,155 × 850 pt):

| Fixture, step | Cards | Problems | Distance card ↔ its island's pill (pt) |
| :-- | :-: | :-- | :-- |
| clean-arch, 1 | 4 | **all 4 under the walk-through bar** (by 12 pt), at one spot (625, 200) whichever island | 0, 46, 312, 322 |
| clean-arch, 2 | 1 | under the "Slabs only" pill | 53 |
| story, 1 | 1 | — | 258 |
| story, 8 | 7 | UI Pointer's under the key and the "Slabs only" pill | 0 ×5, 338, 385 |

- **The window cut-off itself did not reproduce at this size** (no card's frame was clipped by the window). A pinned
  card is 550–640 pt tall (landmarks, connections, actions, the x/y/z fields), so in a shorter board it cannot fit
  between the status column and the bar, and the clamp only knows the viewport. A1 (the real safe area, both axes)
  and A2 (the measured size, before it is shown) cover both suspects.
- **Found while measuring:**
  - **X-1 · `capture_view` draws the tilted cards somewhere else.** It re-renders the window with `cacheDisplay`
    (`WindowCapture.swift:24-25`), which places 3-D–transformed layers (the card's `rotation3DEffect`,
    `HoloPanel.swift`) wrongly: in `pass4-before-story-step1-card.png` the card is drawn at the board's top left while
    its leader line and close button are where it really is. A capture of a card can mislead the person, an
    assistant, and QA. In D.
  - **X-2 · the key's accessibility frame is its fold button** (21 × 13 pt): the tag sits on a `Group`, which hands it
    to a child. The harness can't keep cards off what it can't measure. In A1.
