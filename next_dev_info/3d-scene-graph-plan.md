# Repo‑as‑Scene‑Graph — structural model + interactive grouping, layering, LOD & link control

- **Status:** Proposed (plan only — no code yet). Awaiting decisions in [Part 11](#part-11--risks--decisions-to-make).
- **Date:** 2026‑06‑17
- **Branch context:** `feat/native-macos-viewer`
- **Scope:** the left‑panel 3D board (`native/Sources/VerbinalCode/Scene/`, `Render/`) + the MCP control surface (`MCP/`).
- **Author:** design pass with codebase grounding (two read‑only mapping passes over the scene model, layout engine, interaction, links, and persistence).

---

## 0. Goal (what the user asked for)

Turn the board from a *generated diagram* into an *interactive scene graph* so that users **and AI agents (via MCP)** can:

- See the **tree of all files + imported modules / source** that the 3D scene is built from.
- **Select** elements — including **mouse area/marquee selection** and **drag** to pull files / sections / modules (groups).
- **Group & rearrange** the repo to follow an **onion / layer‑based architecture** — *representing* the repo that way **without shuffling files/folders on disk**.
- **Optimize the representation for big repos** — a bird's‑eye → module/section → file → function **level‑of‑detail** hierarchy.
- Turn **links on/off** per file/group and **declutter** the wiring.
- Let agents **get exactly what they need to explain the code to users, show it in the 3D scene, group it, and rearrange it.**

---

## 1. The one idea everything hangs off

Today `BoardScene.build(...)` (`Scene/BoardScene.swift:20–219`) is a **pure function**: `repo + analysis → BuiltBoard`, recomputed on every `sceneVersion` bump, with all positions held in **local variables that are discarded after the build** (`positions`, `fileCenter`, `filePos`, `fileFaces` — lines 37–40). There is **no multi‑select, no marquee, no manual layout, no persisted arrangement**.

To get everything above, the board must become a **view of two layered models**:

1. **Structural model** — *immutable, derived from disk.* The tree + dependency graph: folders → files → functions, plus imported‑module nodes and import/call/external edges. (This is the "tree of files and imported modules" — today it's spread across five places; we surface it as **one queryable graph with stable IDs**.)
2. **Logical overlay** — *mutable, persisted per‑repo, never touches the filesystem.* Groups, onion layers, manual positions, collapse/LOD state, link visibility.

With that separation, **every requested capability is the same shape**:

| Requested capability | = |
|---|---|
| Onion / layer architecture | one **overlay layout template** |
| "Rearrange without shuffling files" | **position overrides** in the overlay |
| Marquee‑select + drag a group | **editing** the overlay |
| Links on/off + declutter | **visibility flags** in the overlay |
| Bird's‑eye → module → file → function | **LOD** over the same model |
| Agents explain / group / rearrange | **read the structural model, mutate the overlay** |

> **The seed already exists.** `legend.promotedDirs` → a thin module‑container slab (`BoardScene.swift:111–121`) is a primitive grouping: a directory rendered as one 3D object. This plan **generalizes that single mechanism** to arbitrary groups, layers, and LOD.

---

## 2. Current architecture — grounding (so this doc is self‑contained)

### 2.1 The scene model — `BuiltBoard` (`Scene/SceneTypes.swift:59–70`)

```
instancesByClass : [ShapeClass: [GPUInstance]]   // geometry, grouped per shape class
picks            : [PickEntry]                    // pickable elements (ray-cast AABBs)
fileRegions      : [Rect]                         // 2D file footprints on the surface
dirRegions       : [Rect]                         // 2D directory footprints
segments         : [LineSeg]                      // all links (arcs + beams + risers)
linksBySelectable: [String: [LineSeg]]            // id → its focus links
fileFaces        : [String: FileFace]             // file path → top quad (spray decals)
packageLabels    : [PackageLabel]                 // text decals under resistors
```

- **`PickEntry`** (`SceneTypes.swift:23–30`): `shape`, `local`, `count`, `mn`/`mx` (world AABB), `target: HoverTarget`.
- **`HoverTarget`** (`SceneTypes.swift:4–19`): `.function(FunctionSymbol)` / `.file(String)` / `.package(module,external,importers)` / `.channel(ExternalChannel)`. Its `hoverID` returns `f.id` / `"file:<p>"` / `"pkg:<m>"` / `"ch:<c>"`.
- **`LineSeg`** (`SceneTypes.swift:34–38`): `a`, `b` (world endpoints) + RGB `color`. Rendered as camera‑facing ribbons by `EdgePass`.

### 2.2 Layout — deterministic, **not** cached

- `TreemapLayout.compute(files:rect:)` (`Core/Treemap.swift:19–152`) builds a node tree (dirs+files), squarifies by LOC, returns `cells: [(FileEntry, Rect)]` + `regions: [(path, Rect, depth)]`. **Deterministic** (sort by weight desc, name asc) — there's a drift test.
- **Three strata** (`Core/Glossary.swift`): sky `y≈8–9` (channels), surface `y0–5` (files/functions + arcs), underground `y≈‑6…‑4.6` (package resistors + import risers). Board footprint **24×24**, centered (`±12`).
- File/function heights: `funcHeight = clamp(loc·0.02, 0.2, 5.0)`; `fileHeight = clamp(loc·0.01, 1.4, 8.0)`.
- **Module containers:** for `legend.promotedDirs` with `depth ≤ 2`, a thin slab (`h=0.1`) under the directory footprint (`BoardScene.swift:111–121`).
- **Positions are transient** — recomputed each build; nothing is persisted. Determinism guarantees stability *as long as there are no manual overrides.*

### 2.3 The dependency graph (already analyzed in `AppModel.analyze`, `App/AppModel.swift:219–263`)

- `ImportSpec { module, isExternal }` → `importsByFile` (`Analysis/CodeGraph.swift:71–170`).
- `CallEdge { fromID, toID }` → `callEdges` (`CodeGraph.swift:11–66`).
- `ExternalRef { functionID, channel, outbound }` over `ExternalChannel { userEvent, network, storage, console, timer }` → `externalRefs`.

### 2.4 Interaction & links

- **Picking:** `Renderer.pickIndex` (`Render/Renderer.swift:140–150`) is a **linear scan** of all AABBs + `rayAABB` slab test (`Render/Picking.swift`). `click(...)` writes the glow flag (`flags`@84 in `GPUInstance`) and returns the `HoverTarget`.
- **Selection state:** `AppModel.selectedPath` / `selectedFunction` / `selectedFocusID` (single only). Set in `ContentView.onPick` (`App/ContentView.swift:42–65`). **No multi‑select, no marquee.**
- **Mouse input** (`Render/BoardMTKView.swift`): `mouseDown` clears `didDrag`; `mouseDragged` orbits (or Option‑pans); `mouseUp` picks iff `!didDrag`. **Shift/Cmd are unhandled** → clean hook for marquee/multi‑select.
- **Links:** two `EdgePass` instances — ambient `edgePass` (`brightness 0.5`) + focused `selectionEdges` (`1.5`); on selection the ambient dims to `0.12` (`Shell/BoardViewport.swift:98–105`). `linksBySelectable[id]` drives the focus set. Budgets today: `maxFlowPairs=4000`, `maxSelectionArcEdges=40000`.

### 2.5 Persistence pattern to mirror (`App/AppModel.swift`)

- Sprays: `"VerbinalSprays:"+root` → JSON `[path: SprayTag]`, **pruned** against live file paths on load (lines 109–128).
- Legend: `"VerbinalLegend:"+root` → JSON `BoardLegend`; mutating bumps `sceneVersion` → full rebuild (lines 132–145).
- `BoardLegend { categories, promotedDirs, instanceOverrides }` (`Core/BoardLegend.swift:39–68`).

---

## 3. The structural model (`CodeGraph` — read‑only view model)

A thin aggregation over data already computed in `AppModel.analyze`, rebuilt with analysis. Surfaces "the graph" as **one queryable unit** with stable IDs.

- **Nodes** — `NodeID` (see [Part 10](#part-10--id-unification-foundational-do-first)) + kind + parent + payload:
  `folder`, `file`, `function`, `module` (package), `channel`.
- **Edges** — typed + weighted: `imports` (file→module), `calls` (function→function), `external` (function→channel).
- **Indices** — adjacency + ancestry, so "dependencies of X", "contents of folder Y", "callers of Z" are cheap.

This becomes the single thing **selection, grouping, layout, and MCP** all speak to.

---

## 4. The logical overlay (`SceneOverlay` — editable, persisted)

`Codable`, persisted per‑repo like the legend (`"VerbinalOverlay:"+root`, JSON, pruned on load).

| Field | Holds | Notes |
|---|---|---|
| `groups` | id, name, **members**, layer, style, `collapsed`, optional pinned position | members = **explicit `Set<NodeID>` _or_ a rule** |
| `layers` | ordered onion rings/bands (e.g. *domain → application → infrastructure*), named + colored | nodes/groups assigned to a layer |
| `layout` | `[NodeID: Transform]` manual overrides | drag writes here; absent ⇒ auto‑layout |
| `collapse` | which folders/groups are collapsed | drives LOD |
| `linkVisibility` | per‑kind / per‑group / global on‑off + declutter preset | see Part 6 |
| `version` | schema version | migration |

**Explicit vs rule‑based members — offer both:**
- *Explicit* (pin these N files): precise, but breaks on rename/add.
- *Rule‑based* ("everything under `src/domain/**`", "all `.event` functions", "files importing `react`"): **survives repo changes and is what an agent writes declaratively.** Re‑evaluated against `CodeGraph` each build.

---

## 5. Layout engine: from one treemap to pluggable, hierarchical layout

A layout **provider** protocol the overlay selects per container:

- **Treemap** — today's behavior; the default (un‑customized repo looks unchanged).
- **Layered / Onion** — assign nodes to `layers`; arrange layers as **concentric rings** (XZ) or **stacked platforms** (Y bands); each layer treemaps its own members. *This is "represent the repo as onion architecture" with zero disk changes.*
- **Grid / Force‑directed** — pull dependency‑coupled nodes together (surface what's tangled).
- **Manual** — honor `overlay.layout` overrides; everything else auto.

**Composition:** top level arranges **groups/layers**; each group recursively lays out its members (a group is a "sub‑board"). The module‑container slab (`BoardScene.swift:111–121`) becomes the generic **group container** surface — reused, not reinvented.

**Determinism preserved** where there are no overrides (keeps the Treemap drift‑test valid); overridden nodes opt out of auto‑layout. **Transitions animate** via the existing reveal / `appearDelay` machinery so re‑layout isn't jarring.

---

## 6. Selection: single → multi → marquee

- **State:** promote to `selection: Set<NodeID>` in `AppModel` (keep `selectedFunction`/`selectedPath` derived, for the editor wiring). The glow path already pokes many instances (`Renderer.writeFlag`), so multi‑highlight is nearly free.
- **Inputs (hook into `BoardMTKView`, which has no shift/cmd handling today):**
  - Click = replace (today). **Shift/Cmd‑click** = add/toggle.
  - **Marquee/area select:** modifier + drag draws a screen‑rect overlay (SwiftUI in `ContentView`); on mouseUp, project each `PickEntry` AABB to screen and test against the rect. *Decision:* all‑in‑rect vs visible‑only (start all‑in‑rect).
  - **Select by query** (the agent's marquee): `select(rule)` over `CodeGraph`.
- **Drives:** glow, **link focus** (union over `linksBySelectable`), the info panel, "frame camera on selection", and "create group from selection."

---

## 7. Grouping & rearranging (the interaction)

- **Create group from selection** → a `Group` in the overlay (name, layer, color); rendered as a container (slab/platform/ring) wrapping its members — generalizing `promotedDirs`.
- **Drag to rearrange:** with a selection active, a **move mode/modifier** (disambiguate from orbit — key UX decision) drags the selection → writes `overlay.layout` overrides → persists. *Disk untouched.*
- **Onion assignment:** a Legend‑style panel (and MCP) drops nodes/groups into layers, then "Apply onion layout."
- **Collapse/expand** a group/folder → LOD ([Part 8](#part-8--lod--big-repo-scalability)).
- **Standout capability:** *infer* onion layers from the import graph (a node's layer follows dependency direction) and **render inward‑pointing dependency violations as red links** — "explain the architecture *and its leaks*" in one view. Falls straight out of `CodeGraph` + layers; very agent‑friendly.

---

## 8. Link management & declutter

The edges + two‑pass renderer exist. Add a **visibility layer**:

- **Per‑kind** toggle (imports / calls / external) — global on/off.
- **Per‑node / per‑group** "links on/off" (the explicit ask).
- **Modes:** ambient‑all, focus‑only (selection), off, on‑for‑layer.
- **Aggregation at LOD (the big declutter win):** a **collapsed** group's internal links vanish; cross‑group links **bundle into one weighted group↔group edge**. Thousands of arcs → a handful of fat bundles.
- **Declutter presets:** weight threshold, hide‑by‑default + reveal‑on‑select (partly there), "only links touching the selection/active layer."

Renderer impact is modest: the ambient pass gets a visibility filter; a new "aggregated bundle" pass reuses `EdgePass`.

---

## 9. LOD & big‑repo scalability

The scaling primitive is **collapse/expand over the hierarchy** (folder/group/layer): collapsed ⇒ one slab + label + aggregated links; expanded ⇒ children. **Bird's‑eye → module → file → function** is this at four levels.

- **Auto‑LOD** by camera distance (pick a level) **and** explicit per‑subtree collapse.
- **Geometry budget:** only emit instances for *expanded* subtrees; a collapsed subtree = 1 instance. The existing caps become LOD‑aware (overview = aggregated, focus = expanded).
- **Picking at scale:** `Renderer.pickIndex` is a linear AABB scan — fine now, won't survive 100k. Add a **spatial index (uniform grid / BVH)** *when needed*; collapse keeps live counts low, so this is a later optimization, not a blocker.
- **Incremental rebuild** (rebuild only affected subtrees) is the heavy lift — **explicitly deferred**; full rebuild is fine until repos are huge, and visibility‑only overlay changes need no geometry rebuild.

---

## 10. ID unification (foundational — do first)

Define one canonical `NodeID`:

```
dir:<path>  ·  file:<path>  ·  fn:<id>  ·  pkg:<module>  ·  ch:<channel>  ·  group:<uuid>  ·  layer:<name>
```

Migrate `HoverTarget.hoverID`, `selectedFocusID`, and the `linksBySelectable` keys onto it (today `hoverID` emits `"file:<p>"` while `selectedFocusID`/`linksBySelectable` use the **raw path** — an inconsistency to resolve). Small change, but selection, grouping, links, and MCP all stand on it.

---

## 11. MCP surface (the agent API — the point of all this)

Two families: agents **read the model** and **mutate the overlay**.

**Read / query (scoped + paginated — never dump 100k nodes):**
`get_structure(scope, depth)` · `get_node(id)` · `find_nodes(rule)` · `get_dependencies(id, direction)` · `get_groups` / `get_layers` / `get_overlay` · `get_layout`.

**Mutate overlay:**
`create_group(members|rule, name, layer)` · `update_group` / `delete_group` · `assign_layer` · `apply_layout(template)` (onion/treemap/grid/force) · `move(id, position)` · `set_collapsed(id, bool)` · `set_link_visibility(scope, kind, on)` · `declutter(preset)`.

**Selection / view:** `select(ids|rule)` · `focus_layer(name)` · extend `camera_frame` to groups/layers · existing `capture_scene` / `show_info`.

**End‑to‑end "agent explains the architecture" loop:**
> `find_nodes` → `create_group` (per layer) → `apply_layout(onion)` → `set_link_visibility` (violations only) → `camera_frame` (whole board) → `capture_scene` → `show_info` (narration).

A coding agent turning a repo into an annotated 3D architecture diagram on demand — the real target capability.

---

## 12. Persistence schema

- `SceneOverlay` per‑repo (`"VerbinalOverlay:"+root`, JSON in `UserDefaults`), mirroring the legend.
- **Pruning on load:** explicit member sets pruned against current `NodeID`s (like sprays); rule‑based groups re‑evaluate; layout overrides pruned.
- **Versioned** (`version` field) for migration.
- **Decision (Part 13):** ~~`UserDefaults` vs in‑repo~~ **RESOLVED 2026‑07‑02: BOTH.** Project shard (app container) is the private cache; an in‑repo committable `.verbinal-code/overlay.json` (RepoOverlayStore) is opt‑in per repo (its existence = on), wins on load, dual‑written on save, byte‑deterministic, echo‑guarded against our own FSEvents. UI: Slabs‑panel footer toggle; MCP: `layout_storage`.

---

## 13. Phasing (each phase shippable, gated by the offscreen PNG harness + tests)

0. **ID unification + `CodeGraph` (read‑only) + MCP read tools.** Foundation; low risk; *immediately* useful to agents.
1. **Selection set** (multi + marquee) + generalized highlight / link‑focus.
2. **Logical groups** (explicit + rule‑based) + "group from selection" + group containers (reuse module‑container) + persistence. Generalize `promotedDirs`.
3. **Layout providers** + onion/layer template + drag‑rearrange + override persistence.
4. **LOD** (collapse/expand + link aggregation/bundling) + perf (picking index, LOD budgets).
5. **Link visibility / declutter** controls + UI.
6. **Full MCP mutation surface** + the "explain" workflow.

**Smallest valuable slice:** Phases 0–2 (queryable graph + multi/marquee select + persistent groups generalizing `promotedDirs`). Onion layout + drag + LOD (3–4) are the next, bigger increment.

---

## 14. Risks & decisions to make

- **Drag vs orbit disambiguation** — the central UX choice (a "Move" mode toggle like the existing "Edit" button? a modifier? click‑select‑then‑drag‑handle?).
- **Overlay storage** — RESOLVED: project shard + opt‑in committable `.verbinal-code/overlay.json` (see Part 13 decision).
- **Group membership** — explicit *and* rule‑based proposed; confirm rule‑based is wanted (it's what makes agent‑authored views durable).
- **Marquee semantics** — all‑in‑rect vs visible‑only.
- **Onion layers** — manual/agent‑assigned only, or also **auto‑infer from imports + flag violations**? (Standout feature, more work.)
- **Incremental rebuild** — confirm deferred (full rebuild until repos are huge).
- **v1 scope** — confirm Phases 0–2 as the first shippable increment.

---

## 15. Touch‑points cheat‑sheet (where each phase plugs in)

| Concern | File(s) |
|---|---|
| Structural model / IDs | new `Scene/CodeGraph.swift`; `Scene/SceneTypes.swift` (`HoverTarget.hoverID`) |
| Overlay state + persistence | `App/AppModel.swift` (mirror `loadSprays`/`legendChanged`); new `Core/SceneOverlay.swift` |
| Layout providers | `Core/Treemap.swift`, new `Scene/Layout/*`; `Scene/BoardScene.swift` (consume providers) |
| Selection (multi/marquee) | `Render/BoardMTKView.swift` (mouse + modifiers), `App/ContentView.swift` (onPick + rect overlay), `Render/Renderer.swift` (rect→AABB test, multi‑glow) |
| Group containers | `Scene/BoardScene.swift:111–121` (generalize module container) |
| Links / declutter | `Render/EdgePass.swift`, `Shell/BoardViewport.swift:98–105` |
| LOD / picking index | `Render/Renderer.swift` (`pickIndex`), `Scene/BoardScene.swift` (emit budgets) |
| MCP tools | `MCP/VerbinalTools.swift`, `MCP/AppActions.swift` |

---

## Decisions taken (autonomous run, 2026-06-17)

The §14 questions were resolved with the documented defaults to unblock implementation: **UserDefaults**
overlay storage · a **"Move" mode toggle** for drag-vs-orbit · **both** explicit + rule-based group
membership · **all-in-rect** marquee · manual onion layers (**auto-infer deferred**) · **no** incremental
rebuild. See `scene-graph-progress.md` for the full table + rationale.

## Implementation status

Implementation is underway on branch `feat/scene-graph`. Shipped & tested (**100 tests**, Swift-6 clean;
**46 MCP tools**): **0** (read-only `CodeGraph` + structure tools), **1a** (multi-selection + multi-glow +
shift-click), **2** (`SceneOverlay` + logical groups, explicit + rule-based), **2b** (groups render as
tinted footprint outlines + Group button), **3a** (rearrange groups via per-group offset + `move_group` —
no file moves), **3b** (onion auto-layout — `apply_onion_layout` arranges groups as concentric layers).
**The read→find→select→group→show-in-3D→rearrange(onion) arc is complete.** Remaining = refinement
(Move-mode drag UI + marquee, groups panel + Codable hardening, LOD, link declutter, MCP round-out) —
tracked in **`scene-graph-progress.md`**.
