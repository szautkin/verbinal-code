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

## 10. Status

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
