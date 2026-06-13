# Types & the Underground: Foundations, Bedrock, Utilities

> Part of [README.md](README.md). Grammar: [../07 §5](../07-vision-visual-grammar-strata.md) (APWA utility code), applied to TypeScript.

## 1. Types and interfaces — the foundations

| Element | Visual | Detection |
|---|---|---|
| **`interface` / `type`** | **Grey foundation slab.** Every building whose signature uses the type *stands on* its slab; a widely-used type is a large plate with many buildings on it — type centrality is literally load-bearing area. | TS declarations + usage from the symbol index |
| **`extends` / intersection** | Slab **layering**: derived slabs poured on top of base slabs; deep hierarchies = visibly deep foundations (engineering smell intuition for free). | type relationships (LSP typeHierarchy) |
| **Generics** | Slab with **adjustable formwork** marking; instantiations are tooltip facts, not geometry. | — |
| **`enum` / union of literals** | **Blue constant tank** (APWA potable water) sitting on its own small slab — it is both a type and a value. | declarations |
| **Type-only imports** (`import type`) | **Grey conduit** (foundation tie), distinct from orange runtime wiring — the build-time/runtime split visible underground: erased at compile time, so it never carries runtime "flow". | import kind from TS |
| **`any` / `@ts-ignore` zones** | **Unmarked ground**: buildings standing on dirt, no slab. A district with much unmarked ground is visibly unfounded — type-coverage as terrain quality. | TS diagnostics / type coverage |

## 2. The shared bedrock — the monorepo's deepest layer

- **Shared packages** (`packages/shared`: DTOs, zod schemas, constants) form **bedrock plates spanning under both cities** ([README](README.md)). The `User` DTO slab carries React storefronts *and* Express controllers *and* (via the mirror rule below) the Mongoose schema.
- **The three-way contract** — this stack's central data-shape story, rendered as one structure:
  - `zod` schema (runtime validation) + TS type (`z.infer`) + Mongoose schema (persistence) for the same entity = **one slab with three emblems**, with the zod emblem also appearing on the **inspection arch** at Express gates ([03 §2](03-express-city.md)) and the schema emblem under the warehouse ([04](04-mongoose-data.md)).
  - **Drift between the three = a cracked slab** (field-level diff), pinged per the alarm budget. This is the bug class TS monorepos fear most — API and DB drifting from the shared type — made into geology.
- A type change is a **ground tremor**: every building on the slab highlights, across both cities — the blast radius of a DTO edit, before the agent merges it ([../06](06-problem-definition-living-software-map.md) conflict lead time).

## 3. Utility lines for this stack (APWA mapping applied)

| Line | APWA color | This stack, concretely |
|---|---|---|
| **Imports/exports** | Orange | ES module wiring, bundled along streets; **barrel files = junction boxes** (an `index.ts` re-export hub is a literal junction box — opening it shows the re-export chain, the [03/05](../03-research-tech-stack.md) resolution trace) |
| **Framework/runtime** | Red | `react`, `react-dom`, `express`, `mongoose`, Node builtins — trunk **power mains** from beyond the city limits; everything draws from them; their version is stamped on the main |
| **Constants/static data** | Blue | `constants.ts`, route-path constants, enum tanks; piped to consumers |
| **Config/env/secrets** | Yellow | `process.env`, `.env`, config modules — **gas lines**: `JWT_SECRET`, `MONGO_URI` are yellow lines whose *consumers are enumerable at a glance* (a secret tapped by 14 buildings is a visible risk); an env var read but never defined = a yellow line ending in dirt |
| **Logging/telemetry** | Green | winston/pino/console, analytics SDKs — **drains**: which buildings drain what, and where it outfalls (to a sky anchor: Datadog, etc.) |
| **Caches/memoized** | Purple | React Query cache reservoir, `useMemo` cisterns (badge-scale), Redis if added (Redis = a sky anchor *and* a purple main — it's an external cache) |
| **Planned/unresolved** | White | unresolved imports, `// TODO: extract` markers |
| **Experimental** | Pink | feature-flagged wiring (`flags.ts` consumers) |

- **node_modules** are **other settlements beyond the horizon**, reached only by underground mains; a package's main enters at the city limits with its name/version plaque. Direct deep-imports into a package's internals (`lodash/internal/x`) = an **unauthorized tunnel** — visible smell.
- **Circular imports** = a **loop in the orange network**, highlighted (the madge/dep-cruiser check, now a geographic fact).

## 4. Navigating underground

- X-ray toggle per [../07 §7](../07-vision-visual-grammar-strata.md): surface ghosts, lines saturate; one more level down reaches **bedrock view** (shared types only — effectively the contract map of the monorepo).
- Per-line walk: click a building's socket → follow its riser → conduit → junction boxes → trunk main → the owning package plaque. That walk *is* `pnpm why` + the exports-map resolution trace.
- **Underground minimap layer** shows line density only — congested orange under a district = high coupling, the refactor signal.

## Boring mode

Type inventory with dependents count; shared-package contract table (type ↔ zod ↔ Mongoose drift report); env var consumer table; import graph queries (cycles, deep-imports, unused).

## Open questions

- Foundation rendering at scale: slabs for *every* type is too much — render slabs only for types above a dependents threshold (DOI-style), others on demand.
- Declaration merging / module augmentation: patched slab visual? (Tooltip-only at v1.)
- Path aliases (`@/lib`): cosmetic street naming — resolve fully underground, alias shown on the conduit label.
