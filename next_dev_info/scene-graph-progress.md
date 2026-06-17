# Scene-graph implementation — progress

- **Branch:** `feat/scene-graph` (off `feat/native-macos-viewer`)
- **Date:** 2026-06-17
- **Plan:** `next_dev_info/3d-scene-graph-plan.md`
- **Status:** Phases 0, 1a, 2, 2b shipped & tested. Checkpoint — Phases 1b / 3 → 6 remain.

---

## Shipped

### Phase 0 — read-only CodeGraph + MCP structure tools — commit `439d2aa`
- **`Core/StructureGraph.swift`**: canonical `NodeID` scheme (`dir:`/`file:`/`fn:`/`pkg:`/`ch:`) + `CodeGraph`
  (typed `GraphNode`/`GraphEdge`, `contains`/`imports`/`calls`/`external` edges, adjacency + ancestry
  indices) built from the existing analysis. Queries: `children`, `dependencies(direction)`, `find`, `counts`.
- **`AppModel.codeGraph`**: cached accessor, rebuilt on `sceneVersion` change.
- **MCP read tools** (`VerbinalTools`/`AppActions`): `get_structure`, `get_node`, `find_nodes`,
  `get_dependencies`, `select_node` (bridges find → existing selection). `describe_app` gained a Structure
  category. Purely additive — no changes to render/selection paths.
- **Tests**: `StructureGraphTests` (ancestry, dep edges, find filters, limit-reports-total, empty repo,
  NodeID scheme).

### Phase 1a — multi-selection + multi-glow + shift-click + MCP `select_nodes` — commit `d3c4e06`
- **`AppModel.selection: Set<String>`** (canonical NodeIDs) + **`selectPicked(target, additive)`** funnel
  (replace / shift-add / shift-toggle / clear), keeping the primary focus (raw keys, for editor + links)
  in sync. Cleared on view-mode switch.
- **`Renderer`**: single `selectedGlobal` → **`setSelection(ids)`** over a `pickIndexByID` map (built in
  `setScene` from `NodeID.of(pick.target)`); diffs the set so only changed `flags`@84 are poked — **no
  shader/pipeline change**. `click` → `pick` (side-effect-free).
- **`BoardMTKView`**: pick callback now carries the **additive modifier** (shift/cmd) instead of the unused
  click count.
- **`BoardViewport`**: new `selection` input → `renderer.setSelection` in `updateNSView`; re-pushed after a
  scene rebuild (since `setScene` clears the glow).
- **`ContentView`**: `onPick` collapses to `model.selectPicked(target, additive)`.
- **MCP**: `select_function`/`select_file`/`select_node`/`clear_selection` maintain the set; new
  **`select_nodes(ids)`** multi-select (the agent's marquee).
- **Tests**: `SelectionTests` (replace/add/toggle/clear, canonical pkg ids).

### Phase 2 — SceneOverlay + logical groups — commit `7c5bd6c`
- **`Core/SceneOverlay.swift`**: the editable, persisted overlay that **never touches the filesystem**
  (versioned). `BoardGroup` = explicit `Set<NodeID>` **and/or** a `GroupRule` (`kind`/`query`/`under`/
  `imports`, mirroring `find_nodes`). `effectiveMembers` = explicit ∪ rule-matches against the current
  graph — rule membership survives renames/additions and lets agents define groups declaratively.
- **`AppModel`**: `overlay` state, per-repo persistence (`"VerbinalOverlay:"+root`, JSON, loaded in
  `setRepo`, mutating bumps `sceneVersion`); mutators (create/delete/rename/add/remove/setRule/setColor),
  `groupMembers(id)` resolved against `codeGraph`, `createGroupFromSelection`.
- **MCP** (8 tools): `create_group` (explicit + rule in one call), `create_group_from_selection`,
  `list_groups`, `select_group` (glows effective members via the Phase 1a multi-glow),
  `add_to_group`/`remove_from_group`, `rename_group`, `delete_group`.
- **Tests**: `SceneOverlayTests` (Codable round-trip, explicit ∪ rule, rule-only matches, empty-rule).
- **Scope note**: fully agent-facing + zero render risk. Group precise membership shows via the multi-glow
  (select a group → its members glow); the persistent footprint outline lands in Phase 2b.

### Phase 2b — group rendering + create button — commit `04c92f1`
- **`Renderer.boundingBox(ofIDs:)`**: union world AABB of a set of canonical NodeIDs (from the pick AABBs
  the renderer already holds — **no scene-builder surgery**).
- **`AppModel.resolvedGroups()`** (cached per `sceneVersion`): each group → effective member ids + a color
  (hex or a stable id-derived default).
- **`BoardViewport`**: a `groups` input + a dedicated **`groupEdges` `EdgePass`** drawing a **tinted
  rectangle outline** around each group's bounding box (signature-gated; re-derived after a scene rebuild).
  Reuses proven infra — no new pipeline / shader.
- **`ContentView`**: a **"Group (N)" overlay button** creates a group from the current selection.
- **Tests**: `testGroupBoundingBoxFromPicks` + a **visual** `testGroupOutlineRendersOffscreen`
  (`/tmp/verbinal-group.png`, confirmed rendering).
- **v1 limitation** (Phase 3 fixes via clustering): a *scattered* group → a large bounding box; directory-
  based rule groups (the common case) are contiguous and tight.
- **Still missing (small)**: a **groups panel** (list / select / recolor / delete) — agents manage groups
  via MCP today; the user has create (button) + see (outline) + select-by-glow. Fold into Phase 3's UI.

---

## Decisions taken (the plan §14 defaults — autonomous run, 2026-06-17)

| Decision | Choice |
|---|---|
| Overlay storage | `UserDefaults` per-repo (mirror the legend), JSON, pruned on load. In-repo export = later. |
| Drag vs orbit | A **"Move" mode toggle** in the board overlay (mirror the "Edit shapes" button) — drag moves the selection only when Move is on. *(applies in Phase 3)* |
| Group membership | **Both** explicit `Set<NodeID>` and rule-based predicates. *(Phase 2)* |
| Marquee semantics | **All-in-rect** (project pick AABBs to screen; select boxes inside the drag rect). *(Phase 1b)* |
| Onion layers | Manual/agent-assigned first; **auto-infer-from-imports + violation highlighting is a noted follow-up**, not this pass. |
| Incremental rebuild | **Deferred** — full rebuild on change is fine. |

---

## Build / test status
- `swift build` clean; module **Swift-6 clean** (`-swift-version 6`, no errors in our sources).
- **95 tests pass** (was 81 at run start: +6 StructureGraph, +2 Selection, +4 SceneOverlay, +2 group
  render; MCP coverage + description guards extended for all new tools — the surface is now 43 tools).
- Offscreen render harness unchanged (`/tmp/verbinal-board.png`, lightPixels=9637).
- **Not yet live-validated** (would need to launch the GUI): multi-glow visual + `select_nodes` → `capture_scene`.
  The logic is unit-tested + the transport was validated earlier this branch's parent.

---

## Remaining phases

### Phase 1b — marquee (screen-rect area select) — *small, completes the "mouse area selection" ask*
- `BoardMTKView.mouseDragged`: when **shift/cmd** is held, don't orbit — track a drag rect (start→current)
  and emit `onMarquee(rect, committed:)`.
- Draw the rect as a SwiftUI `Rectangle` overlay in `ContentView` (bound to `@State marqueeRect`).
- New `Renderer.picksInScreenRect(_ rect: CGRect, viewSize:) -> Set<String>`: project each `PickEntry`
  AABB centre (or corners) via `camera.viewProjection` to screen; collect NodeIDs whose box falls in the
  rect (all-in-rect). On commit → `model.selection = result` (or union if additive).
- Disambiguation default: **shift/cmd + drag = marquee; plain drag = orbit** (matches the additive-click key).

### Phase 2c (small leftovers from 2b)
- **Groups panel**: a Legend-tab-style list (select / rename / recolor / delete) so the user can manage
  groups without MCP. Add a "Groups" segment to `RightPanel` + a `GroupsPanel` view over the `AppModel`
  mutators. Fold into Phase 3's UI work.
- **Persistence pruning**: drop explicit member ids no longer in the graph on load (mirror sprays) so
  `UserDefaults` doesn't accumulate dead ids.
- **Container polish**: a per-group label + (once Phase 3 clusters members) a solid slab/platform instead
  of just the outline.

### Phase 3–6 (see plan §13)
3. Pluggable layout providers + onion template + Move-mode drag-rearrange.
4. LOD (collapse/expand + link aggregation/bundling) + picking spatial index.
5. Link visibility / declutter controls + UI.
6. Full MCP mutation surface + the "explain the architecture" workflow.

---

## Recommended next step
**Select + group + show-in-3D are done** (read graph · find · single/multi-select · create/manage/select
groups, persisted, with visible footprint outlines). What remains is the **"rearrange"** half:

- **Phase 3** (the payoff) — pluggable layout providers + an **onion/layered template** + **Move-mode
  drag-rearrange** (manual position overrides in the overlay). This is "represent the repo as onion
  architecture without moving files." Biggest scene-builder change — do it fresh.
- **Phase 1b** (marquee) — small; finishes "mouse area selection". Shares input plumbing with Phase 3's
  Move-mode drag → fold together.
- **Phase 2c** (groups panel + pruning + container polish) — small UI leftovers; fold into Phase 3's UI.

Suggested order: **Phase 3 (with 1b + 2c folded in) → 4 (LOD) → 5 (link declutter) → 6 (MCP layout/onion tools)**.
