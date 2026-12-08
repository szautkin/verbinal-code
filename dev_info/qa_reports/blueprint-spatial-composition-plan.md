# Blueprint Spatial Composition, Auto-Framing & Polish Plan

**Date:** 2026-12-05  
**Trigger:** Live QA on the 11-component C# .NET Core + React TypeScript `blogpost-site` project + user capture (`Inspector` hidden)  
**Design Ethos:** Treat 3D software architecture layout as **spatial art** — marrying Gestalt visual grouping, architectural amphitheater staging, Tufte visual hierarchy, and Don Norman affordances so every blueprint opens framed, balanced, and readable at first glance without manual camera wrestling.

---

## Part I — Baked-In Spatial Composition Rules (The Art Engine)

### Rule 1 — Sightline Honesty: Architectural Camera Direction (`App/BoardFit.swift`)
- **Problem observed:** `Camera.homeDirection` (`azimuth = 40.1°, elevation = 28.6°`) was tuned for a square archipelago of code clusters. Viewed at `40°`, a left-to-right architectural diagram foreshortens along the `x ≈ z` diagonal — piling all 5 outer-tier components (`auth_ui`, `blog_feed_editor_ui`, `api_client`, `auth_controller`, `posts_controller`) into one overlapping cluster in the upper-left.
- **Spatial Rule:** When a board is showing a blueprint (`blueprint != nil && blueprintLayer != .code`), `fitWhatIsShown()` uses a calm **architectural 3/4 elevation hero angle** (`azimuth ≈ -10° / -0.175 rad`, `elevation ≈ 32° / 0.56 rad`):
  - **Left → Right (`+X`)** reads cleanly as **pipeline / request flow**.
  - **Back → Front (`-Z → +Z`)** reads cleanly as **parallel swimlanes** (e.g., Auth lane vs. Posts CRUD lane).
  - **Height (`+Y`)** reads cleanly as **architectural abstraction terrace** (`View/Entry/External = 20` → `Process/Decision = 10` → `Store = 0`).
  - Zero diagonal sightline stacking!

### Rule 2 — Deterministic Sugiyama / Amphitheater Layout Engine (`App/BlueprintLayout.swift` + `BlueprintProjection.swift`)
- **Problem observed:** `BlueprintProjection.project` currently drops new nodes along a 1D horizontal rail (`x = 0, 34, 68, …, 340`, `z = 0`). Beyond 4 nodes, a linear rail is unreadable and forces manual `set_island` placement.
- **Spatial Rule:** Replace linear placement with a pure, deterministic **5-stage Spatial Composition Engine** (`BlueprintLayout.compose(_ graph:catalog:)`):
  1. **Longest-Path Topological Column Ranking** (ignoring `feedback` wires): places sources at `Col 0` (`Views`) and advances each dependent strictly rightward (`Col 1: Client` → `Col 2: APIs` → `Col 3: Guard` → `Col 4: Services` → `Col 5: Stores & Externals`).
  2. **Barycenter Crossing Minimization (2-pass forward/backward sweep):** sorts nodes within each column along `Z` by the average `Z` of their upstream/downstream neighbors, automatically grouping cohesive streams (Auth lane vs. Posts CRUD lane) with **minimum wire crossings**.
  3. **Generous Whitespace & Golden Aspect Rhythm:** default `spacingX = 52`, `laneGapZ = 44`, centered symmetrically around `z = 0`, expanding column gaps dynamically when adjacent columns have dense fan-out or long titles so every shape sits in open negative space.
  4. **Amphitheater Depth Stagger (Elevation Harmony):** applies a subtle depth offset by tier (`y = 20` slightly recessed, `y = 0` gently forward) so upper-tier silhouettes and arcs never visually eclipse lower-tier components beneath them from the `32°` hero view.
  5. **Respect Human Placement + 1-Click Re-Compose:** automatic composition places newly added/unplaced parts (honoring R2: never overwriting where the person moved a part), paired with an explicit **`Arrange Blueprint`** button (in `Arrange ▾` menu & `Blueprint` pill) and `arrange_blueprint` MCP tool (undoable in 1 step!) that re-composes the whole board on demand.

### Rule 3 — Visual Typography Hierarchy: Nouns Always Beat Verbs (`Scene/BoardLabels.swift`, `App/IslandModel.swift`)
- **Problem observed:** In the 11-part `blogpost-site` screenshot, **4 of 11 component names vanished** (`Blog Feed & Editor UI`, `Typed HTTP API Client`, `Auth API Controller`, `User Store`) because `Kind.flow = -2` (wire pills) outranked `Kind.island = -1` (component pills) in collision avoidance, AND repeating `· Planned` on all 11 pills added ~75 pt of redundant width to every label.
- **Spatial Rules:**
  1. **Component Names First:** When a blueprint is active (and no `CodeFlow` walkthrough is running), give blueprint component pills **higher placement priority than blueprint wire pills** so **100% of component names stay legible at overview zoom**. Wire labels claim the remaining open space around components (and always show on hover, selection, or walkthrough).
  2. **Zero-Redundancy Status Pills:** When *every* visible blueprint part is still `Planned` (0 built, 0 building), omit the repeated `· Planned` suffix on the floating pill (the ghost silhouette + `KEY` already signify planned!), saving ~70 pt per pill and dramatically reducing label collisions. As soon as any part enters `Building…` or gets real code files (`3 files · 180 LOC`), show status/counts where they carry real information (Tufte: maximize data-ink ratio).

### Rule 4 — Sculptural Wire Choreography (`Scene/FlowPaths.swift`)
- **Spatial Rule:** Shape arc elevation by wire semantics so forward flow and feedback loops occupy distinct visual planes:
  - Short forward calls use crisp, low, taut arcs (less vertical noise).
  - Cross-lane hops use clean medium arcs.
  - **`feedback` wires** (retries, auth redirects like `UnauthorizedRedirect`) arch gracefully higher above the forward plane, reading immediately as an outer return ribbon without slicing across forward labels.

### Rule 5 — Automatic Camera Framing on Arrival (`App/BlueprintController.swift`, `Shell/BoardViewport.swift`)
- **Problem observed:** Opening a blank project parked the camera at `(0, 0, 0), distance = 25`; adding parts left them off-screen until the user manually clicked `Center & Fit`.
- **Spatial Rule:** Introduce `AppModel.pendingBlueprintAutoFit = false`:
  - Arm `pendingBlueprintAutoFit = true` whenever:
    - a blueprint transitions from `0` nodes → `>= 1` nodes,
    - a batch adds `>= 2` parts or `arrange_blueprint` runs, or
    - a blueprint repo opens with parts already present.
  - Consume `pendingBlueprintAutoFit` inside `BoardViewport.applyBuiltBoard` **immediately after** `renderer.setScene(board)` populates `pickBoxes()`, calling `fitWhatIsShown()` with the Blueprint hero angle — guaranteeing the full composition lands smoothly in view on the very first frame.

---

## Part II — Additional Live QA Issues Revealed & Exact Fixes

| ID | Severity | Issue Observed | Root Cause | Exact Fix |
| :--- | :---: | :--- | :--- | :--- |
| **QA-BP-08** | **Critical** | Hiding the right Inspector clips the `Blueprint · 11 parts` pill and top of `KEY` behind the macOS window toolbar (seen in user's screenshot). | In `ContentView.swift`, `BoardViewport(...).ignoresSafeArea()` is the sole child of `HSplitView` when `RightPanel` is hidden, propagating top safe-area ignoring up to `ZStack` and sliding `BoardTopHUD` + `BoardKeyView` up by ~52 pt into the titlebar. | Keep the board HUD overlays inside a safe-area-respecting container (only apply `.ignoresSafeArea()` to the background Metal surface via `.background`, or add `GeometryReader`'s `safeAreaInsets.top` guard) so `BoardTopHUD` and `BoardKeyView` stay cleanly below the toolbar regardless of `inspectorVisible`. |
| **QA-BP-09** | **High** | Freshly populated blueprint is hidden off-camera until clicking `Center & Fit`. | `applyBuiltBoard` only recentered on `pendingPlateRecenter`, never on `0 → N` blueprint population or bulk layout updates. | Wire `pendingBlueprintAutoFit` (Rule 5 above) so `applyBuiltBoard` automatically runs `fitWhatIsShown()` once the new board's `pickBoxes()` land. |
| **QA-BP-10** | **Medium** | `"An empty blueprint"` (`BlueprintStarterCue`) sits pinned in the top-left corner instead of centered on a blank project. | `ContentView`'s outer `ZStack` uses `alignment: .topLeading`. | Apply `.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)` to `BlueprintStarterCue` in `ContentView.swift`. |
| **QA-BP-11** | **Medium** | Long dependency rules in `Slabs` tab truncate right through the `→` arrow (`◇ Auth & Ownership…ession Service (.NET)`). | `DependencyRulesSection.swift` concatenates `from`, `→`, and `to` in a single `Text` with `.truncationMode(.middle)`. | Render `from`, `→`, and `to` as three sibling `Text` views in the `HStack` (`→` `.fixedSize()`, endpoints `.truncationMode(.tail)`) so the direction arrow is always legible. |
| **QA-BP-12** | **Medium** | Fan-out wires from a shared node (`api_client` → `HttpAuthRequest` & `HttpPostRequest`) share the union of source `contracts.outputs` in `contracts.psl`. | `BlueprintEdge` has no per-edge `payloadFields`, so `PSLCompiler` falls back to `fromNode.contracts.outputs` for every outgoing edge. | Add optional `payloadFields: [BlueprintField]` to `BlueprintEdge` (backwards-compatible in `architecture.json`, accepted by `connect_blueprint_nodes` / `update_blueprint_edge`), letting `PSLCompiler` emit narrow per-wire `RECORD`s when supplied and falling back to source `outputs` when omitted. |
| **QA-BP-13** | **Low** | At extreme macro zoom (`camera_frame` filling ~300 px), the `+` handle's `86 pt` cap keeps it inside the shape face. | `BlueprintConnectionsOverlay.handlePosition` caps `dx` at `86 pt`. | Remove the fixed `86 pt` ceiling (use `max(rawDx, 34)` clamped only to keep the handle inside viewport bounds). |

---

## Part III — Phased Execution Plan & Verification Gates

1. **Phase 1 — Critical Viewport & Chrome Fixes (`QA-BP-08`, `QA-BP-09`, `QA-BP-10`, `QA-BP-11`, `QA-BP-13`):**
   - Fix safe-area top HUD clipping with Inspector hidden (`ContentView.swift`).
   - Wire `pendingBlueprintAutoFit` (`BlueprintController.swift`, `BoardViewport.swift`).
   - Center `BlueprintStarterCue`, preserve `→` arrows in `DependencyRulesSection.swift`, and uncap macro-zoom `+` handle offset.
2. **Phase 2 — Spatial Art & Composition Engine (Rules 1, 2, 4):**
   - Implement pure `BlueprintLayout.swift` (topological columns + barycenter crossing minimization + whitespace rhythm + amphitheater tier depth stagger).
   - Wire into `BlueprintProjection.swift`, add Blueprint hero angle (`azimuth = -10°, elevation = 32°`) in `BoardFit.swift`, add `arrange_blueprint` MCP tool + `Arrange Blueprint` UI action, and refine `FlowPaths.arc` for crisp forward vs. elevated feedback loops.
3. **Phase 3 — Label Typography Hierarchy & Per-Wire Records (Rule 3 + `QA-BP-12`):**
   - Invert Blueprint pill precedence (component names over wire labels) + omit redundant `· Planned` when all parts are planned (`BoardLabels.swift`, `IslandModel.swift`).
   - Add optional `BlueprintEdge.payloadFields` to `BlueprintModel.swift`, `BlueprintActions.swift`, and `PSLCompiler.swift`.
4. **Phase 4 — Unit Tests & Live Visual QA Gate on `blogpost-site`:**
   - Unit-test `BlueprintLayout` (zero collisions, monotonic left→right column ordering, crossing reduction, golden aspect ratio), `BoardLabels` blueprint precedence, `BoardFit` hero angle, and `payloadFields` compilation.
   - Re-open `/Users/szautkin/projects/blogpost-site`, verify with Inspector **both open and hidden**, run `arrange_blueprint`, inspect live `capture_view`, and verify:
     - **0** manual `Fit to View` needed on open/population,
     - **0** top HUD / `KEY` clipping when Inspector is collapsed,
     - **11 / 11** component names legible with **0** back-row pile-up,
     - **100%** passing `swift test`.
