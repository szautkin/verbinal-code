# 02 · The Metal Renderer (built from scratch)

> This is the only from-scratch column in [`01`](01-architecture.md). It implements the CAD grammar from [`../arc-dec/visual-spec-react-express/09-connectors-and-rendering.md`](../arc-dec/visual-spec-react-express/09-connectors-and-rendering.md) on Metal instead of three.js/TSL. Scoped honestly: the Drydock board is the **easy 80%** (instanced boxes over a frozen layout); the GPU force-graph is the **deferred 20%** (see §10).

---

## 1. What the renderer must do (v1)

Render, at 60 fps on a 10k-file repo:

- ~10 **glyph classes** as instanced meshes (v1 is mostly prisms + region outlines + ghosts + selection shells + traces + labels).
- **Hover/select picking** at 10k instances with no CPU raycast.
- A **drafted-CAD look**: matte PBR, hard edge lines, gridded baseplate, orthographic by default.
- **Confidence styling** everywhere: solid = proven, dashed = heuristic, energized = runtime-observed.
- **Section / X-ray** of the underground stratum via clipping planes (first used by import traces, [N7](03-roadmap-solo.md)).
- **Draft/fog** render state (wireframe) for un-reviewed geometry — the doc-06 fog of war, later.

## 2. The render graph (passes)

Per frame, into `MTKView`'s drawable:

```
1. Main pass        → color + depth + view-space NORMAL  (G-buffer-lite, MRT)
                      instanced opaque glyphs; clip planes applied here
2. Picking pass     → R32Uint instance-id texture        (only when pointer moved / on demand)
3. Post pass        → Sobel edge-detect over depth+normal  → dark line overlay
                      (optional) SSAO over depth+normal
                      composite → drawable
4. Overlay (SwiftUI) → ScreenCards + top-N labels at projected coords (not in Metal)
```

Triple-buffered: a `DispatchSemaphore(value: 3)` and a ring of 3 uniform/instance buffers so the CPU can write frame N+1 while the GPU draws frame N. Standard Metal; keeps scrub-step buffer patches off the GPU's back.

## 3. Instancing model

One `MTLRenderPipelineState` per glyph class; one instanced draw call each. Per-instance data is a tight struct in an `MTLBuffer`:

```metal
struct Instance {
    float4x4 model;     // position/scale (height = LOC) — or pack as translate+scale+rot
    float4   color;     // semantic hue (Okabe-Ito / APWA / Blueprint)
    uint     id;        // pick id  (file/region/function key)
    uint     flags;     // bit0 selected, bit1 ghost, bit2 draft/wireframe,
                        // bit3 glow(add/mod/del 2 bits), bit5 deprecated, …
    float    fade;      // ghost/fog opacity, fog staleness tint
};
```

Vertex shader indexes it with `[[instance_id]]`. Glyph classes for v1: `prism` (files), `regionOutline` (silkscreen fat-lines), `baseplate` (one quad + grid shader), `ghostFootprint`, `selectionShell`, `trace` (Line2-style), `label`(SwiftUI, not Metal). Function-kind glyphs (pure/event/component…) live **inside ScreenCards as 2D icons** in v1 — exactly the web plan's choice — and graduate to 3D shapes post-wedge.

This keeps the draw-call budget at ≤ 30 regardless of repo size.

## 4. Geometry generation

Silhouettes must be parametric so LOD swaps detail, never silhouette (a CAD rule).

| Shape | Source |
|---|---|
| Box / rounded prism (files, controllers) | `MDLMesh.newBox` → bevel in shader, or hand-rolled rounded box |
| Cylinder (state accumulators, DB, constant tanks) | `MDLMesh.newCylinder` |
| Cone / conical cap (event handlers) | `MDLMesh.newEllipticalCone` |
| Ellipsoid / sphere (ports, beacons) | `MDLMesh.newEllipsoid` |
| Capsule (program entry — ISO terminator) | hand-written (two hemispheres + cylinder) |
| Torus (async orbit ring) | hand-written (param sweep) |
| Faceplate panel + frame (components) | `ExtrudeGeometry` equivalent — hand-written extrude of a 2D rounded-rect path |
| Connector profile (traces) | hand-written extrude along a polyline (rectangular profile) |

`MDLMesh` → `MTKMesh(mesh:device:)` gives ready vertex/index buffers with normals. Hand-rolled meshes emit the same `(position, normal)` vertex layout. ~8 base meshes total; everything else is per-instance transform + material.

## 5. Materials & the CAD look

The "drafted" feel is **ambient occlusion + linework, not textures** (per the spec).

- **Matte PBR** base (Lambert + light specular), monochrome graphite; color is strictly semantic.
- **Clear-glass pure functions:** fresnel + tint in MSL near camera; LOD to a tinted opaque at distance (real transmission is too costly to instance).
- **Edge lines (priority):** main pass writes view-space normal + depth to an MRT target; post pass runs a Sobel/Laplacian over both and composites dark edges. This single pass delivers most of the CAD identity and scales to any instance count (no per-mesh edge geometry).
- **SSAO (optional, after edges):** sample depth+normal in a hemisphere; cheap and additive. Skip until [N4](03-roadmap-solo.md) if time-boxed.
- **Gridded baseplate:** one large quad + an MSL grid shader (anti-aliased lines via `fwidth`) as the datum reference.
- **Confidence styling** (universal, per-instance/per-trace): `solid` opaque, `dashed` via a screen-space dash in the trace shader, `energized` via an animated dash offset driven by a `time` uniform — width = frequency where runtime data exists.

## 6. Picking

Render an **instance-id pass** to an offscreen `R32Uint` `MTLTexture` (vertex shader passes `id` flat to fragment). On pointer move (throttled to ≤ 1 per frame), read the single texel under the cursor — a tiny `getBytes` from a 1×1 region, or a compute kernel that writes the texel to a shared buffer to avoid a full-texture sync. Map id → `FileMeta`, anchor a SwiftUI ScreenCard at the projected position. Budget: hover→card ≤ 50 ms. No `MTLBuffer`/CPU raycast, ever.

## 7. Labels & ScreenCards as SwiftUI overlays (the native shortcut)

Doc 04 fretted about "SDF text at scale." **Drydock dodges it:** it shows region labels always + **top-N ≈ 150 file labels** by DOI (zoom × size × recency), not thousands. So instead of a troika-style SDF atlas, we:

- Each frame, project the label/anchor world position → NDC → `MTKView` point coordinates (a `Scene/` helper).
- Position **SwiftUI `Text`/card views** in an overlay (`GeometryReader` or an `NSView` layer above the `MTKView`).
- Recycle a pool of ≈150 label views; cull by DOI.

Wins: crisp native text, Dynamic Type, **accessibility for free**, selectable card text — and zero glyph-atlas engineering. (This mirrors the web plan's "cards are HTML anchored to projected 3D positions," which exists precisely for a11y.) If we ever need thousands of *in-scene* labels (galaxy mode), we add a Core Text → SDF atlas then — not now.

## 8. Section views & strata (clipping planes)

The three strata (sky/surface/underground, [`../arc-dec/07`](../arc-dec/07-vision-visual-grammar-strata.md)) render as **CAD section views**:

- Surface is the default top workplane.
- Underground reveal = a **clipping plane**: emit `[[clip_distance]]` from the vertex shader (or `discard` in fragment) to slice the model; the surface ghosts via the per-instance `fade`/opacity attribute. A "section-depth scrub" control moves the plane.
- Sky elements (later, two-board mode) are off-board datum frames + harness arcs in a dedicated lane.

First real use is import traces in the lower layer ([N7](03-roadmap-solo.md)).

## 9. Connectors / traces

- **Geometry:** expand each polyline segment to a camera-facing quad in the vertex shader (instanced), rectangular profile — the `Line2` equivalent. Width/dash/energize ride per-instance attributes.
- **Routing:** start with **simple orthogonal L-runs** on the region grid (what Drydock v1 ships). Upgrade path: link the real **C++ libavoid** (adaptagrams) through an ObjC++ bridge for obstacle-avoiding Manhattan routing — natively we link the *original* library, not a WASM port. Route in a background `Task`; re-route only affected nets on change (net-level incrementality). Fallback: a Swift grid-A* router.
- **Selection-scoped:** never draw all edges — only the selection's imports / importers (de-clutter rule).

## 10. Deferred: GPU force-directed layout (the hard part)

The dependency-galaxy / living-map modes need a force layout over 10k–500k nodes — the thing doc 04 called the visualizer's "no native home" (the GraphPU 4-person-team, 18 GPGPU kernels, forked wgpu). **It is not in the Drydock wedge** (frozen treemap), so v1 doesn't pay it. When it returns, three options, cheapest first:

1. **Precompute layout offline on CPU, render points/instances** — the anvaka/ngraph approach (`ngraph.offline.layout`). Million-node browser graphs shipped this way; on native it's a batch job + instanced point rendering. **No GPU layout kernels at all.** Likely sufficient for a *stable* software map (which we *want* frozen anyway).
2. **Metal compute kernels** for an in-app force sim (Barnes-Hut / Fruchterman-Reingold) — the genuine GraphPU road. Highest effort; only if live re-layout is required.
3. **Reconsider a single Rust + wgpu module** *just for the galaxy view*, embedded in the otherwise-Swift app — preserves doc 04's "wgpu is the only native↔web portable path" for the one view that needs it, without Rust-ifying the whole app.

Decision deferred until the galaxy mode is actually scheduled. For a *stable, append-only* map, option 1 is the default and avoids the hard problem entirely.

## 11. Threading & data feed

- tree-sitter parsing, libgit2 history walks, import lexing, and routing run off the main actor (`Task.detached` / a serial `DispatchQueue`).
- Results land in `Core` model objects → the `Scene` store packs them into instance `MTLBuffer`s.
- Update cadence (per the spec): **structure per-save**, **activity batched ~1–10 s** — no per-keystroke shimmer.
- The render loop only ever reads buffers; it never blocks on analysis.

## 12. Test surface

- **Render snapshot tests:** render fixed scenes to an offscreen target, compare against approved PNGs (XCTest `XCTAttachment` + a tolerance). Covers the CAD look, glyph correctness, section views.
- **Picking smoke test:** known scene, assert the id under a known pixel.
- **Perf test:** scripted offscreen render over the synthetic 10k fixture asserts the [budget table](01-architecture.md#6-performance-budgets-ci-gated-ported-from-web).
- Geometry generators get unit tests (vertex/winding/normal sanity).
