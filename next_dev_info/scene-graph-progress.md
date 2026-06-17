# Scene-graph implementation — progress

- **Branch:** `feat/scene-graph` (off `feat/native-macos-viewer`)
- **Date:** 2026-06-17
- **Plan:** `next_dev_info/3d-scene-graph-plan.md`
- **Status:** Phases 0 + 1a shipped & tested. Checkpoint — Phases 1b → 6 remain.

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
- **89 tests pass** (was 81 at the start of this run: +6 StructureGraph, +2 Selection; MCP coverage +
  description guards extended for the 6 new tools).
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

### Phase 2 — SceneOverlay + groups — *the bigger agent-value increment*
- `Core/SceneOverlay.swift` (`Codable`): `groups` (explicit `Set<NodeID>` **or** rule), `layers`, `layout`
  overrides, `collapse`, `linkVisibility`, `version`. Persist per-repo in `AppModel` like the legend
  (`"VerbinalOverlay:"+root`, JSON, pruned on load) + bump `sceneVersion` on mutation.
- "Create group from selection" (AppModel + UI button).
- Group containers in `BoardScene`: generalize the `promotedDirs` module-container slab (lines ~111–121) to
  any group's member footprint.
- MCP overlay tools: `create_group`, `update_group`, `delete_group`, `assign_layer`, `set_group_visibility`,
  `get_overlay`.

### Phases 3–6 (see plan §13)
3. Pluggable layout providers + onion template + Move-mode drag-rearrange.
4. LOD (collapse/expand + link aggregation/bundling) + picking spatial index.
5. Link visibility / declutter controls + UI.
6. Full MCP mutation surface + the "explain the architecture" workflow.

---

## Recommended next step
Either **Phase 1b** (small — finishes marquee, the last piece of the "select / area-select / drag" ask) or
go straight to **Phase 2** (groups — the bigger agent-facing win the user emphasized, and it doesn't need
the marquee UI: agents create groups via `create_group` with member ids/rules). Suggest **Phase 2 next**,
with Phase 1b folded in alongside Phase 3's Move-mode drag (they share the same input plumbing).
