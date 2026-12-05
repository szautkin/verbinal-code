# Blueprint Mode Live QA Fixes Plan (`QA-BP-01` – `QA-BP-07`)

**Date:** 2026-12-05  
**Source:** Live visual & interactive QA on `/Users/szautkin/projects/test0` (build `2026-12-05T23:15:56Z`)  
**Goal:** Resolve all 7 concrete UX, layout, and rendering defects caught during live QA while keeping strict DRY reuse and 100% test/MCP parity.

---

## Fix Breakdown

### 1. `QA-BP-01` (High) — Separate User-Hidden Islands from `Blueprint` Layer Filtering
- **Problem:** `HiddenIslandsPill` reads `hiddenIslandsForBuild`, which includes non-blueprint islands filtered by `blueprintLayer == .blueprint`. Fresh projects permanently display `👁 1 island hidden (1 file)  Show all`, and clicking `Show all` does nothing because `showAllIslands()` only clears `overlay.hiddenIslands` and `overlay.slabsOnly`.
- **Fix (`App/IslandModel.swift`, `Shell/BoardTopHUD.swift`):**
  - Introduce `AppModel.userHiddenIslands` (only `overlay.hiddenIslands` + `overlay.slabsOnly`), `AppModel.userHiddenFileCount`, and `AppModel.blueprintLayerHiddenIslands` (non-blueprint islands when `blueprintLayer == .blueprint`).
  - Compose `hiddenIslandsForBuild = userHiddenIslands.union(blueprintLayerHiddenIslands)` (DRY single source of truth).
  - Point `HiddenIslandsPill` at `userHiddenIslands` / `userHiddenFileCount` — removing the phantom pill and recovering ~32 pt of vertical board safe area.

### 2. `QA-BP-02` (High) — Clear Stranded Elevation Riser After Plate Drag
- **Problem:** Dragging a raised shape draws a vertical height riser into `coord.selectionOutline`, but `livePlateDrag` (`committed == true`) returns without clearing `coord.selectionOutline`, leaving a white vertical stick permanently hanging beneath the shape.
- **Fix (`Shell/BoardViewport.swift`):** Clear `coord.selectionOutline?.setSegments([], device: dev)` immediately on commit in `livePlateDrag`.

### 3. `QA-BP-03` (High) — Unclip `BlueprintCard` Footer, Eliminate `+` Handle Bleed, Clear Pill
- **Problem:** Tight `roomHeight` caused `BlueprintCard`'s `ScrollView` to clip the bottom action buttons (`Connect →`, `Play`, `Open .psl`, `Delete`), the pinned node's `+` handle bled through `"What to build"`, and the card clipped `"ned"` on `△ Entry · Planned`.
- **Fix (`Shell/BlueprintViews.swift`, `Shell/BlueprintConnectionsOverlay.swift`, `App/ContentView.swift`):**
  - Move `footer(n)` outside `ScrollView` (pinned below a subtle divider) and raise `BlueprintCard` opacity to `0.88`.
  - Hide a node's `+` handle in `BlueprintConnectionsOverlay.shouldShowHandle` whenever `pinnedPlate == slabID` (unless its quick-connect menu is open).
  - Pad `own` horizontally (`±32 pt`) and downward (`+30 pt`) in `ContentView.cardRoom` so `CardPlacement` keeps the card clear of the centered floating pill.

### 4. `QA-BP-04` (Medium) — Prevent `Wire Editor` Bleed-Through
- **Problem:** `name wire…` pill behind `Wire Editor` showed through the `0.84` popover backdrop.
- **Fix (`Shell/BoardLabelsOverlay.swift`, `Shell/BlueprintConnectionsOverlay.swift`):**
  - Suppress a wire's pill while `model.blueprintEditingEdge == edgeID`.
  - Increase `BlueprintEdgePopover` backdrop opacity to `0.94`.

### 5. `QA-BP-05` (Medium) — Clear 3D Silhouette with `+` Handle at Close Zoom
- **Problem:** At close zoom (`distance ~50`), `handlePosition`'s `50 pt` upper clamp left the `+` handle overlapping the front-right face of the `Process` cube.
- **Fix (`Shell/BlueprintConnectionsOverlay.swift`):** Project the right-edge anchor from the shape's actual half-width plus margin and widen `handlePosition` clamp to `34...86 pt`.

### 6. `QA-BP-06` (Low) — Fix Accessibility Label on Unnamed Wires
- **Problem:** Unnamed wire pills reported `"name wire… travels here"` to accessibility / `list_ui_targets`.
- **Fix (`Shell/BoardLabelsOverlay.swift`):** Return `"Unnamed wire — click to edit"` (and `"\(label) wire — click to edit"` for named blueprint wires) in `BoardLabelsOverlay.spoken(_:)`.

### 7. `QA-BP-07` (Low) — Clean `Slabs` Tab in `Blueprint` Layer + Humanized Rule Tags
- **Problem:** `SlabsPanel` listed `·root 1f` (`.gitignore`) under `Default islands` even while in `Blueprint` layer, and `DependencyRulesSection` showed raw `#bp-entry → #bp-store` / `#blueprint → #blueprint` tags.
- **Fix (`Shell/SlabsPanel.swift`, `Shell/DependencyRulesSection.swift`):**
  - Exclude `blueprintLayerHiddenIslands` from `SlabsPanel.liveBases` (showing a calm hint to switch to `Both` / `Code` in the dock when no other default islands exist).
  - Add `DependencyRulesSection.displayLabel(_:model:)` to format `tag:bp-<role>` as `△ Entry`, `tag:<nodeID>` as `△ Sign-Up Entry`, and `tag:blueprint` as `any blueprint part` (retaining raw rule endpoints in tooltips).

---

## Verification
- Extend `BlueprintUXTests.swift` with unit tests for every fix (`QA-BP-01`, `QA-BP-03`, `QA-BP-05`, `QA-BP-06`, `QA-BP-07`) plus verify `IslandVisibilityTests`, `BoardStatusListsTests`, `BoardLabelsTests`, `BlueprintBoardTests`, `BlueprintUITests`, `BlueprintConvergenceTests`, and `SlabsPanelSnapshotTests`.
- Re-render and visually inspect offscreen snapshots of `BlueprintCard` and `BlueprintEdgePopover` to confirm zero footer clipping and crisp readability.
