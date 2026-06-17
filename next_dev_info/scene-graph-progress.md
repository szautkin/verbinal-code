# Scene-graph implementation — progress

- **Branch:** `feat/scene-graph` (off `feat/native-macos-viewer`)
- **Date:** 2026-06-17
- **Plan:** `next_dev_info/3d-scene-graph-plan.md`
- **Status:** Phases 0, 1a, 2 shipped & tested. Checkpoint — Phases 1b / 2b / 3 → 6 remain.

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
- **Scope note**: fully agent-facing + zero render risk. Group *visualization* currently rides the
  multi-glow (select a group → its members glow). Dedicated **group-container rendering** + a **groups
  panel** are **Phase 2b** (below).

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
- **93 tests pass** (was 81 at the start of this run: +6 StructureGraph, +2 Selection, +4 SceneOverlay;
  MCP coverage + description guards extended for all new tools — the surface is now 43 tools).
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

### Phase 2b — group rendering + user panel — *makes groups visible beyond the glow*
- **Group containers in `BoardScene`**: generalize the `promotedDirs` module-container slab (lines ~111–121)
  to any group's member footprint — for v1, a tinted **region outline** (reuse `RegionLinePass`) around the
  members' bounding rect + a label (a solid slab only reads well once members are clustered, which is
  Phase 3). Needs the resolved member footprints, which `BoardScene` computes during build — thread the
  overlay (`AppModel.overlay`) + the resolver into `BoardScene.build` like `legend`.
- **Groups panel**: a Legend-tab-style list (create / rename / recolor / select / delete) + a "Group N"
  button in the board overlay when the selection is non-empty (calls `createGroupFromSelection`).
- Persistence pruning: drop explicit member ids no longer in the graph on load (mirror sprays) so
  `UserDefaults` doesn't accumulate dead ids.

### Phase 3–6 (see plan §13)
3. Pluggable layout providers + onion template + Move-mode drag-rearrange.
4. LOD (collapse/expand + link aggregation/bundling) + picking spatial index.
5. Link visibility / declutter controls + UI.
6. Full MCP mutation surface + the "explain the architecture" workflow.

---

## Recommended next step
The full **agent-facing data + control layer is now done** (read the graph · find · select single/multi ·
create/manage/select groups, all persisted). The remaining work is render/UI-heavy, so it's best done fresh:

- **Phase 2b** (group rendering + panel) — makes the groups the agent creates *visible* beyond the glow.
  Most directly completes the loop the user described ("group and rearrange ... show in 3d scene").
- **Phase 1b** (marquee) — small; finishes the "mouse area selection" ask. Shares input plumbing with
  Phase 3's Move-mode drag, so fold them together.
- **Phase 3** (onion/layered layout + drag-rearrange) — the "represent as onion architecture" payoff.

Suggested order: **2b → (1b + 3 together) → 4 → 5 → 6**.
