# Vision: The Visual Grammar — Three Strata and the Building Vocabulary

> ⚠ **Aesthetic revision (2026-06-12):** the city/RTS framing is the *analogy*, not the skin. The implementation renders as **CAD/engineering geometry** — clean 3D primitives (prisms, cylinders, manifolds), monochrome base with semantic color only, orthographic option, section views for strata. All semantics below (strata, archetypes, hue code, ports, badges, layout stability) carry over unchanged; the concrete shape glossary lives in [visual-spec-react-express/07-cad-glossary-frontend.md](visual-spec-react-express/07-cad-glossary-frontend.md) ff.

> Status: Draft · Date: 2026-06-12 · Defines the visual language of the living map from [06-problem-definition-living-software-map.md](06-problem-definition-living-software-map.md). Not a CodeCity or RTS clone — a world model with its own grammar, built from conventions developers already know.
> Research base: notation-conventions sweep 2026-06-12 (ISO 5807, UML, Unreal Blueprint, Scratch, glyph-design science, city-builder strata, APWA utility code). Sources inline.
> First concrete application: [visual-spec-react-express/](visual-spec-react-express/README.md) — React + Router + Express + Mongoose stack spec.

---

## 1. The world model: three strata

The vertical axis carries the system's most fundamental distinction:

```
☁  SKY          the RUNTIME BOUNDARY — externals: users, events, third-party APIs,
                 webhooks, timers. Anything enters or leaves the system here.
─────────────────────────────────────────────────────────────────────────
🏘  SURFACE      BEHAVIOR — functions/components as growing 3D structures;
                 call flows as roads; agent/runtime activity animates here.
─────────────────────────────────────────────────────────────────────────
⛏  UNDERGROUND  STATIC STRUCTURE — imports/exports as utility lines, constants
                 as tanks, types/interfaces as foundations, packages as mains
                 coming in from beyond the city limits.
```

- **Sky = runtime externals.** The cloud-means-"beyond here is not your responsibility" convention dates to 1970s telephony/ARPANET diagrams — sky-as-externals is self-teaching. External systems are **fixed anchors** in the dome (stable landmarks): the user/client, each third-party API, databases, schedulers. Events/input arrive as **beams** touching entry buildings; effects leave as beams rising from sink buildings to their anchor. This is [doc 05](05-vision-execution-flow-dx.md)'s entry→sink model made literal: the sky is both where everything comes from and where everything sinks to.
- **Surface = behavior.** What the code *does*: buildings (functions/components), roads (call flow), construction (agent activity from [06](06-problem-definition-living-software-map.md)).
- **Underground = build-time/static structure.** What the code *is made of*: module wiring, constants, types, third-party packages. The crisp rule: **sky is the runtime boundary, underground is the static one.** A `fetch()` call beams to the sky; the `axios` package it uses is an underground main from outside the city limits.

**Novelty check (verified):** no prior software visualization places static structure in a literal subterranean stratum — the nearest academic work ("Layered Software City", 2022) lays dependency tiers out *horizontally* at ground level. The three-strata semantics is ours. The *interaction* however is pre-trained: SimCity/Cities: Skylines underground info views (surface ghosted translucent, active utility highlighted) taught millions how to read strata.

---

## 2. Design rules (the science before the art)

From the glyph-design literature ([Borgo et al. STAR](https://www.cg.tuwien.ac.at/research/publications/2013/borgo-2013-gly/borgo-2013-gly-report.pdf), Munzner ch.5, [CatPAW 2026](https://arxiv.org/pdf/2602.06792)):

1. **Identity vs magnitude channel discipline:** categorical facts get *spatial region > hue > shape* (in that effectiveness order); quantitative facts get *position > length > area*. Height is never a category; shape is never a quantity.
2. **Hard ceilings:** ≤ 6 distinct building silhouettes, ≤ 8 hues per stratum (Okabe-Ito-anchored, colorblind-safe). Beyond these, reading reliability collapses.
3. **Redundant encoding:** every kind-distinction is carried by **shape AND hue together** (unified redundant palettes outperform either channel alone).
4. **Silhouette over surface detail:** in 3D, kinds must be tellable apart from any camera angle — differentiate by roofline/outline, not texture.
5. **Separability:** a building carries at most *shape + hue + height* simultaneously; everything else moves to **badges, ports, ground markings, or edges**.
6. **Motion is sacred:** animation encodes only what is genuinely dynamic (live calls, agent activity, pending async). A static fact never blinks.
7. **Every visual fact is queryable:** hover anything → the textual fact; every encoding has an equivalent in the boring tree/list mode (the grep test from 06). No decoration.

---

## 3. The building vocabulary: what a function looks like

Six base silhouettes + orthogonal modifiers, each grounded in a convention developers (or millions of game devs / Scratch learners) already know:

| # | Archetype | Form | Hue | Borrowed from |
|---|---|---|---|---|
| 1 | **Pure function** | Smooth glass prism; flat clean roof; **no chimney, no pipes** — visibly side-effect-free | Green | Unreal Blueprint *green = pure*; "no exhaust" |
| 2 | **Impure function / procedure** | Workshop massing with a **chimney/exhaust stack**; plume size ∝ side-effect surface | Blue | Blueprint *blue = impure call*; industrial metaphor |
| 3 | **Event handler / listener** | **Hat-shaped roof** (rounded top — nothing can attach above it) with antenna receiving a sky-beam; **no road enters before it** | Red | Blueprint *red = event* + **Scratch hat block** ("nothing precedes me") + UML receive-signal pentagon |
| 4 | **UI component** | **Storefront/billboard** — one facade is a glowing screen (can show a live miniature of what it renders) | Purple-magenta | ISO display symbol; storefront = user-facing |
| 5 | **Generator / iterator / stream** | **Segmented silo** — visibly articulated repeating slices; emits one segment at a time when animated | Teal | Scratch C-block repetition; conveyor |
| 6 | **Constructor / factory** | Building with a **rooftop crane** assembling a miniature of another building | Amber | UML «create»; construction site |

**Modifiers (badges/ports — apply to any archetype, costing no shape budget):**

| Modifier | Visual | Borrowed from |
|---|---|---|
| **Async / latent** | **Clock badge** upper corner; slow pulse *only while pending at runtime* | Blueprint latent-node clock, verbatim; UML hourglass |
| **Exported / public** | **Lollipop port (ball)** on the **street-facing side** — roads may dock only at ports. Private = no port; reachable only via interior courtyard/cul-de-sac | UML ball-and-socket, always shown mated |
| **Requires (imports)** | **Socket fittings** where underground risers enter the foundation | UML socket |
| **Program entry (`main`, bin)** | The **pill/terminator** form — reserved for the one true start landmark | ISO 5807 terminator |
| **Deprecated** | Boarded windows; **dead code**: overgrown/ruin (fades per [06 §3](06-problem-definition-living-software-map.md)) | — |
| **Test** | Inspection gantry/scaffold attached to the building it tests; pink ground marking (APWA "temporary survey") | — |
| **God-function warning** | Red **aviation beacon** on anything exceeding the complexity threshold (tall buildings get warning lights — literally) | Real-world building code |

**Quantitative channels** (CodeCity lineage, zero retraining): **height = size** (LOC/statements — buildings literally grow as agents add code, satisfying the "growing 3D elements" requirement); **footprint = coupling** (fan-in/params); **facade weathering = age/churn**; **diff glow** (green=added, yellow=modified — the one universally stable editor color prior) marks recent change; windows **lit = called in the live/profiled run**.

**Classes/objects** are building *complexes*: methods as wings/floors around a courtyard; private methods face the courtyard, public ones have street ports.

Known collision avoided by design: hexagons mean "boolean" in Scratch but "preparation" in ANSI — **we don't use hexagons**. Blueprint's pure/impure colors are unknown outside game dev — that's why silhouette (glass vs chimney) carries the same fact redundantly.

---

## 4. Surface connections: roads = call flows

- **Roads carry calls** (Mode 2 / [05](05-vision-execution-flow-dx.md)): width = call frequency when runtime data exists; direction = lane markings/animated dashes during replay or live traces.
- **Confidence styling carries over verbatim**: paved/solid = language-server-proven edge; dashed/dirt track = tree-sitter heuristic; **glowing** = observed at runtime with counts/timing.
- Roads dock only at **ports** (exported functions) — visibly enforcing that private functions have no street access.
- A [05] flow query (`from handleCheckout to fetch`) lights a **route** through the city: entry gate → buildings → a beam to the sky anchor; everything off-route dims (the subtraction principle).

## 5. Underground: the utilities

The APWA Uniform Color Code — the U.S. national standard for buried utilities ([apwa.org](https://www.apwa.org/resource/uniform-color-code/)) — remapped by behavioral role (borrowed palette, **novel assignment**):

| APWA | Real utility | → Code meaning | Why |
|---|---|---|---|
| **Orange** | Communication | **Import/export module wiring** | imports *are* communication conduits |
| **Blue** | Potable water | **Constants / static data** (constant **tanks** = cylinders, the universal data-store shape, plumbed in blue) | clean inert supply |
| **Red** | Electric power | **Framework/runtime/stdlib** (the grid everything draws from) | cut it and everything dies |
| **Yellow** | Gas (hazardous) | **Config, env vars, secrets** | caution; a *leak* is literally a secret leak |
| **Green** | Sewer/drains | **Logging/telemetry outflow** | waste leaving the system |
| **Purple** | Reclaimed water | **Caches / memoized data** | literally reused water |
| **White** | Proposed excavation | **Planned/unresolved imports, stubs** | marked, not yet dug |
| **Pink** | Temporary survey | **Experimental / feature-flagged wiring** | temporary by definition |
| Concrete grey | — | **Types/interfaces = foundation slabs** — a shared interface is one slab under several buildings | foundations aren't utilities; saves hue budget |

- **Third-party packages** = trunk mains entering from **beyond the city limits** underground; following an orange line through a junction box (barrel file) to the main is the [03/05] resolution-trace drill-down, made walkable.
- Utility lines **bundle along streets** (matching hierarchical edge bundling and how real utilities follow roads) — the dependency graph inherits the city's stable layout.
- (APWA red vs Blueprint red collide only nominally — the strata never co-display at full saturation; ghosting resolves it.)

## 6. Sky: the heaven of externals

- **Fixed anchors** in the dome (stable landmarks, never re-laid-out): the user/client, each third-party API, databases/storage, schedulers/cron, message brokers. This stratum *is* the C4 context level.
- **Inbound**: events/requests/user input arrive as transient **beams** striking entry buildings (hat-roofs catch them). **Outbound**: effects rise from sink chimneys to their anchor. Frequent routes leave faint persistent **filaments** — the system's integration profile visible at a glance.
- Failed external calls = brief **lightning** on the affected anchor + minimap ping (budgeted per [06 §9](06-problem-definition-living-software-map.md) alarm rules). General "weather" stays **out** unless mapped to a real metric — atmosphere-as-decoration is the kitsch line.

## 7. Navigating over ground and underground

- **Strata as info views** (the city-builder interaction): one key toggles surface ⇄ underground X-ray (surface ghosts to translucent outlines, utilities saturate) ⇄ sky focus (buildings flatten, beams/anchors saturate). **Orientation never resets** — same camera, same landmarks.
- **Continuous vertical camera**: bird's-eye → district → street → building → through the door = the **editor opens** (the final zoom step is the code workspace, per [06 §7](06-problem-definition-living-software-map.md)); descend below grade → utility view; pull up past the rooftops → integration/sky view. Altitude ≈ C4: sky=Context, districts=Container, buildings=Component, interior=Code.
- Cross-strata affordances: click a building's socket → follow the riser down to its line; click a chimney plume → follow the beam up to the anchor; both resolve to the textual fact (import chain / call site) in one hover.

## 8. Learnability

- **Legend-on-hover everywhere**; a 60-second interactive legend ("the visitor's center") on first run.
- **Progressive grammar**: the map is readable knowing only *strata + height + activity*; archetypes, ports, and utility colors add resolution but are never required to answer a question.
- **Boring-mode equivalence** (binding, from 06): every fact encoded visually is also a column/row in the indented tree.

## 9. Novel vs borrowed (honest ledger)

**Borrowed deliberately** (pre-trained meaning): Blueprint hue code + clock badge; Scratch hat/shape-encodes-composability; ISO pill/cylinder/display; UML ball-socket/folder-tab; APWA palette; cloud-on-top; CodeCity height/footprint; SimCity strata toggling; Okabe-Ito ceilings and redundancy rules.

**Confirmed novel** (no precedent found): the three-strata vertical semantics (sky=runtime boundary / surface=behavior / underground=static structure); function **archetype as building form** (all surveyed code cities encode only magnitude); the APWA→code semantic remapping (secrets=gas, logging=sewer, cache=reclaimed water); side-effects-as-exhaust and exported-API-as-street-port as composed conventions.

## 10. Open questions

- Component frameworks: is a React component archetype #4 only, or does a component-with-hooks render as a storefront with utility risers per hook?
- Closures/higher-order functions — courtyard sub-buildings, or not encoded at v1? (Lean: not encoded; tooltip only.)
- Archetype detection source: tree-sitter + type info suffices for pure/async/exported/generator; "pure" needs care (start with "provably side-effect-free within the file" and mark uncertainty honestly).
- Night mode = runtime view (lit windows, glowing roads) vs day mode = static view — one toggle for the static/dynamic divide?
- How much of the grammar survives the 2D minimap projection (badges don't — minimap shows strata + hue only)?
