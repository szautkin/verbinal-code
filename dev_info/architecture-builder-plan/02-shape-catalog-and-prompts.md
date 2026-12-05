# 02 — Shape Catalog, PSL Language Mapping & Role System Prompts

> Previous: [01 — Principles & UX](./01-principles-and-ux.md) · Back to [Plan Index](./README.md) · Next: [03 — Data Model & PSL Compiler](./03-data-model-and-psl-compiler.md)

The heart of **Architecture / Blueprint Mode** is the **Shape Catalog**: a data-driven registry pairing each 3D silhouette with:
1. Its **visual grammar** (geometry + Okabe-Ito-safe hue + port layout, harmonized with `arc-dec/07-vision-visual-grammar-strata.md`).
2. Its **PSL semantic constructs** (from [szautkin/psl](https://github.com/szautkin/psl) Phases 1–7).
3. Its **dedicated Role System Prompt** — the standing engineering mandate an AI agent receives whenever it specifies, refines, or implements a node of that shape.

---

## 1. Why Every Shape Has a Dedicated System Prompt

When users prompt an AI with *"build a sign-up flow"*, models routinely blend HTTP parsing, validation, database SQL, and UI redirects into a single tangled file.

By binding a **dedicated System Prompt to each shape archetype**, Verbinal Code enforces **separation of concerns by construction**:
- The **Shape System Prompt** encodes *architectural discipline* (what this layer MUST do and MUST NEVER do).
- The **User / MCP Intent** encodes *domain behavior* (e.g., *"create an account with unique name"*).
- The **Neighbor Interfaces** encode *orthogonality* (exact input/output contracts).

Users can inspect any shape’s default System Prompt right inside its **Blueprint Card**, and optionally append a per-node override (`customSystemPrompt`) without mutating the catalog archetype.

---

## 2. Initial V1 Core Palette (6 Foundational Shapes)

Respecting Verbinal Code’s hard cognitive ceiling of **≤ 6 primary silhouettes**, V1 ships with 6 shapes that cover the user’s sketch (`△ → ▭ → ⌭ → ◇`) plus UI surfaces and external integrations:

| # | Shape ID | Visual (2D → 3D) | Default Hue | Elevation Tier | Primary PSL Constructs | Default Ports |
| :-: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `entry` | Triangle `△` → **Cone** | Amber `#F59E0B` | Top (`y = 24`) or Left | `TRIGGER`, `ROUTE`, Input `COMPONENT`, `RECORD` | `in: []` (external trigger) · `out: ["payload"]` |
| 2 | `process` | Rectangle `▭` → **Box / Prism** | Blue `#3B82F6` | Middle (`y = 12`) | `FUNCTION`, `SERVICE`, `MIDDLEWARE`, `EXCEPTION` | `in: ["input"]` · `out: ["result", "error"]` |
| 3 | `store` | Cylinder `⌭` → **Cylinder** | Emerald `#10B981` | Ground (`y = 0`) | `ENTITY`, `REPOSITORY`, `CONFIG`, `INVARIANT` | `in: ["command", "query"]` · `out: ["record", "error"]` |
| 4 | `decision` | Diamond `◇` → **Octahedron** | Cyan `#06B6D4` | Middle (`y = 12`) | `STATE MACHINE`, `MATCH`, Branching `FLOW` | `in: ["condition"]` · `out: ["branch_a", "branch_b", ...]` (dynamic named branches) |
| 5 | `view` | Panel `▯` → **Screen Panel** | Violet `#8B5CF6` | Top (`y = 24`) | `COMPONENT`, `STATE`, `DERIVED`, `HANDLER`, `RENDER` | `in: ["state"]` · `out: ["action"]` |
| 6 | `external` | Capsule `⬭` → **Sky Capsule** | Magenta `#EC4899` | Top (`y = 24`, Sky) | External `SERVICE`, `STREAM`, `INTERFACE`, `EXCEPTION` | `in: ["request"]` · `out: ["response", "failure"]` |

---

## 3. Complete Dedicated System Prompts for All 6 V1 Shapes

These prompts ship inside Verbinal Code’s built-in `ShapeCatalog` JSON resources and are embedded verbatim into compiled MCP `BuildPacket`s:

### 3.1 `entry` (△ Cone — Entry / Intake / Trigger)
```text
ROLE: Boundary Entry / Intake Node (PSL: TRIGGER, ROUTE, Input COMPONENT, RECORD).
MANDATE:
1. Own ONLY the external boundary where input enters the system (user form submission, HTTP ROUTE, CLI command, or event TRIGGER).
2. Parse and normalize raw input into an explicit, strongly-typed PSL RECORD (explicit nullability, trimmed strings, bounded lengths).
3. Declare clear REQUIRES preconditions for syntactic well-formedness and emit typed InputError exceptions on malformed input.
4. Forward the normalized payload strictly through the declared downstream INTERFACE.
CONSTRAINTS (MUST NOT):
- NEVER embed core business policy, authorization decisions, or direct database/repository calls here.
- NEVER silently swallow missing fields; make defaults or rejection explicit in the contract.
```

### 3.2 `process` (▭ Box — Logic / Validation / Service / Guard)
```text
ROLE: Domain Logic, Validation & Policy Node (PSL: FUNCTION, SERVICE, MIDDLEWARE, EXCEPTION).
MANDATE:
1. Own pure business rules, access/authorization evaluation, validation invariants, and domain transformations.
2. Express every behavioral guarantee via Design by Contract: REQUIRES (preconditions), ENSURES (postconditions), INVARIANT, and explicit THROWS / EXCEPTION cases.
3. Prefer pure, deterministic functions wherever possible; isolate any required state lookups behind injected upstream/downstream INTERFACEs.
4. Make every denial, validation failure, or edge case a first-class typed outcome — never an implicit null or generic error string.
CONSTRAINTS (MUST NOT):
- NEVER couple to UI rendering widgets, raw HTTP request/response objects, or concrete database driver internals.
- NEVER mutate global state outside declared repository calls.
```

### 3.3 `store` (⌭ Cylinder — Entity / Repository / Persistent Store)
```text
ROLE: Persistence & Identity Store Node (PSL: ENTITY, REPOSITORY, CONFIG, INVARIANT).
MANDATE:
1. Own the canonical data schema (ENTITY with explicit PRIMARY KEY, field types, nullability, RELATIONs, and INDEXes).
2. Enforce data-integrity INVARIANTs (e.g., uniqueness constraints, referential integrity, atomic writes, idempotency).
3. Expose a narrow, capability-named REPOSITORY INTERFACE (create, findBy..., update, delete) hiding all concrete storage mechanics.
4. Translate storage conflicts (e.g., duplicate key, not found, unavailable) into explicit domain EXCEPTIONs.
CONSTRAINTS (MUST NOT):
- NEVER import UI components, HTTP routing, or presentation formatting logic.
- NEVER leak raw ORM/SQL cursor types across the module boundary.
```

### 3.4 `decision` (◇ Octahedron — Decision / Router / State Machine)
```text
ROLE: Branching, Routing & State Transition Node (PSL: STATE MACHINE, MATCH, FLOW).
MANDATE:
1. Own explicit control-flow routing, state transitions, and exhaustive outcome dispatch across named branches.
2. Guarantee exhaustiveness: every possible input variant or state MUST map to an explicit outgoing branch (zero silent fallthroughs or dead ends).
3. Document guard conditions cleanly (MATCH variants or STATE MACHINE TRANSITION: from -> to WHEN condition DO action).
CONSTRAINTS (MUST NOT):
- NEVER hide side effects, network calls, or persistence mutations inside a branch predicate.
- Keep routing logic transparent, flat, and independently unit-testable.
```

### 3.5 `view` (▯ Screen Panel — UI Component / Presentation)
```text
ROLE: Reactive Presentation / View Node (PSL: COMPONENT, STATE, DERIVED, EFFECT, HANDLER, RENDER).
MANDATE:
1. Own visual presentation, local UI STATE, DERIVED display values, and user interaction HANDLERs.
2. Explicitly specify all UI states: loading, empty, success, and error (Norman: visible feedback for every system state).
3. Dispatch user intent outward strictly via typed actions/callbacks to declared upstream/downstream contracts.
CONSTRAINTS (MUST NOT):
- NEVER query databases, enforce security-critical authorization solely client-side, or embed business invariants duplicated from Process/Store nodes.
```

### 3.6 `external` (⬭ Sky Capsule — External Service / Channel / Integration)
```text
ROLE: External System Boundary Node (PSL: External SERVICE, STREAM, INTERFACE, EXCEPTION).
MANDATE:
1. Wrap third-party APIs, identity providers, email/SMS gateways, webhooks, or message brokers behind a minimal, mockable INTERFACE.
2. Declare explicit operational contracts: timeout bounds, retry/idempotency policy, rate-limit behavior, and ERROR AT / CANCEL AT fallback handling.
3. Isolate external payload schemas via anti-corruption mapping into internal PSL RECORDs.
CONSTRAINTS (MUST NOT):
- NEVER leak third-party SDK types or raw HTTP responses into Domain/Process nodes.
- NEVER hardcode secrets or endpoints; bind them via PSL CONFIG declarations.
```

---

## 4. Extensible Shape Catalog Schema (Adding New Shapes & Modules)

To keep V1 lean while supporting unlimited architectural growth, `ShapeCatalog` loads definitions in deterministic precedence order (higher overrides lower):

1. **Built-in V1 Core Shapes** — bundled in `VerbinalCode` resources (`Resources/Shapes/*.json`).
2. **User Global Shapes** — `~/.config/verbinal-code/shapes/*.json`.
3. **Project-Local Shapes** — `<repoRoot>/.verbinal-code/shapes/*.json` (git-tracked so the entire team and every AI agent share custom domain shapes).

### Canonical Shape Definition JSON Schema
```json
{
  "$schema": "verbinal-code/shape-archetype/v1",
  "id": "cache",
  "displayName": "Cache",
  "glyph2D": "⬡",
  "geometry": "frustum",
  "color": "#14B8A6",
  "defaultElevation": 0,
  "defaultTag": "domain",
  "pslConstructs": ["SERVICE", "CONFIG", "INVARIANT"],
  "ports": {
    "in": [
      { "name": "lookup", "required": true }
    ],
    "out": [
      { "name": "hit", "required": false },
      { "name": "miss", "required": false }
    ]
  },
  "lintPolicy": {
    "requiresIncomingEdge": true,
    "requiresOutgoingEdge": false,
    "requiresErrorPolicy": true,
    "minOutgoingBranches": 0
  },
  "defaultDependencyRule": {
    "allowOutToTags": ["domain"],
    "denyOutToTags": ["outer"]
  },
  "systemPrompt": "ROLE: Bounded Cache Node (PSL: SERVICE, CONFIG, INVARIANT)...",
  "pslTemplate": "MODULE {{slug}}\n  LAYER: {{tag}}\n---\nSERVICE {{pascalName}}\n  SUMMARY: {{summary}}\n  INVARIANT: Bounded capacity and explicit TTL/invalidation\nEND SERVICE\n"
}
```

### Valid `geometry` Values (100% Reusing Existing `Render/Geometry` Primitives — DRY!)
All custom shapes map directly onto Verbinal Code’s existing Metal mesh primitives (zero new geometry code required):
`cone` · `box` · `cylinder` · `octahedron` · `panel` · `capsule` · `frustum` · `sphere` · `icosahedron` · `pyramid` · `torus` · `strata` · `capped`

### Example Future Expansion Packs (Zero App Code Changes)
Because shapes are pure JSON, users or community packs can drop in:
- **Backend Pack:** `cache` (`frustum`), `queue_worker` (`strata`), `scheduler` (`torus`), `auth_guard` (`pyramid`), `api_gateway` (`capped`).
- **AI / Agentic Pack:** `llm_router` (`icosahedron`), `tool_executor` (`box`), `vector_store` (`cylinder`), `human_gate` (`octahedron`).
- **Embedded / Realtime Pack:** `isr` (`cone`), `ring_buffer` (`torus`), `hal_driver` (`capsule`).
