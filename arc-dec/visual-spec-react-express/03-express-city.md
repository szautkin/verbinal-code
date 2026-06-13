# Express City: Gates, Checkpoints, Controllers, Services

> Part of [README.md](README.md). Grammar: [../07-vision-visual-grammar-strata.md](../07-vision-visual-grammar-strata.md).

## 1. The city wall and its gates

Express city is a **walled city**: all runtime traffic enters through gates. The wall *is* the API surface.

| Element | Visual | Detection |
|---|---|---|
| **Endpoint** (`router.get('/users/:id', …)`) | **Gatehouse** on the wall: red **hat-roof** (it is an event handler — archetype #3; nothing precedes it), method emblem (GET/POST/PUT/DELETE as gate pennant shapes/colors), path as the gate's street sign. Inbound beams from the sky strike the gatehouse antenna. | `app.METHOD`/`router.METHOD` calls — statically parseable; path joined through router mounts |
| **Router mount** (`app.use('/api/users', usersRouter)`) | **Gate quarter**: a wall section grouping its gates, named by mount path. Mounts of mounts nest. This is the city's primary districting ([README](README.md)). | `app.use(path, router)` |
| **The wall itself** | Renders the API inventory: every gate visible in one orbit of the city = the full attack/contract surface. Undocumented gates (no OpenAPI/type coverage) get a **missing-plaque marker**. | route table ∪ spec files |

## 2. Middleware — checkpoints on the road

Middleware is **road furniture** ([README](README.md) element classes): booths *straddling the entry road*, in execution order. The request physically passes through them.

| Element | Visual | Detection |
|---|---|---|
| **Global middleware** (`app.use(cors())`, `express.json()`, logging) | Checkpoints on the **main boulevard** just inside the wall — every vehicle from every gate passes them, in declared order. | `app.use(fn)` order |
| **Route-level middleware** (`router.get(path, auth, validate, handler)`) | Checkpoints on **that gate's road**, between gatehouse and controller, in argument order. | handler array order |
| **Auth middleware** | Checkpoint with a **barrier arm**; in replay, rejected requests visibly turn back at the barrier (401 = vehicle ejected skyward back to its source anchor). | name/convention + `next()`-vs-`res.status(401)` analysis |
| **Validation middleware (zod/celebrate)** | **Inspection arch** bearing the emblem of the schema slab it enforces — the visual *link between a runtime checkpoint and an underground foundation* ([05](05-types-underground.md)): the arch stands directly above its slab. | schema reference in middleware |
| **Error-handling middleware** (4-arity) | The **recovery yard** at the end of the boulevard: crashed vehicles (thrown errors / `next(err)`) are towed here, bypassing remaining checkpoints — exactly Express semantics. Yards emit red response beams. | function arity 4 |
| **`next()` chain** | The road itself; a middleware that *doesn't* call next and doesn't respond = a **dead-end road** — rendered as such (this classic hang bug becomes visible statically). | control-flow analysis of handler body |

## 3. Inside the wall: controllers, services, jobs

| Element | Visual | Detection |
|---|---|---|
| **Controller** | Workshop (blue, impure — archetype #2) just inside its gate; thin controllers are visibly small (fat controllers tower over their gate = smell rendered). | handler functions referenced from routes |
| **Service / business logic** | The **civic center** district: the city's core buildings, ideally where most height (LOC) lives. Pure domain functions = green prisms; orchestration services = blue workshops with plumbing to warehouses and sky. | `services/` convention + dependency direction (called by controllers, calls models) |
| **Background jobs / cron** | Buildings with antennas tuned to the **Clock anchor** (beams arrive on schedule, not from users); queues (BullMQ) = a **siding/marshalling yard** where job vehicles wait. | cron/queue library calls |
| **WebSocket handlers** | Gatehouses on a distinct wall section with **standing filaments** (persistent connections) rather than transient beams. | `io.on`, `ws` upgrade handlers |
| **`req`/`res`** | Not buildings — the **vehicle**: in replay/live mode, a request is a vehicle entering a gate, passing checkpoints, visiting buildings, loading from warehouses, and exiting as a response beam from the gate back to its source anchor. `res.send/json` = the departure event; the journey is [05's](../05-vision-execution-flow-dx.md) trace, literalized. | runtime trace / static chop |

## 4. District layout within Express city

- **Wall + gate quarters** (routes — primary districting, mirrored opposite the React city's neighborhoods).
- **Checkpoint boulevard** (global middleware), **Civic center** (services), **Warehouse district** ([04](04-mongoose-data.md) — models, by the harbor facing the MongoDB anchor), **Utilities** (config/lib — mostly underground, [05](05-types-underground.md)).
- Dependency direction renders as geography: gates → checkpoints → civic center → warehouses → harbor — a healthy layered app *flows inward to the data edge*; an arrow skipping layers (controller querying a model directly past the civic center) is a visible **road that jumps districts** — the reflexion-divergence alert of [../06 §4](../06-problem-definition-living-software-map.md).

## Boring mode

Route table (method, path, middleware chain in order, controller, services touched, models touched, status codes); middleware inventory with coverage ("which gates lack auth?" — one query, and one glance at the wall: gates without barrier-arm checkpoints).

## Open questions

- Multiple Express apps / microservices in one repo: multiple walled cities sharing the sky and bedrock — does the mirrored-layout rule generalize to N cities (probably: arrange by call affinity)?
- GraphQL instead of REST: one gate with many inspection arches (resolvers as inner gatehouses)? Needs its own mini-spec if adopted.
- Streaming responses (SSE): persistent outbound filament from gate to client anchor — same as WebSocket but one-way.
