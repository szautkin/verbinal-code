# Mongoose & Data: Warehouses, Schemas, and the Harbor

> Part of [README.md](README.md). Grammar: [../07-vision-visual-grammar-strata.md](../07-vision-visual-grammar-strata.md).

## 1. The boundary rule, restated for data

**MongoDB itself is sky** (a separate process — runtime boundary): the **MongoDB anchor**, rendered with the universal cylinder motif. **Mongoose code is city** (models, schemas, hooks live in your process). The harbor connects them.

| Element | Visual | Stratum | Detection |
|---|---|---|---|
| **MongoDB server** | Sky anchor, cylinder-shaped; per-database/cluster sub-anchors if multiple | Sky | connection string targets |
| **`mongoose.connect()`** | The **harbor bridge** — the city's single bridge to the Mongo anchor; connection pool = bridge lanes (live occupancy in runtime mode); connection errors = lightning at the bridge | Sky↔surface | `connect()` call site |
| **Model** (`mongoose.model('User', schema)`) | **Warehouse** in the warehouse district: civic infrastructure (not a function building), named (`User`), sized by schema field count; every query through it travels the bridge as a **dock beam** | Surface | `mongoose.model()` calls |
| **Schema** (`new Schema({...})`) | The warehouse's **foundation slab** (underground, grey) — and where a TS interface mirrors the schema, the slab is **shared** between them (drift between interface and schema = a visible **cracked slab**, [05](05-types-underground.md)) | Underground | `new Schema()`; field-by-field diff vs the corresponding TS type |
| **Schema hooks** (`pre('save')`, `post(...)`) | **Door checkpoints** on the warehouse (same furniture class as Express middleware — they are middleware): pre-hooks at the inbound door, post-hooks at the outbound | Road furniture | `.pre()/.post()` registrations |
| **Methods / statics / virtuals** | Wings of the warehouse: instance methods = ground-floor offices; statics = the front office; virtuals = a display annex (computed, no storage — rendered hollow/glass) | Surface | schema.methods/statics/virtuals |
| **Indexes** | Dock cranes on the warehouse (faster loading); a query that can't use one (COLLSCAN in profile data) = visible forklift queue at runtime | Badge | `schema.index()`; runtime via profiler when available |
| **Refs / `populate`** | Static `ref:` = **pneumatic tube** between warehouse slabs (underground, structural); runtime `populate()` = goods moving through the tube during a trace — N+1 populate storms render as tube congestion | Underground + runtime | `ref:` fields; populate call sites |
| **Aggregation pipelines** | An **assembly line** inside the warehouse: pipeline stages as stations in order (`$match` sieve → `$group` bins → `$project` trimmer); the most literal pipeline visualization in the whole spec | Surface (interior view) | `.aggregate([...])` array |
| **Transactions / sessions** | A **convoy flag** over multiple dock beams that commit/roll back together | Runtime overlay | `startSession`/`withTransaction` |

## 2. Queries as traffic

- Every `Model.find/updateOne/...` call site is a **dock pylon** at the calling building, with an underground line to the warehouse (static fact: *this service touches the `User` model*) and, at runtime, beams over the bridge.
- **Read vs write**: inbound goods (query results) vs outbound (writes) shown by beam direction; a service that writes to many warehouses lights up as a wide-effect building — the [05](../05-vision-execution-flow-dx.md) sink inventory, spatialized.
- **Hot collections** (from profiling/replay): busy docks; slow queries: visibly slow vehicles on the bridge with their duration tag.

## 3. The warehouse district answers real questions at a glance

- *Which endpoints can write the `users` collection?* — follow roads back from the `User` warehouse's inbound docks to gates (a backward chop, [05]).
- *What breaks if I change this schema field?* — the slab lights every building standing on it ([05-types-underground.md](05-types-underground.md) shared-foundation rule), on both sides of the bedrock if the DTO is shared.
- *Is anything bypassing the service layer to hit models directly?* — district-jumping roads ([03 §4](03-express-city.md)).

## Boring mode

Model inventory (collections, fields, indexes, hooks, refs); per-model access table (which functions read/write it); schema↔type drift report.

## Open questions

- Mongoose vs raw driver calls mixed: raw `db.collection()` calls get a plain dock with a "no warehouse" marker (schema-less access made visible — likely a smell).
- Multi-tenant / dynamic collection names: plate-blank on the warehouse sign, resolved per-trace like route params.
- Should collection size/document counts (live DB stats) size the **anchor**, not the warehouse? (Lean yes: warehouse = code size; anchor = data size; keep code facts and data facts on opposite ends of the beam.)
