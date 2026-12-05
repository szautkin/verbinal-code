# Blueprint Mode UX & Connections Improvement Plan

**Date:** 2026-12-05  
**Source QA Capture:** Live test on `/Users/szautkin/projects/test0` (build `2026-12-05T22:51:51Z`)  
**Scope:** Eliminate leaked slab clutter on new blueprint projects, introduce direct-manipulation & 1-click chain connections, add clickable wire editing, add folder binding to `BlueprintCard`, and fix status/card polish issues — while preserving 100% human ↔ AI parity (every UI edit goes through the same `BlueprintActions` tool path).

---

## Root Causes Diagnosed

1. **Unexpected `·root · 1 file · 4 LOC` grey slab on new projects:**
   - `GitInit.createProject` writes `.gitignore` (4 LOC) and excludes `spec/` in `.verbinal-code/overlay.json`, but `.gitignore` stays visible while `AppModel.blueprintLayer` defaults to `.both`.
2. **Heavy octagon slabs and leaked slab UI on empty blueprint shapes:**
   - `BlueprintProjection` projects each planned part as a `radius = 7` octagon `Slab` (`R2`), and `BoardScene.emitPlateSlabs` renders a full stone plate underneath 0-file ghosts.
   - This leaks `0 files · 0 LOC` on pills (`BoardLabels`), internal `blueprint, bp-entry, entry` tags in `KEY` (`BoardKey`), and orange `"0 files — set a filter above"` warnings in `SlabsPanel`.
3. **Indirect, low-affordance connection UX:**
   - Wiring requires opening `BlueprintCard` → clicking `Connect →` (leaving the card open and overlapping the pill) → clicking a target with no handle, no rubber-band wire, and no glowing target rings.
   - Existing blueprint wires are display-only arcs (`FlowHopPath`) with no click-to-edit or disconnect affordance.
4. **Dead-end card copy & minor polish bugs:**
   - `BlueprintCard` tells the user `(bind its folder)` without providing an editable `boundPaths` field.
   - `CardPlacement` does not reserve space for the island pill directly beneath a shape's rim, causing pinned cards to overlap their own pill.
   - `TrackedTask.wentWrong` counts `.cancelled` (superseded repo loads on project switch) as `failed`, showing a false red `1 failed` status badge.

---

## Implementation Tracks

### Track A — Clean New-Project Visuals (Zero Leaked Slab Plumbing)
- **A1. Smart default layer for code-empty blueprint repos (`BlueprintController.swift`):**
  - Add pure helper `AppModel.hasUserCodeFiles(_ files: [FileEntry], excludedDirs: Set<String>) -> Bool` (ignores excluded dirs and root dotfiles like `.gitignore` / `.gitattributes` / `.editorconfig`).
  - When opening a repo that has a blueprint and no user code files yet, default `blueprintLayer = .blueprint` so `.gitignore` / `·root` never clutters a fresh architecture canvas. When code exists, default to `.both`.
- **A2. Ghost tokens without bulky octagon plates (`BoardScene.swift`, `BoardViewport.swift`, `Renderer.swift`):**
  - Skip emitting solid octagon plates in `emitPlateSlabs` for slabs present in `r.blueprintShells` (planned/building parts with 0 files), keeping a subtle tight contact shadow beneath each ghost.
  - Draw a clean thin colored base halo ring around each visible ghost via `groupEdges` in `BoardViewport`.
  - Guard `Renderer.setPlateRadius` to `p.backdrop` picks so plate resizing cannot deform a ghost silhouette.
  - Once real code lands in a part's folder, `blueprintShells[key]` clears and the solid island slab materializes automatically as the container for those files.
- **A3. Human-friendly pills, `KEY`, and `SlabsPanel` (`BoardLabels.swift`, `IslandModel.swift`, `BoardKey.swift`, `SlabsPanel.swift`):**
  - Ghost pills read **`△ Entry · Planned`** / **`△ Entry · Building…`** instead of `Entry · 0 files · 0 LOC`.
  - `KEY` strips internal `blueprint` / `bp-*` / node-id tags and prints clean role names per height tier (e.g. `height 20  Entry`).
  - `SlabsPanel` moves blueprint-projected slabs out of `Custom slabs` into a collapsed `"Blueprint parts"` disclosure section with role glyph + lifecycle status (no raw filter boxes or orange `"0 files"` warning).

### Track B — User-Friendly Connections & Wire Editor
- **B1. On-shape Quick-Connect Handle (`+` / `→`) + Live Drag-to-Wire (`BlueprintConnectionsOverlay.swift`):**
  - Render a compact `→` / `+` connector handle beside hovered, selected, or unconnected blueprint parts using live camera projection.
  - **Drag handle → drop onto any blueprint part:** auto-unpins cards, renders a live cubic Bezier rubber-band wire to the cursor, displays target snap rings on all other blueprint parts (highlighting when snapped), and connects on release via `blueprintActions.connectBlueprintNodes`.
  - **Click handle:** opens `BlueprintQuickConnectPopover` with:
    1. **Connect to existing part** (1-click list of unconnected parts on the board).
    2. **Add & connect next part** (1-click role palette that creates the new part to the right of the source and wires `source → newPart` in one undoable step).
- **B2. Upgraded `Connect →` click-to-wire mode (`ContentView.swift`, `BlueprintConnectionsOverlay.swift`):**
  - Starting wiring auto-dismisses the pinned `BlueprintCard`.
  - Shows a live rubber-band curve from the source part toward the cursor/hovered target and pulsing clickable target rings over every valid destination part.
- **B3. Clickable Wire Pills & Inline Wire Inspector (`BoardViewport.swift`, `BoardLabelsOverlay.swift`, `BlueprintViews.swift`):**
  - Tag blueprint wire midpoint anchors as `"bpwire:<edgeID>"` and always show a compact clickable midpoint pill (even before labeled, e.g. `→ name wire…`, turning into `→ SignupRequest`).
  - Clicking a wire pill opens `BlueprintEdgePopover` to edit **What travels (`label`)**, **Kind** (`Call` / `Flow` / `Feedback`), **Branch**, **Error policy**, or **Disconnect** — all routed through `updateBlueprintEdge` / `removeBlueprintEdge`.

### Track C — Card Polish, Folder Binding & Honest Activity Bar
- **C1. Inline `Folder` (`boundPaths`) editor on `BlueprintCard` (`BlueprintViews.swift`):**
  - Add an editable `Folder` `CommitText` field directly in `BlueprintCard` so users can bind `src/signup` (or comma-separated folders) right from the card without leaving it.
- **C2. Card/pill clearance & calmer draft warnings (`ContentView.swift`, `BlueprintViews.swift`):**
  - Expand `own` rect downward in `cardRoom` so `CardPlacement` keeps pinned cards off their own floating pill.
  - Keep warning-only draft states calm (amber/neutral instead of alarming full-pill orange on newly dropped parts), reserving red for real errors and broken dependency rules.
- **C3. Honest failure count in Activity Bar (`TrackedTask.swift`):**
  - Change `TrackedTask.wentWrong` to `progress == .failed` so cancelling a superseded load on project switch no longer shows a red `1 failed` badge.

---

## Verification Plan
- Add unit tests in `BlueprintUXTests.swift` covering:
  - Empty-code blueprint detection (`.gitignore` only → `.blueprint` layer; real source file → `.both`).
  - Ghost slabs omit heavy octagon `backdrop` plate instances while preserving ghost picks, `plateBounds`, and `focusPoint` — and materialize their solid slab once code lands.
  - Ghost pill formatting (`△ Entry · Planned` / `Building…`) vs implemented island pill formatting (`1 file · 80 LOC`).
  - Clean `KEY` height tier labels with internal `blueprint`/`bp-*` tags stripped.
  - 1-click `addAndConnectBlueprintPart` creating, positioning, and wiring a part cleanly (with 1 undo).
  - `TrackedTask.wentWrong` false for `.cancelled`, true for `.failed`.
- Run full `swift test --package-path /Users/szautkin/projects/verbinal-code/native --disable-sandbox` and verify all Blueprint, UI, Parity, BoardScene, BoardLabels, and Activity suites pass cleanly.
