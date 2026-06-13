# CAD Glossary — Frontend (React / React Router / TypeScript)

> Part of [README.md](README.md). **Aesthetic: CAD, not city.** Clean machined primitives on a gridded baseplate; monochrome graphite base; color appears only where it carries semantics (Blueprint hue code, APWA line colors). The city files (01–06) define *semantics*; this file defines the *geometry*.
> Conventions: height = LOC · footprint = coupling · solid/dashed/energized = proven/heuristic/runtime-observed · all shapes instanced per class.

## Functions

| Element | 3D shape | Material / color | Marks & ports |
|---|---|---|---|
| **Function** (impure, default) | **Rectangular prism** | Anodized **blue**, matte | Top **vent ports** (small cylinders), one per side-effect class; port color = effect target (sky/underground) |
| **Pure function** | **Clear prism** (glass) | Transmission glass, **green** edge tint | No ports at all — visibly sealed |
| **Arrow fn / closure** (minor) | Same prism, chamfered top edge | inherits purity material | — |
| **Event handler** | Prism with **conical cap** | **Red** anodized cap | Coaxial **receiver port** on the cap apex (input lands here); no inbound connector may dock on its sides-before face |
| **Async function** | any of the above + **orbit ring** (thin torus floating above) | Ring: steel; phosphor pulse only while pending at runtime | Replaces the clock badge |
| **Generator / stream** | **Ribbed cylinder** (stacked discs, heatsink-like) | **Teal** | One rib lights per yield in replay |
| **Factory / constructor** | **Frustum** (truncated pyramid) | **Amber** | Ghost wireframe of the produced shape hovers above during replay |
| **Higher-order function** | Prism with a **prism-shaped cavity** (visible mold slot) | per purity | Tooltip-only beyond the cavity |
| **Program entry** (`main.tsx`, root render) | **Capsule** (3D pill — the ISO terminator) | Polished steel | Unique landmark; only one per app |
| **Memoized** (`React.memo`, `useMemo` result fn) | + **check-valve fitting** on the inlet port | — | Calls visibly stop at the valve when props/deps unchanged |
| **Deprecated** | any shape, **cross-hatched** faces (engineering hatch) | desaturated | — |
| **God-function** (complexity threshold) | + red **beacon ring** at top | — | Plus aspect-ratio alert (too tall) |

## React components & hooks

| Element | 3D shape | Material / color | Marks & ports |
|---|---|---|---|
| **Component** | **Faceplate panel** — thin extruded rectangle standing on edge, beveled frame | Frame **purple-magenta** anodized; face = matte screen | Face can render live wireframe/miniature of output at close LOD; height = LOC, width = props count |
| **Component with state** | + **accumulator cylinders** mounted on the panel rear (hydraulic accumulator = state) | Steel, fill-level ring per state slot | Ripple ring on update (runtime) |
| **`useEffect`** | + **vent port** on panel top (the component's effect outlet) | port color = effect class | Damper cap = cleanup present |
| **Custom hook** | **Manifold block** — small cylinder with radial ports | Graphite | Consumers connect by **vias** (vertical drops), never surface traces |
| **Context** (`createContext`) | **Busbar column** — vertical rectangular bus duct | Brass | Value type = its datum plate ([TS section](#typescript)) |
| **`<Provider>` scope** | **Ghosted enclosure box** (translucent bounding volume) around the served subtree | 5% opacity | Nested providers = nested enclosures |
| **`useContext`** | **Bus drop** — thin vertical tap from busbar into panel | Brass wire | Tap *outside* the enclosure = **open terminal** marker (missing-provider bug, visible statically) |
| **Store** (Redux) | **Accumulator bank on a skid frame** — cylinder array in an open chassis | Steel cylinders, graphite frame | One cylinder per slice |
| **Reducers** | **Clear prisms inside the skid** (they must be pure — an impure one visibly grows a vent port = smell) | Glass | — |
| **Selector / `useSelector`** | **Flow regulator** fitting on a drop line from the bank | Brass; regulator = memoized, bare pipe = unmemoized (over-subscription visible) | — |
| **`dispatch`** | **Signal line** into the skid's terminal block; capsule pulse in replay | thin steel | — |
| **Zustand store** | Single **small accumulator skid** (one per `create()`) | as above, compact | — |
| **React Query cache** | **Purple accumulator** (APWA reclaimed-water) | Purple anodized | Query taps; sky line fires on miss |

## React Router

| Element | 3D shape | Material / color | Marks |
|---|---|---|---|
| **Route** | **Board region** — labeled rectangular zone on the baseplate (PCB module outline, silkscreen border + path designator `/users/:id`) | Silkscreen white border | Nested routes = nested outlines; index route = center pad |
| **Active route** | Region **energized** — border glow + slightly lifted | — | Exactly one lit (the "sunlight" of [02](02-react-router.md), CAD-ified) |
| **Layout route / `<Outlet>`** | **Frame chassis** the child regions slot into (card-cage) | Graphite | The one containment (not edge) representation |
| **`<Link>` / `navigate`** | **Guide rail** between regions — dashed track with chevrons | Steel dashed | Thickness = navigation frequency when analytics exist |
| **Route guard / redirect** | **Switch point** on the rail | — | Condition on hover |
| **Loader / action** | **Pump block** at region edge with an up-going feed line (fetch-before-render) | Graphite + sky line | Action = outbound port |
| **Lazy route** | Region as **unpopulated footprint** — dashed outline, pads only, until first load | Dashed silkscreen | Chunk size printed on the outline |
| **404 / `*`** | Small region at board edge | — | — |

## TypeScript <a name="typescript"></a>

| Element | 3D shape | Material / color | Marks |
|---|---|---|---|
| **Interface / type** | **Datum plate** — flat plate *below* the baseplate (visible in section view), labeled `DATUM` style | Concrete grey | Shapes whose signatures use it stand on it; plate area = dependents |
| **`extends` / intersection** | **Layered plates** (stacked) | grey | Deep stacks = visibly deep foundations |
| **Shared DTO** (`packages/shared`) | **Common datum plate spanning both boards** (frontend + backend) | grey, edge-lit when selected | The bedrock of [05](05-types-underground.md) |
| **zod schema** | Datum plate **+ filter element symbol** (it also acts at runtime — see backend inline filters) | grey + mesh insert | One plate, two appearances |
| **Enum / literal union** | **Blue cartridge** (small cylinder, APWA constants) | Blue | — |
| **`import type`** | **Tie rod** (grey thin rod, lower layer) | grey | erased at runtime — never energizes |
| **`any` zone** | Shape standing on **no plate** — bare grid | — | Type-coverage as floor quality |

## Strata, in CAD terms

- **Surface** = the **top workplane**: shapes on a gridded baseplate, regions as silkscreen.
- **Underground** = **lower layers**, revealed by **section view** (clipping plane — the literal CAD operation): APWA-colored traces in cable trays along region borders, datum plates, vias connecting layers.
- **Sky** = **off-board space above**: external anchors as datum-target frames (MongoDB keeps the cylinder); HTTP = cable harnesses with keyed connectors arcing between boards ([09](09-connectors-and-rendering.md)).
- **Fog of war** ([../06 §6](../06-problem-definition-living-software-map.md)) = **draft state**: un-reviewed geometry renders as wireframe/unshaded (like an unregenerated CAD feature); reviewed-but-changed = ghosted last-reviewed solid + wireframe delta. Comprehension state as render mode — cleaner than literal fog.
- **Agent activity** = the active shape gets a **machining highlight** (toolpath shimmer) + the agent's ID flag; the Morning Briefing is a replay of toolpaths.

Boring-mode equivalence and detection methods are unchanged from files 01–05.
