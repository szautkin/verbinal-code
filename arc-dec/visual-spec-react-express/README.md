# Visual Spec: React + React Router + TypeScript + Express + Mongoose

> Applies the visual grammar of [../07-vision-visual-grammar-strata.md](../07-vision-visual-grammar-strata.md) to a concrete full-stack TypeScript app. First stress test of the grammar against a real stack.
>
> ⚠ **Aesthetic note:** the city/RTS language in files 01–06 is the *semantic analogy*. The implementation renders as **CAD/engineering geometry** — see the glossaries: [07-cad-glossary-frontend.md](07-cad-glossary-frontend.md) (element → 3D shape), [08-cad-glossary-backend.md](08-cad-glossary-backend.md) (library → 3D shape), [09-connectors-and-rendering.md](09-connectors-and-rendering.md) (edges/connectors + rendering libraries). Where 01–06 say "storefront/gatehouse/checkpoint", read the CAD equivalents "faceplate panel / edge connector / inline filter".
>
> Semantic files: [01-react-city.md](01-react-city.md) · [02-react-router.md](02-react-router.md) · [03-express-city.md](03-express-city.md) · [04-mongoose-data.md](04-mongoose-data.md) · [05-types-underground.md](05-types-underground.md) · [06-heaven-and-flows.md](06-heaven-and-flows.md)
> CAD glossaries: [07-cad-glossary-frontend.md](07-cad-glossary-frontend.md) · [08-cad-glossary-backend.md](08-cad-glossary-backend.md) · [09-connectors-and-rendering.md](09-connectors-and-rendering.md)

## The world model for this stack: two cities, one sky, one bedrock

A React SPA + Express API monorepo renders as **two cities facing each other**:

```
                    ☁  SHARED SKY (runtime boundary)
   User/Sun    Browser APIs    [HTTP arcs]    MongoDB    Stripe/3rd-party    Cron/clock
      │             │         ╱          ╲        │              │               │
 ┌────▼─────────────▼────────╱─┐      ┌───▼──────▼───────────────▼──────────────▼──┐
 │      REACT CITY (SPA)       │      │           EXPRESS CITY (API)               │
 │  neighborhoods = routes     │      │  gate quarters = routers/endpoints         │
 │  storefronts = components   │      │  checkpoints = middleware                  │
 ├─────────────────────────────┤      ├────────────────────────────────────────────┤
 │   underground: imports,     │      │   underground: imports, constants,         │
 │   constants, types          │      │   types, schema foundations                │
 └───────────┬─────────────────┘      └───────────────────┬────────────────────────┘
             └───────────── SHARED BEDROCK ────────────────┘
              shared TS types/DTOs/zod schemas (packages/shared)
```

- **Runtime coupling is in the sky**: every `fetch('/api/…')` from the React city rises as a beam that **arcs across the sky and descends onto an Express city gate**. The API contract is visible as the bundle of arcs between the cities.
- **Build-time coupling is in the bedrock**: shared TypeScript types (`packages/shared` DTOs, zod schemas) are **foundation plates spanning under both cities**. If both cities stand on the same slab, a type change visibly shakes both.
- **Mirrored layout**: route-aligned neighborhoods face their API counterparts — the `/users` neighborhood in React city sits opposite the `/api/users` gate quarter in Express city, so a user journey reads left-to-right in one glance.

## Grouping (the "group by routes?" answer): yes — routes are the primary districts

| City | Primary districting | Cross-cutting districts |
|---|---|---|
| React | **Route tree = neighborhoods** (nested routes = blocks within them) | Commons (shared/design-system components), Infrastructure zone (store, contexts, api-client), Hooks commons |
| Express | **Router mounts = gate quarters** (`/api/users` quarter, `/api/orders` quarter) | Checkpoint boulevard (global middleware), Civic center (services/business logic), Warehouse district (models/data access), Utilities (config, lib) |

Routes are the right zoning law because they're how *users and agents both* think about the system, they're auto-detectable (Layer-2 framework heuristics of [../06 §4](../06-problem-definition-living-software-map.md)), and they align the two cities.

## Element classes used across this spec

Beyond doc 07's **building archetypes** (function kinds) and **badges/ports**, this spec introduces two element classes (explicitly *not* new building silhouettes, preserving the ≤6 cap):

1. **Civic infrastructure** — structures representing *state and supply*, not functions: store = central reservoir, context provider = water tower, component-local state = rooftop tank, model = warehouse. They are visually distinct from function-buildings (no execution semantics hue).
2. **Road furniture** — things mounted *on roads*, not standing beside them: middleware = checkpoint booths straddling the entry road, validation = inspection arch. Order on the road = execution order.

## Master mapping table (summary; details in the numbered files)

| Stack element | Visual | Stratum | File |
|---|---|---|---|
| React component | Storefront (archetype #4), screen facade | Surface | 01 |
| Custom hook | Pump house (small infra annex); hook calls = vertical risers, not roads | Surface+riser | 01 |
| `useState` local state | Rooftop water tank on the storefront | Surface badge | 01 |
| Context + Provider | Water tower + shaded service area = provider subtree | Surface infra + zone | 01 |
| Store (Redux/Zustand) | Central reservoir/power plant; selectors = metered taps; dispatch = message chute | Surface infra | 01 |
| Route (React Router) | Neighborhood; active route = **sunlit**; `<Link>` = tram line | Surface district | 02 |
| Loader/action | Neighborhood supply depot with sky beam | Surface + sky | 02 |
| Express endpoint | **Gatehouse** on the city wall (red hat-roof — it's an event handler) | Surface, wall | 03 |
| Middleware | Checkpoint booth on the gate road; chain order = physical order | Road furniture | 03 |
| Controller / service | Workshop (blue, impure) / civic-center buildings | Surface | 03 |
| Mongoose model | Warehouse with a dedicated dock-beam to the MongoDB anchor | Surface + sky | 04 |
| Schema / pre-post hooks | Warehouse foundation slab / door checkpoints | Underground / furniture | 04 |
| TS interface/type/enum | Grey foundation slab; shared DTOs = **bedrock plates under both cities** | Underground | 05 |
| zod schema | Foundation slab **+** inspection arch at the gate (it also acts at runtime) | Underground + furniture | 05 |
| Imports/exports, constants, config/env | APWA utility lines per [../07 §5](../07-vision-visual-grammar-strata.md): orange wiring, blue tanks, yellow secrets | Underground | 05 |
| User, browser APIs, MongoDB, 3rd-party APIs, timers | Sky anchors; events/effects = beams; WebSocket = standing filament | Sky | 06 |
| HTTP request/response | Beam arc between cities; traceable as a vehicle journey in replay | Sky + surface | 06 |

## Conventions for every file in this folder

Each element entry specifies: **(a)** visual form, **(b)** stratum + connections, **(c)** detection (how the indexer identifies it — tree-sitter pattern / TS API / framework convention), **(d)** boring-mode equivalent (what the tree view shows). Rule inherited from doc 07: nothing is rendered that cannot be queried.
