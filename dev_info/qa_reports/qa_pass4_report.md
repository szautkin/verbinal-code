# Verbinal Code — QA Pass #4 Report

**Tested Build:** `VerbinalCode` Debug (`2026-12-04T22:54:16Z`, commit `898914b`)  
**Tested Repo:** `verbinal-code` (643 files · 188 MCP tools)

![Pass #4 — 3-Tier Clean Architecture with Floating Slab Pills, Dynamic Board Key, and Multi-Prefix Slabs](./qa_pass4_clean_arch.png)
![Pass #4 — Island Card cut off at bottom edge and positioned too far below focused slab (QA4-04)](./qa_pass4_island_card_cutoff.jpg)

---

## 1. Pass #3 Tickets — All 7 Verified Fixed

| Ticket | Status | Verification Notes |
| :--- | :---: | :--- |
| **QA3-01** `lens.changes` slab name collision | **PASS** | Ephemeral `"Analysis"` slab resolved cleanly inside `lens.changes` with zero ambiguity error against the shadowed saved `"Analysis"` slab. |
| **QA3-02** Elevated slab labels bleeding to `y=0` | **PASS** | Floating vector pills sit cleanly at each slab’s true 3D height (`y=0`, `y=12`, `y=24`) with zero bleed onto lower slabs. |
| **QA3-03** `check_dependencies` duplicate pairs | **PASS** | Deduplicated into `{calls, from, to}` sorted heaviest-first with `"pairs"` counts. |
| **QA3-04** CodeFlow HUD truncation & backticks | **PASS** | Full long title displayed without premature truncation; inline backticks rendered in clean monospace; camera snapshot button added. |
| **QA3-05** Camera occlusion & spotlight folding | **PASS** | Tested with **`underground` & `sky` ON** across stacked tiers (`y=0/12/24`) and reverse stepping `1 → 2 → 3 → 1`. Zero giant black underground cylinders blocked the camera; every step landed on a clear view. |
| **QA3-06** Clipped floor decal (`IUMAN UI SHELI`) | **PASS** | `● Human UI Shell & Pointer · 82 files · 13.3k LOC` rendered crisp and unclipped. |
| **QA3-07** Multi-prefix `under` arrays | **PASS** | All 3 multi-prefix slabs (`Core + MetaRepo`, `Scene + Render`, `Shell + UIPointer`) claimed files from both prefixes cleanly. |

---

## 2. New Features Verified Live

- **Floating Slab Header Pills (`Spec A`):** Crisp `● Name · N files · X.Xk LOC` pills with matching color dots.
- **Contextual Board `KEY` (`Spec D`, `d6bd1e1`):** Dynamically reflects the active view (`cool / red / amber link` in default view; `height 24/12/0`, `beaded arc`, `faded`, and `amber ring` collision warning during `CodeFlow`).
- **Interactive Top Status Pills (`Spec C`, `d6bd1e1`):** `2 selected ⌄`, `1 new ⌄`, and `Slabs only · 6 slabs (217 files) · 14 hidden (444 files) [Show all]`.
- **Island Reach Metadata (`822f9ff`):** `list_islands` reports accurate `reach: {below, bottom, top}`.

---

## 3. New Issues & Feature Requests Found in Pass #4

### P1 — High Priority

#### QA4-04 [UI / Island Card]: Card Positioned Too Far Below Slab & Clipped at Bottom Edge
- **Observed:** When focusing/inspecting `Shell UI`, the new Island Card (`● Shell UI [SLAB] / 61 files · 525 functions · 9,913 LOC`) drops far below the slab on a long thin purple leader line and gets **cut off at the bottom of the window**, hiding everything below the stats line (purpose, top files, links, actions).
- **Expected:**
  1. Reduce the leader-line drop offset (`~16–24 pt`) so the card sits snugly beside the focused slab.
  2. Measure the card’s actual height and **auto-flip above (or to the side of)** the slab when `anchorY + offset + cardHeight > safeBottom`.
  3. **Clamp both X and Y** strictly within the visible canvas safe rect (accounting for the bottom status bar AND the CodeFlow Player HUD when active).
- **Likely Areas:** `Shell/` (Island Card view) and [ContentView.swift](../../native/Sources/VerbinalCode/App/ContentView.swift) / [OverlayController.swift](../../native/Sources/VerbinalCode/App/OverlayController.swift).

#### QA4-05 [UX / Camera]: Floating Bottom-Right "Center & Fit" Button on the 3D Canvas
- **Need:** When users pan, orbit, or zoom deeply into a 3D CodeWorld, it’s easy to lose orientation. There should be an always-accessible floating **"Center & Fit"** button in the **bottom-right corner of the 3D board** (balancing the minimap in the bottom-left).
- **Expected Behavior:**
  - Smoothly animates the camera from *any* position, zoom, or tilt to center and frame the **currently visible** CodeWorld bounding box (fitting all islands normally, or fitting only the visible slabs when `Slabs only` / `CodeFlow` is active) with comfortable margin around the top HUD, `KEY`, minimap, and bottom CodeFlow Player bar.
  - Tooltip shows the keyboard shortcut (`Fit to Screen (F / ⌘0)`).
  - Respects the right-hand Inspector drawer (stays anchored to the bottom-right corner of the **3D canvas**, not hidden behind the sidebar).

---

### P3 — Minor Polish

#### QA4-01 [CodeFlow]: `end_code_flow(keep: false)` Retains Step Selection
- Exiting an ephemeral `CodeFlow` restored slabs, layout, view mode, and `KEY` cleanly, but left Step 1’s `2 selected` active instead of restoring the pre-flow empty selection.

#### QA4-02 [UIPointer]: `open_ui` on Status Pills (`board.selection`, Git pill)
- `open_ui(target: "2 selected")` recognizes `board.selection` as a button, but has no `opens` metadata so an assistant cannot programmatically open the popover via `open_ui` (only point at it).

#### QA4-03 [Board KEY]: Elevation Tier Icons
- `height 24`, `height 12`, and `height 0` in the `KEY` card share the same pale-lavender dot; stepped elevation icons (`▲ / ▬ / ▼`) would distinguish height tiers faster at a glance.
