# Isolated Octagonal Bases — splitting a repo into an archipelago of linked octagon islands

- **Status:** Phases **A + B + C + D + E (E1–E4) + a polished GUI + user file-skip — COMPLETE** on `feat/scene-graph` (2026-06-25; 376 tests green, build clean). The full ask is shipped, validated on the real glaciarius graph, and surfaced through a dedicated **Bases inspector panel** + a **"Skip directories"** control. See [Implementation status](#implementation-status). Decisions taken with the §13 defaults. No blocking follow-ups remain.
- **Date:** 2026-06-24
- **Branch context:** `feat/scene-graph`
- **Scope:** the 3D board (`native/Sources/VerbinalCode/Scene/`, `Render/`, `Core/`) + the analysis layer (`Analysis/`, `Core/StructureGraph.swift`) + the MCP control surface (`MCP/`).
- **Grounding:** four read-only mapping passes (geometry, analysis graph, MCP surface, the target React/TS repo) + a **live MCP inspection of the running app** (PID 17003, glaciarius-client open). Companion: [`glaciarius-client-base-map.md`](glaciarius-client-base-map.md).

---

## 0. What the user asked for

> "Polish the code analysis we map to the 3D shapes of CodeWorld. Make the **octagon the default foundational base**. Find a way to **split code into isolated bases — octagons connected with links**. Focus on the React/TypeScript project (glaciarius-client) currently open."

Three concrete asks, in order of how much new design each needs:

1. **Octagon = the default foundational base** — every base plate is an octagon unless overridden. *(mostly a default flip + a mesh upgrade — the machinery exists.)*
2. **Split code into isolated bases** — partition the repo into cohesive clusters ("bases"), each rendered as its **own** octagon island, spatially **separated** (not stacked over one shared board). *(the core new work: clustering + an "archipelago" layout.)*
3. **Connected with links** — draw **bundled** inter-base dependency links between the islands. *(generalize the existing edge/arc machinery to base-level bundles.)*

---

## 1. The reframe (the one idea)

Today the board is **one squarified treemap** (24×24, flat at Y=0): every file is a rectangle on a single shared surface, with module "plates" that — in plates/galaxy mode — only **elevate** slabs over the **same XZ territory** (`BoardScene` plate pass; the live capture shows one big central plate holding *all* of `src/`). There is one ground, one mass.

The reframe: the board becomes an **archipelago of isolated octagonal bases**.

> A **base** is a partition cell of the repo's nodes — a cohesive cluster of files/functions. Each base is an **octagon island**: its own foundation plate, in its own XZ region with a gap around it, holding its members disc-packed on top. Bases are joined only by **bundled inter-base links** (the few dependencies that actually cross cluster boundaries). The repo's coupling becomes *literally* the wiring between islands; a God-module becomes the *sun* every island orbits.

This is not greenfield. It is the **promotion and generalization** of three things that already exist (§2) into one first-class concept.

---

## 2. What already exists (build, don't rebuild)

The live inspection + code mapping confirm the foundation is largely present:

| Capability | Already there | Where |
|---|---|---|
| **`PlateShape.octagon`** (an 8-sided plate) | ✅ enum `rect/circle/octagon`, per-module override dict, MCP `set_plate_shape` | `Core/FunctionGlyph.swift:60-67`; `Scene/SceneTypes.swift:101-102`; `App/AppModel.swift:305-319`; `MCP/VerbinalTools.swift:143` |
| **Octagon mesh** | ✅ rendered as `cylinder(segments: 8)` | `Render/MetalContext.swift:157` |
| **Per-module plates** (one slab per module) | ✅ plates/galaxy modes, `plateBounds`/`plateCenters`/`plateGlows`, rotation, elevation | `Scene/BoardScene.swift:678-754`; `Core/BoardLayout.swift:62-101` |
| **Round-plate disc packing** (files fill a disc) | ✅ `discPack` (sunflower phyllotaxis) | `Scene/BoardScene.swift:429-447`, `697-703` |
| **Groups = explicit ∪ rule-based members** | ✅ `BoardGroup` + `GroupRule(under/kind/query/imports)`, persisted, never touches disk | `Core/SceneOverlay.swift:74-117` |
| **Group rendering + offset rearrange + onion layout** | ✅ tinted outline, `move_group`, `apply_onion_layout` | scene-graph Phases 2b/3a/3b (`next_dev_info/scene-graph-progress.md`) |
| **Typed weighted dependency graph** | ✅ `CodeGraph` (dir/file/fn/module/channel; contains/imports/calls/external; weighted, directed) | `Core/StructureGraph.swift:17-151` |
| **Tarjan SCC** (reusable clustering primitive) | ✅ `stronglyConnectedComponents(nodes:adjacency:)` | `Analysis/CycleDetection.swift:14-54` |
| **MCP surface** (85 read-mostly tools, live) | ✅ `get_structure`/`find_nodes`/`list_groups`/`create_group`/`apply_onion_layout`/`set_plate_shape`/`capture_scene` | `MCP/VerbinalTools.swift`, `MCP/AppActions.swift` |

**The gap is exactly three things:** (a) octagon isn't the *default*; (b) there is no *clustering* into bases beyond top-level directory, and no *spatial isolation* — plates float over the shared treemap, they don't become separate islands; (c) links are per-element, not *bundled* at base level.

A `BoardGroup` is already 90% of a "base." This plan turns **group → base** as the rendered unit and adds the clustering + island layout + link bundling around it.

---

## 3. The crux: what defines a base? (clustering)

The hard call. "**Isolated** bases" implies *decoupled* clusters — but real import graphs are densely connected, and glaciarius has a **God-module** (`src/store/`, **301 incoming imports**, imported by 128/289 components — see companion doc). Two failure modes to avoid:

- **Top-level-directory clustering is too coarse here.** The live paradigm pass already collapses everything to `src` = one "onion" module (`list_paradigms` returned only `scripts/src/tests/·root`). One island = no split.
- **Connected-components of the import graph collapses to one blob** — because *everything* imports `store/`, the whole repo is one connected component.

The genuinely decoupled islands live **deeper**: the five `src/components/roles/{guardian,coach,skater,supporter,admin}` subtrees have **zero cross-imports between each other** (verified). They are directories *and* graph-islands at once. So:

### Recommended strategy — three tiers, default needs no new graph algorithm

**Tier 1 (default): adaptive-depth directory clustering + hub extraction.** Deterministic, intuitive, surfaces the role islands for free.

```
clusterBases(graph, repo):
    bases = []
    # 1. Hub extraction — pull out God-modules so they don't dominate every cluster.
    for dir in candidateDirs:
        if interBaseFanIn(dir) > hubPercentile (e.g. ≥ P90 of inbound import refs):
            mark dir as a HUB base (rendered central; excluded from the "decouple" objective)
    # 2. Adaptive descent — split a directory into child bases when it is
    #    BIG (LOC share > τ_big, e.g. 15%, OR fileCount > τ_files) AND its children
    #    are mutually LOW-COUPLED (cross-child import ratio < τ_couple). Else it is one base.
    walk dir tree from root, depth-first, applying the rule; merge tiny siblings up.
    # 3. Legibility cap — clamp to [minBases, maxBases] (e.g. 6..14); merge smallest first.
    return sortedDeterministically(bases)   # sort by id/path so output is stable
```

For glaciarius this yields ≈ the natural decomposition: root→`src` (split)→`components` (split)→`roles/*` become 5 bases; `store/` extracted as the central **hub** base; `components/{assessments,skills,sessions}` → a training-content base; `auth/onboarding/account` → a funnel base; `common`+`roles/shared` → a shared-UI base; small dirs (`hooks/utils/types/services/pages`) merged or kept as thin bases. See companion doc for the full table.

**Tier 2 (authored): rule-based groups ARE bases.** `BoardGroup(rule: .under("src/components/roles/guardian"))` is a base, declaratively. Already built (`SceneOverlay.swift`) and agent-writable via MCP `create_group`. This is how an agent (or the user) pins a precise decomposition, and how we'll demo glaciarius *today* without shipping the clustering algorithm.

**Tier 3 (deferred, principled): hub-removal + community detection.** Remove hub nodes, run Louvain/label-propagation (or connected-components) on the remainder for repos where cohesion ≠ directory structure. New algorithm + stability tuning → not this pass. Tarjan SCC (`CycleDetection.swift:14-54`) is the reusable backbone when we get here.

> **Why this ordering:** Tier 1 is deterministic and needs *zero* new graph theory yet still surfaces glaciarius's decoupled role islands, *because here the islands are directories.* Tier 3 is the correct generalization for repos where they aren't — but it's an upgrade, not a prerequisite.

### Inter-base edges (derivation)
Once nodes are partitioned, cross-base links come from the existing edge sets (no new analysis):
- **calls:** `callEdges`, lift each endpoint `fn → file` via `SymbolID.file(of:)`, keep edges whose endpoints land in **different** bases, accumulate weight per `(baseA → baseB)`.
- **imports:** for each `file → module`, find the base that *owns* that module's defining file(s); cross-base import edges aggregate by `(baseA → baseB)` with weight = ref count.
- **external:** `fn → channel` aggregated per base (boundary signal; not inter-base).
- **Bundle:** one fat link per ordered base pair (weight → thickness), direction preserved. Determinism: sort edges by `(fromBase, toBase, kind)` before materializing.

---

## 4. Octagon as the default foundational base

Smallest, most-visible change. Three edits + a mesh upgrade:

1. **Flip the default** `PlateShape = .octagon` at the three default sites: `App/AppModel.swift:306` (`plateShape = .rect`), `Scene/SceneTypes.swift:101` (`BoardBuildRequest.plateShape`), `Scene/BoardScene.swift:34` (`build` param default). The persisted key `"VerbinalPlateShape"` already round-trips the enum (`App/Persisted.swift:68`); existing user overrides win.
2. **True octagon mesh (polish).** Today `.octagon` reuses `cylinder(segments: 8)` (`MetalContext.swift:157`) — visually an 8-gon prism, fine as an MVP. Upgrade to a dedicated `ShapeMesh.octagon()` (8 vertices/ring, flat top+bottom caps, 8 side quads, unit footprint `x,z∈[-0.5,0.5]`, `y∈[0,1]`) so the **top face is a clean octagon** for decals/labels and corners are crisp. Register at `MetalContext.swift:157`. The footprint policy is already declared (`ShapeClass.octagon → .fullRect`, `FunctionGlyph.swift:46`).
3. **Default applies per base** — in archipelago mode every base plate is an octagon; per-base override via the existing `plateShapes[module]` / `set_plate_shape` path.

Existing octagon tests already lock plate footprint/rotation/glow behavior (`RenderSnapshotTests` 546/579, `RenderValueTests` 350/375, `PlateControlTests` 43) — so flipping the default is low-risk; update their expected defaults where they assume `.rect`.

---

## 5. The archipelago layout (the isolation)

Today plates inherit XZ from the global treemap and only differ in Y (`computePlateDatum` derives center from file cells; elevation lifts them). To make **isolated islands**, give each base an **explicit island origin** with a gap, then lay its members out *locally*.

1. **Per-base local treemap.** Generalize `TreemapLayout.compute(files:rect:)` (`Core/Treemap.swift:36-67`) to run **once per base** over that base's files, into a base-local rect. Determinism is preserved per base (same sort: LOC desc, name asc) — extend `LayoutDeterminismTests` to per-cluster.
2. **Island placement.** Position base centroids on the XZ plane with a **deterministic** packer: base radius ∝ `√(Σ member LOC)`; a relaxation with `F_repel` (no overlap, ∝ size), `F_spring` (inter-base link weight pulls coupled bases closer), `F_center` (hub bases pulled to the middle). **Seed from a repo content hash** → stable layout across runs (mirrors the §6 "Volatility Galaxy" recipe in `arc-dec/repo-to-3d-shape-grammar.md`). Simpler fallback: a phyllotaxis/grid of island slots sorted by size — deterministic by construction.
3. **Octagon slab per island.** Reuse `emitPlateSlabs` + `discPack` (`BoardScene.swift:716-754`, `429-447`): each base's files disc-pack into its octagon; the slab sizes to that disc. The base origin offsets `plateBounds[base]` so the island is a real separated territory (and `PlateFootprint`/`PlateRide` membership, `Scene/PlateTransformer.swift`, keeps drag/rotate rubber-banding correct — now trivially non-overlapping).
4. **No shared ground.** In archipelago mode the single 24×24 board is not emitted; the "world" is the set of islands over the void (the existing `PlateGlow` pools already anchor floating plates).

This is a **new layout mode** ("Bases" / "Archipelago"), selected like `galaxyMode`/`platesEnabled` (`AppModel.swift:294`, `761-799`) — *additive*; treemap/galaxy/plates remain. See [§13](#13-open-decisions) for "make it the launch default?".

---

## 6. Inter-base links (connected with links)

- **Bundle** cross-base edges (§3) into one camera-facing ribbon per base pair, thickness ∝ Σweight, colored by `LinkKind` (`imports`/`calls`/`external` — `SceneTypes.swift:53`, `segmentsByKind` already exists for per-kind declutter).
- **Route** between **octagon perimeter anchors** — the edge midpoint of each island facing its partner — arcing over the gap. Generalize `emitCallFlow`/`floorRoutedArc` (`BoardScene.swift:849-932`), which already drops cross-plate flows to a floor lane; here they hop island-to-island.
- **God-module = the sun.** Because every base links *into* the hub base (store), the inbound bundle fan makes the hub read as the center literally. No special case — it falls out of placement (`F_center`) + bundling.
- **Within-base links** stay local to the island (and vanish at overview LOD, §7).
- **Diagnostic overlay (optional, later).** Order bases into layers (by dependency direction or onion ring) and color inter-base bundles **inward/lateral/outward**; an outward bundle = a layering violation, drawn red (the §6.2 rule in `repo-to-3d-shape-grammar.md`). High-value "explain the architecture *and its leaks*" — deferred to the diagnostics phase.

---

## 7. LOD (now that "base" is a unit)

The base is the natural collapse unit, which makes the existing Phase-4 LOD concrete:
- **Overview:** each base = one octagon + label + aggregated inter-base bundles (members not emitted).
- **Focus/zoom:** expand a base → its disc-packed files/functions appear; its local links light up.
- **Budget:** only expanded bases emit per-file geometry; collapsed = 1 slab. Picking stays cheap (few live islands); a spatial index is only needed if many bases expand at once.

Auto-LOD by camera distance + explicit per-base collapse (reuse the group `collapsed` flag, `SceneOverlay.swift`).

---

## 8. MCP surface (the agent API)

Most authoring already exists; add the base/clustering verbs. Naming mirrors the current catalog.

**New (read):** `list_bases` (id/name/members/LOC/shape/center), `get_base(id)` (members + inter-base edges), `get_base_links(id?)` (bundles).
**New (mutate):** `cluster_into_bases(strategy: auto|directory|rule, depth?, maxBases?)` (Tier-1 auto), `apply_archipelago_layout(spacing?, seed?)`, `set_base_shape(base?, shape)` (alias over `set_plate_shape`).
**Reuse as-is:** `create_group`(rule)→base, `move_group`, `apply_onion_layout`, `set_link_visibility`, `set_tier_visibility`, `select_group`, `capture_scene`.

**End-to-end "agent builds the archipelago" loop** (works *today* for glaciarius via Tier-2 rules — see companion doc):
> `find_nodes`(per role dir) → `create_group`(rule, per base) → `set_plate_shape octagon` → `apply_archipelago_layout` → `set_link_visibility`(bundles) → `camera_frame` → `capture_scene`.

---

## 9. Determinism & tests (hard constraints)

Analysis output is **byte-stable run-to-run** (sorted keys/edges — `Analyzer.swift`, `CodeGraph.swift:218-226`); clustering must preserve this: **sort nodes/bases/edges before iterating**, break ties by `allCases`/id order (never Set iteration order — `CycleDetection` iterates a Set, so sort its output). Locks to honor/extend:
- `LayoutDeterminismTests` — treemap purity → extend to **per-base** treemap determinism.
- `RenderSnapshotTests.testPlateDragFootprintMatchesBuild` (`margin=3` SSOT in `PlateTransformer.swift:10`) — island offsets must flow through `PlateFootprint`.
- Existing octagon tests (snapshot/value/control) — update expected default from `.rect`→`.octagon`.
- **New:** `BaseClusteringTests` (same repo → same partition; hub extraction; cap), an offscreen **archipelago render** test (`/tmp/verbinal-bases.png`, mirror `testOnionLayoutRendersOffscreen`), and inter-base bundle determinism.

---

## 10. Phasing (each phase shippable, gated by the offscreen PNG harness + tests)

- **Phase A — Octagon default** *(small, immediately visible).* Flip default `.rect→.octagon` (§4.1) + true octagon mesh (§4.2) + update octagon-default tests. No layout change.
- **Phase B — Base model + Tier-1 clustering** *(core).* `Base` type + `clusterBases` (adaptive-depth dir + hub extraction, §3) over `CodeGraph`; deterministic; materialize bases + inter-base edges. Reuse group infra. `list_bases`, `cluster_into_bases`.
- **Phase C — Archipelago layout** *(the isolation).* Per-base local treemap + deterministic island placement + octagon slab per island (§5). New "Bases" mode. `apply_archipelago_layout`.
- **Phase D — Inter-base bundled links** *(connected).* Bundle + perimeter-anchor routing + God-module hub read (§6). Per-kind colors/declutter.
- **Phase E — LOD + MCP round-out + diagnostics.** Collapse/expand bases (§7), full MCP verbs (§8), optional layering-violation coloring (§6).

**Smallest valuable slice:** **A + B + C** = octagon default, repo split into deterministic bases, each an isolated octagon island. D adds the wiring; E adds polish. (For a glaciarius *demo before any code ships*, Tier-2 rule-groups + existing `apply_onion_layout` already approximate the picture — companion doc.)

## Implementation status

**A + B + C shipped** on `feat/scene-graph` (2026-06-24). 366 native tests green, build clean, committed per phase:

- **Phase A — `feat(scene): octagon is the default foundational base`** (`74126f6`). Default `PlateShape` flipped `.rect → .octagon` at all three sites (`AppModel.plateShape` — the app-facing default; `BoardBuildRequest`; the build shim). New dedicated `ShapeMesh.octagon()` (flat-edge-forward regular 8-gon prism; `addRing`/`addCap` gained a non-breaking `startAngle`) replacing `cylinder(segments: 8)`. `testOctagonIsDefaultFoundationalBase`.
- **Phase B — `feat(analysis): Tier-1 base clustering`** (`0a3e4e1`). New `Analysis/BaseClustering.swift` (`Base`/`BaseLink`/`BasePartition`): adaptive-depth directory descent (split only when child dirs are *measurably decoupled* via the call graph) + hub extraction (a high-inbound dir is never split and is excluded from siblings' decoupling test). `AppModel.basePartition` (memoized). MCP `list_bases` + `cluster_into_bases`. `BaseClusteringTests` (hub-stays-whole, roles-split, links, determinism, empty).
- **Phase C — `feat(scene): archipelago layout`** (`579bf0c`). `BoardBuildRequest.baseOf` (file→plate-key) threaded as a `plateKeyOf` closure into `computePlateDatum`/`emitPlateSlabs` (default-empty ⇒ existing behavior byte-identical). `BoardLayout.baseFileOffsets` (base-keyed island separation; a shrunk-square per island so the octagon disc never overflows into a neighbour). `AppModel.basesMode` (persisted) + the "Isolated bases (octagon islands)" GUI toggle + MCP `set_bases` + `describe_app` Bases tour. `ArchipelagoLayoutTests` + a GPU offscreen hero shot `testArchipelagoRendersOffscreen` (`/tmp/verbinal-bases.png`, **5 islands + 1 hub** from a glaciarius-shaped synthetic repo — `63d9c06`).
- **Phase D — `feat(scene): bundled inter-base link ribbons`** (`3684c7d`). New `LinkKind.base` + `BoardBuildRequest.baseLinks`; `emitBaseLinks` draws one quadratic-bezier ribbon-bundle per `BaseLink` — anchored at each octagon's perimeter facing its partner, arced over the gap, thickness = a fan of parallel arcs growing with weight, warm-amber vs the cool file arcs. The hub island becomes the centre by fan-in alone (the "sun"). Tagged as the `.base` slice of `segmentsByKind` (new `afterCalls` marker) ⇒ independently decluttered via `set_link_visibility base on|off`. `testInterBaseLinksBundleAsBaseSegments` + the offscreen hero shot now renders the ribbons.

**Validation:** offscreen Metal render (no GUI) — `/tmp/verbinal-bases.png` — confirms isolated octagon islands spread across the plane with **amber inter-base ribbons converging on the hub island**. The running app (PID 17003) is the *prior Xcode build*; to see it live, rebuild via Xcode + relaunch, then toggle **Isolated bases** (or MCP `cluster_into_bases` → `set_bases on`).

- **Phase E1 — `feat(analysis): enrich clustering with internal import edges`** (`e563e5a`). Clustering coupling + hub detection now also use INTERNAL relative imports (`resolveRelativeImport`: resolves `./`/`../`, extension inference, index barrels → target file), not just the call graph — so a God-module depended on by imports (glaciarius `store`) is detected as a hub, and import-cohesive subtrees register for the split. Tested: hub + role split from imports ALONE.
- **Phase E2 — `feat(scene): layering-violation coloring of inter-base links`** (`4ad2bd1`). Each ribbon is colored by the layering diagnostic: a base's net outward flow ranks it core↔edge; inward/toward-core = cool teal (healthy), inner→outer = **red** (a layering violation), lateral = faint amber. Also fixed a latent `.calls`/`.base` slice boundary bug (`>` → `>=`) that mislabeled base links on repos with no call edges.
- **Phase E3 — `feat(scene): LOD, collapse a base to its bare octagon slab`** (`59abaf2`). `BoardBuildRequest.collapsedBases` — a collapsed base hides its member glyphs (the surface emit skips them; `computePlateDatum` still sizes the slab) while keeping its octagon + links. `AppModel.collapsedBases` + MCP `set_base_collapsed` / `collapse_all_bases` (bird's-eye overview).

- **Phase E4 — `feat(analysis): tune clustering on the real glaciarius graph`** (`93566f5`). A headless env-gated harness (`RealRepoClusteringTests`, runs the app's own FunctionExtractor/ImportExtractor/CallGraph extraction) exposed three real-repo failures the synthetic graphs couldn't: (1) the name-matched **call graph is dense noise** (386k edges) that swamped the 3,555 clean import edges → **prefer imports** for structure, calls only as fallback; (2) the median-multiple **hub test failed** (a busy intermediary diluted the median) → a **sink-ratio** criterion (inbound ≫ outbound) — `store` now detected (in=379/out=45); (3) the **remove-smallest cap collapsed `src`** by stripping its children back into it → a **split-biggest-until-N** partition (descend by default; hub extraction keeps God-modules whole; auto-scaled `maxBases`). Result: glaciarius went from *1 giant src blob + no hub* → **23 bases, store=HUB, src split into its layers** (components/store/pages/hooks/services/i18n) with real links converging on the store (`components→store w=258`). Deterministic on real input.

- **GUI — `feat(ui): polished Bases panel`** (`cca84b7`). A dedicated **"Bases" tab** in the right inspector (`Shell/BasesPanel.swift` + `RightTab.bases`): the isolated-bases switch + a live "N islands · H hub · L links" stat line + Collapse-all/Expand-all; one row per base with a **sun glyph + orange HUB badge** for God-modules (hexagon otherwise), name + "N files · M loc", and a per-row collapse chevron (E3 LOD); tap a row to focus its island (it pops, the camera frames it, its files glow); a footer **legend** for the E2 link colours. Verified by an offscreen `cacheDisplay` snapshot of the SwiftUI panel (`BasesPanelSnapshotTests` → `/tmp/verbinal-bases-panel.png`).

- **Skip directories — `feat(ui): skip directories`** (`0969935`). A user-chosen, per-repo exclusion (`overlay.excludedDirs`): a skipped dir is dropped from the board, the code graph, and the bases clustering — so non-code dirs (docs / generated / vendored / agent transcripts) don't become islands — while the raw Files tree is unaffected. `AppModel.analysisRepo` (exclude-only, real LOC) feeds `codeGraph`; `displayRepo` layers `noiseDisplay` on top. UI: **Settings → "Skip directories…"** (every top-level dir + any already-skipped deeper dir, with file counts, checkable) + a right-click **"Skip this directory"** on each Bases-panel row. MCP: `set_dir_excluded` / `list_skipped`. Validated on glaciarius: skipping the 14 non-code dirs takes it from **23 cluttered bases → 10 clean code-only islands**.

**Validation:** `RealRepoClusteringTests` clusters the real 855-file glaciarius repo headlessly (skips without `VERBINAL_REAL_REPO`) — 23 islands, one hub, deterministic; with the non-code dirs skipped → **10 clean code islands** (components, store=HUB, pages, hooks, services, utils, i18n). The full **A→E + GUI + file-skip** arc is shipped on `feat/scene-graph` (19 commits, 376 tests). The role islands (guardian/coach/…) live inside the `components` base and surface on LOD-expand (E3).

**No blocking follow-ups remain.** Nice-to-haves only: rendering the live archipelago in the running app (needs an Xcode rebuild + relaunch — the running PID is the prior binary).

---

## 11. Seams cheat-sheet (where each phase plugs in)

| Concern | File(s):line |
|---|---|
| Octagon default | `App/AppModel.swift:306`, `Scene/SceneTypes.swift:101`, `Scene/BoardScene.swift:34` |
| Octagon mesh | `Render/MetalContext.swift:157`, `Render/Geometry/Shapes.swift` (new `octagon()`), `Core/FunctionGlyph.swift:46` (footprint policy) |
| Clustering | new `Analysis/BaseClustering.swift` over `Core/StructureGraph.swift:17-151`; hub via inbound `imports`; reuse `Analysis/CycleDetection.swift:14-54`; module split via `ParadigmClassifier.module(of:)` (`:27-29`) |
| Per-base layout | `Core/Treemap.swift:36-67` (per-base), new `Core/BoardLayout.swift` island placer (mirror `galaxyPlacement` `:62-101`) |
| Octagon islands | `Scene/BoardScene.swift:678-754` (`computePlateDatum`/`emitPlateSlabs`), `:429-447` (`discPack`), `Scene/PlateTransformer.swift` (footprint membership) |
| Inter-base links | `Scene/BoardScene.swift:849-932` (`emitCallFlow`/`floorRoutedArc`), `Scene/SceneTypes.swift:53-57` (`LinkKind`/`segmentsByKind`), `Render/EdgePass.swift` |
| New layout mode | `App/AppModel.swift:294-295,761-799` (mode toggle, mirror `galaxyMode`), `App/ContentView.swift:387` |
| MCP | `MCP/VerbinalTools.swift`, `MCP/AppActions.swift` |
| Determinism/tests | `Tests/.../LayoutDeterminismTests.swift`, `RenderSnapshotTests.swift`, new `BaseClusteringTests.swift` |

---

## 12. Risks

- **Clustering quality varies by repo.** Tier-1 (directory) is intuitive but coupling-blind; mitigated by hub extraction + authored Tier-2 + deferred Tier-3. Always show real inter-base links so the decomposition is *honest*, not asserted.
- **Island placement stability.** Force relaxation can drift; seed from repo hash + warm-start from prior positions (incremental) so a small code change moves few islands.
- **Legibility at scale.** 855 board files → cap base count (6–14) and lean on LOD; never silently truncate (log dropped/merged bases).
- **Mode proliferation.** treemap/galaxy/plates/onion/bases is a lot. Consider folding plates/galaxy *into* "bases" as sub-options rather than a fifth peer (decision §13).

---

## 13. Open decisions

| # | Decision | Recommendation |
|---|---|---|
| 1 | **Default vs alternative mode** — is "isolated octagonal bases" a *new* layout mode, or the new *primary/launch* view? | New mode now; **offer to make it the launch default** once Phase C lands. (User said "default foundational base" → they likely want it primary.) |
| 2 | **Base definition for glaciarius** — feature/role islands vs layered (top-level dirs)? | **Role/feature islands by default** (Tier-1 adaptive-depth surfaces them + they're truly decoupled); offer "layered onion" as an alternative template (reuse `apply_onion_layout`). |
| 3 | **Octagon mesh** — keep `cylinder(8)` or build a true octagon? | True octagon for crisp caps/labels (§4.2); `cylinder(8)` acceptable for Phase A if time-boxed. |
| 4 | **Hub handling** — store/ as its own central base, or excluded entirely? | **Central hub base** (the "sun") — keeps it visible + makes the orbit read literally. |
| 5 | **Consolidate modes** — fold plates/galaxy into "bases"? | Lean yes (one spatial model, sub-options) — but defer; ship "bases" as additive first. |
| 6 | **Scope of this iteration** — A+B+C, or include D? | A+B+C as the first shippable increment; D (links) immediately after. |

> Working defaults are chosen so implementation can proceed without blocking; flag any you want changed.
