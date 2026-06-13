# CAD Glossary — Backend (Node / Express / Mongoose, by library)

> Part of [README.md](README.md). Same CAD aesthetic as [07-cad-glossary-frontend.md](07-cad-glossary-frontend.md). The backend is library-driven, so this glossary is organized **by library**: each library the stack uses gets its shape vocabulary. The Express board sits opposite the React board; shared datum plates span beneath both.

## The board itself

| Element | 3D shape | Notes |
|---|---|---|
| **Express app** | **Backplane board** — the backend's baseplate with an **edge-connector row** along its front edge (facing the React board) | The edge-connector row *is* the API surface: one orbit of the edge = the full contract |
| **Service layering** | Board zones back-to-front: edge connectors → inline filters → core logic region → driver region → rear harness to DB | Dependency direction = physical depth; a trace skipping zones = visible layering violation |

## express

| Element | 3D shape | Marks |
|---|---|---|
| **Endpoint** (`router.METHOD(path,…)`) | **Edge-connector socket** — keyed header on the board edge; method = keying color/notch (GET green-keyed, POST amber, PUT blue, DELETE red-notched); path = silkscreen designator | Conical-cap receiver semantics from the frontend glossary apply (it's an event handler) |
| **Router mount** (`app.use('/api/x', r)`) | **Connector bank** — grouped sockets under one silkscreen bracket | Nested mounts = nested brackets |
| **Middleware (global)** | **Inline filter/valve block** on the main bus right behind the connector row; declared order = physical series order | The hydraulic-symbol realm supplies the variants below |
| **Auth middleware** | **Check valve** (one-way symbol embossed) | Rejected flow visibly reflects back out the connector in replay (401) |
| **Validation (zod/celebrate)** | **Filter element** with mesh insert bearing its **datum plate's** label | Same plate as the frontend's copy — one schema, two filter appearances |
| **Rate limiter** | **Orifice/flow restrictor** | Drop counter at runtime |
| **`express.json()` / body parsers** | **Transducer block** (signal converter symbol) | — |
| **CORS** | **Polarity guard** (diode symbol) | — |
| **Error middleware (4-arity)** | **Pressure-relief manifold** at the end of the bus; all error lines converge here and exit as red return harness | `next(err)` = relief line; the classic "hanging" middleware = visibly unterminated pipe |
| **Controller** | **Blue prism** behind its connector (standard impure function shape) | Oversized controller towering over its socket = smell |
| **Service / business logic** | Prisms in the **core region** (clear glass where pure) | Where most height should live |

## mongoose

| Element | 3D shape | Marks |
|---|---|---|
| **MongoDB server** | **Cylinder datum frame** floating off-board (the universal DB cylinder — already CAD-native) | Per-cluster sub-cylinders |
| **`mongoose.connect()`** | **Trunk harness** from the board's rear edge to the cylinder — one cable, pool size = conductor count (live occupancy in runtime mode) | Connection errors = arc-fault flash at the harness |
| **Model** | **Driver module** — a socketed block in the rear (driver) region, labeled with the collection name; query traffic runs from it over the trunk harness | Field count = module width |
| **Schema** | The driver's **datum plate** (lower layer); mirrored TS interface shares the plate; field drift = **cracked plate** rendering | The three-way contract: TS plate + zod filter + schema plate, one logical slab |
| **pre/post hooks** | **Inline valves** at the driver's in/out ports | — |
| **Methods / statics / virtuals** | Sub-blocks on the driver; virtuals = **clear** sub-blocks (computed, no storage) | — |
| **Indexes** | **Keyway notches** on the driver module | Profile data: query missing index = friction marker on its trace |
| **`ref:` / `populate`** | **Inter-plate tie rod** (static) ; energized tube during populate in replay — N+1 storms = visibly hot tube | — |
| **Aggregation pipeline** | **Inline process train**: series of small blocks bolted in sequence (`$match` strainer → `$group` separator → `$project` trimmer) | The most literal pipeline render in the spec |
| **Transaction** | **Convoy clamp** — a bracket grouping simultaneous harness pulses that commit/rollback together | — |

## Supporting libraries (typical for this stack)

| Library | Element | 3D shape |
|---|---|---|
| **zod** | schemas | Datum plate + filter element (see above) — one shape, both strata |
| **jsonwebtoken** | sign/verify | **Stamping die** (sign) and **gauge block** (verify) fittings on the auth path; the secret feeds in by **yellow line** |
| **bcrypt** | hash/compare | **Press block** — visibly slow vehicle/pulse in replay (CPU-heavy is rendered, not hidden) |
| **winston / pino** | loggers | **Drain fittings** (APWA green) on any shape; outfall lines converge to the telemetry datum frame off-board |
| **dotenv / config** | env & secrets | **Yellow cartridges in a locked terminal box**; consumers tapped by yellow wires — secret fan-out is one glance |
| **bullmq / agenda** | queues & jobs | **Buffer rack** (FIFO rack of slots) + **timer relay** blocks wired to the Clock datum frame; workers = prisms drawing from the rack |
| **socket.io / ws** | sockets | Dedicated **continuous harness** (standing cable, not transient pulse) from its edge connector |
| **axios / fetch (server-side)** | outbound calls | **Cable pigtails** from the calling prism to third-party datum frames (Stripe, S3…) |
| **node built-ins** (`fs`, `crypto`, `path`) | runtime | **Red power rail** along the board (APWA framework red); `fs` taps additionally pigtail to a Disk datum frame (it *is* an external at runtime) |
| **npm packages generally** | dependencies | **Off-board modules** beyond the board edge, reached only by lower-layer bus; version on the module label; deep-imports = unauthorized jumper wire (smell) |

## Cross-board (the full stack in one scene)

- **HTTP arcs** = **keyed cable harnesses** between the React board's pump blocks/pigtails and the Express edge connectors; typed by a shared DTO plate = keyed connector with the plate's label; untyped = **bare wire** (visible risk). Harness bundle thickness = call volume.
- **Shared datum plates** span under both boards (the bedrock).
- The login worked-example of [06-heaven-and-flows.md](06-heaven-and-flows.md) renders identically in CAD skin: pulse in at a connector, through the filter series, prisms, driver, trunk harness, back — every hop a fitting you can click.

Detection methods unchanged from files 03–04. Boring-mode equivalence holds for every row.
