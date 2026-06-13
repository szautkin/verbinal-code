# Connectors (Edges) & Rendering Implementation

> Part of [README.md](README.md). Edge glossary for the CAD skin + the concrete rendering libraries per element class.

## 1. Connector glossary

Edges are first-class glyphs. Routing style: **orthogonal (Manhattan) runs** along region borders, like PCB traces / piping runs — never freeform splines on the surface layer. Confidence styling is universal: **solid = proven (LSP/type-checker) · dashed = heuristic (tree-sitter) · energized (animated dash/pulse) = observed at runtime**, with width = frequency where runtime data exists.

| Connection | Visual | Layer |
|---|---|---|
| **Call / render edge** | **Trace** — rectangular-profile run, routed orthogonally; arrowhead at dock | Surface |
| **Props down / callback up** | **Differential pair** — paired traces, forward + return, return dashed | Surface |
| **Hook tap** | **Via** — vertical drop from panel to manifold/bus (never a surface trace: the de-cluttering rule) | Surface ↔ lower |
| **Import / export** | **Lower-layer trace** in APWA orange, bundled in **cable trays** along region borders; barrel file = **junction box** (open it = the re-export chain) | Lower |
| **Framework / runtime dep** | **Red power rail** (every shape implicitly taps it; rendered only in section view or on selection) | Lower |
| **Constants / config / secrets / logs / cache** | APWA-colored lower-layer lines per [05](05-types-underground.md): blue / yellow / green / purple | Lower |
| **Type usage** | Shape **stands on** its datum plate (contact, not a line); `import type` = grey tie rod | Lower |
| **Context drop** | **Bus drop** from the busbar within its enclosure | Surface |
| **Store subscription** | Drop line with **flow-regulator** fitting (selector) | Surface |
| **Navigation (`Link`)** | **Guide rail** — dashed track with chevrons between board regions | Surface overlay |
| **HTTP request** | **Cable harness arc** between boards, keyed connectors both ends; DTO-typed = keyed + labeled, untyped = bare wire | Sky |
| **WebSocket / SSE** | **Standing cable** (persistent, slack catenary) vs the transient pulse of request harnesses | Sky |
| **DB traffic** | **Trunk harness** to the cylinder; per-query pulses ride it | Sky |
| **External service call** | **Pigtail** to the third-party datum frame | Sky |
| **User input** | **Leader line with arrowhead** from the User frame to a receiver port — momentary flash, engineering-callout style | Sky |
| **Scheduled trigger** | Leader line from the Clock frame, fires on schedule | Sky |
| **Error path** | **Red relief line** converging on the relief manifold; in replay, a failed flow visibly diverts | Surface |
| **Flow highlight** (a [../05](../05-vision-execution-flow-dx.md) chop/trace) | The selected route renders at full opacity + energized; everything else drops to 15% — subtraction, not addition | All |

Interaction: hover any connector = its textual fact (call site, import chain, payload sample); click = open at source; double-click a harness = pin the flow.

## 2. Rendering libraries (the implementation stack)

Per the platform decision in [../04](../04-research-visualizer-and-native-vs-browser.md) (pure web, three.js-class):

| Concern | Library / technique | Notes |
|---|---|---|
| Renderer | **three.js WebGPURenderer + TSL**, WebGL2 fallback | Custom shaders written once in TSL ([04](../04-research-visualizer-and-native-vs-browser.md)) |
| Scene composition | **react-three-fiber v9 + drei** | Render loop outside React state; drei `Instances`, `Outlines` |
| Shape instancing | **InstancedMesh / BatchedMesh per glyph class** | One draw call per class: prisms, panels, cylinders, manifolds, frusta, capsules — ~10 classes total; per-instance attributes: height, hue, selection, fog-state |
| Geometry | Built-ins: `BoxGeometry`, `CylinderGeometry`, `ConeGeometry`, `CapsuleGeometry`, `TorusGeometry`; `ExtrudeGeometry` for panel frames & connector profiles | Keep silhouettes parametric — LOD swaps detail level, never silhouette |
| Clear prisms (pure fns) | `MeshPhysicalMaterial` transmission **near camera only**; cheap TSL fake-glass (fresnel + tint) at distance | Real transmission is expensive; LOD it |
| CAD look | **SSAO + edge-line overlay** (`EdgesGeometry` shells or a TSL outline pass), matte PBR, gridded baseplate shader | The "drafted" feel is AO + linework, not textures |
| Section views (strata) | **three.js clipping planes** — the literal CAD section operation for underground/X-ray | Surface ghosts via per-instance opacity attribute |
| Fog-of-war states | Per-instance render-mode attribute: solid / ghosted / **wireframe (draft)** | Matches [07 strata section](07-cad-glossary-frontend.md) |
| Connectors (traces) | **Line2/LineSegments2** (fat lines) for simple runs; **custom TSL instanced ribbon/tube** for energized harnesses; animated dash = shader time offset | Width/dash/energize as per-instance attributes |
| Orthogonal routing | **libavoid-js** (WASM port of adaptagrams' libavoid — production orthogonal connector routing with obstacle avoidance) or a custom Manhattan router on the region grid | Routing runs in a worker; only re-route affected nets on change (net-level incrementality) |
| Region/board layout | Own stable layout per [../06 §3](../06-problem-definition-living-software-map.md) (append-only lots within regions); **elkjs** in a worker for initial region arrangement | Layout stability regression-tested (location drift ≈ 0) |
| Labels/callouts | **troika-three-text** — engineering callouts with leader lines; top-N per zoom (DOI-ranked) | Already chosen in [../04] |
| Picking | **GPU color-ID buffer** (instance-id encoded) | Never CPU raycast per mousemove |
| Camera | **Orthographic default** (the CAD feel) with perspective toggle; custom controls: pan/zoom/orbit + section-depth scrub; camera bookmarks on number keys | Orbit limits keep the "drafting table" framing |
| Sky elements | Anchors = sprite-instanced datum frames; harness arcs = instanced curves in a dedicated sky lane | Arcs straighten into bundles at low zoom |
| Animation/replay | Pulses = TSL particles along connector curves driven by trace timestamps; the time-scrubber feeds one uniform | Same renderer for live and replay ([../06 §5]) |
| Data feed | Worker-resident graph service (symbol index + event feed) → typed arrays → instance attributes; updates batched at ~1–10s cadence (activity) / per-save (structure) | No per-keystroke shimmer |

## 3. Open questions

- libavoid-js maturity at our net count (thousands of nets): benchmark early; fallback is grid-based A* routing on the region lattice (we own the grid, so this is tractable).
- Connector bundling at low zoom: merge parallel trace runs into a single wide bus glyph (with count label) — at which zoom threshold?
- Orthographic + arcs: harnesses read worse in ortho — possibly auto-switch sky lane to a flattened "ribbon diagram" in ortho mode.
- Whether panel faces rendering live component previews (frontend glossary) is v1 or later — it needs an offscreen render farm per visible panel; likely later.
