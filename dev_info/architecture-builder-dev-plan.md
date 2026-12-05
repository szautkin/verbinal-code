# Architecture Builder (Blueprint Mode): review and phased dev plan

**Source:** the multi-page spec in [architecture-builder-plan/](architecture-builder-plan/README.md): the README,
pages 01–07 and the [sign-up sketch](architecture-builder-plan/sketch-signup-chain.jpg). Reviewed 2026-12-05.

**The spec's core bets stand, and this plan keeps them:**
- one canonical `architecture.json`;
- PSL as the stack-free output;
- no LLM inside the app; MCP does the agent work;
- the human and MCP do the same things;
- lint findings are warnings, so sketching stays fast;
- six built-in shapes, plus shapes defined in JSON.

**Where the spec must change before it is built:**
- **Three corrections change the design** (§2, R1–R3).
- **Fifteen more** are gaps, contradictions or sandbox problems (R4–R18).

The plan below builds the spec with those corrections, in phases. The order puts the riskiest unknowns first, and
each phase ends with something visible.

**Branch:** feat/scene-graph. Every commit leaves the suite green and is local only: nothing is pushed until the
GitHub Actions minutes are back. The pre-push gate is run by hand.

**Design rule (standing):** every UI decision cites Norman or an NN/g heuristic.
- Norman: signifiers, mapping, feedback, constraints.
- NN/g: #1 visibility of status, #3 user control, #4 consistency, #5 error prevention, #6 recognition rather than
  recall, #9 help users recover from errors.

Engineering follows The Pragmatic Programmer: DRY, orthogonality, tracer bullets, crash early, no broken windows.

---

## 1. What the code already has: the spec's reuse claims, checked

Every reuse claim was checked against the source. Most hold; a few hold differently from what the spec says, and the
difference changes the design.

| Spec says | In the code | What it means for the plan |
| :-- | :-- | :-- |
| Write through `RepoPaths.write(_:to:root:)` | ✓ `Shell/RepoPaths.swift:29`: a confined writer that refuses `..` and absolute paths | `BlueprintStore` and the compilers write through it. |
| Copy `CodeFlowStore`'s pattern | ✓ `MetaRepo/CodeFlowStore.swift`:<br>- `encode` writes sorted keys, no escaped slashes and a trailing `\n`;<br>- `list` returns `Entry(spec, problem)`, so a broken file is never just dropped. | `BlueprintStore` copies the pattern line for line. |
| `DependencyRuleSet` reused verbatim | ✓ `Core/DependencyRules.swift`:<br>- selectors: island id, `tag:<word>`, `kind:slab\|base`, `*`;<br>- the first matching rule decides;<br>- otherwise `defaultAllow` decides. | Rules judge **island** links, not blueprint nodes, so each node must be an island (R2).<br>The rules live in `overlay.dependencyRules` (`Core/SceneOverlay.swift:58`), and `set_dependency_rules` replaces all of them, so generated rules must merge with the person's own (R13).<br>Rules need bases mode (`MCP/DependencyActions.swift:15`). |
| `apply_changes` makes atomic batches | ✓ `MCP/BatchActions.swift`:<br>- every step is checked first;<br>- a failed step is rolled back through a `m.authoredState` snapshot;<br>- only view and layout-like classes can be batched. | Blueprint edits are atomic only if the graph is part of `AuthoredState` (`MCP/AgentProvenance.swift:18`). With it there, undo, provenance ("made by the assistant") and batch rollback all come free. |
| (not mentioned) | `MCP/ArchitectureRecipes.swift` already composes an architecture: slabs, then `set_island` (x, y, z, tags), then `set_dependency_rules`, in **one** `apply_changes` call | A blueprint is the same thing plus intent and contracts. The projection in R2 reuses this path, not a new one. |
| (not mentioned) | ✓ `Slab` (`Core/SceneOverlay.swift:269`):<br>- has `centerX/Z`, `radius`, `placed`, `colorHex`, a `rule` and `members`;<br>- **an empty slab still renders**. | A slab is a blueprint node's footprint before any code exists, and its rule binds `boundPaths` once code does (R2). |
| CodeFlow beaded arcs | ✓ `CodeFlowSpec.Step.focus` takes `slab:<name>`, and `Hop` has `from`, `to`, `label` and `color` (`App/CodeFlowState.swift:71-89`) | `FlowDeriver` emits steps on the node slabs and plays them with no new code. |
| Meshes in `Render/Geometry/` named `box`, `capped`… | `ShapeClass` in `Core/FunctionGlyph.swift`: `prism`, `panel`, `cappedPrism`, `cylinder`, `frustum`, `capsule`, `sphere`, `octahedron`, `icosahedron`, `cone`, `pyramid`, `torus`, `strata`, `spikedSphere`, `shard`, `octagon` | Zero new meshes, as claimed. The catalog maps two names: `box` → `prism` and `capped` → `cappedPrism`. |
| A ghost shader uses `ghostFactor` | The main instance pipeline is **opaque** (no blending).<br>`GPUInstance` is 112 bytes, with `flags` at byte offset 84: the low byte is the interaction state, bit `0x100` is "outside the spotlight", bit `0x200` is "folded".<br>(`Render/ShaderTypes.swift:33-45`, `Shaders.swift:53-56,238`) | Ghost rendering uses a flag bit, not a new field and not a transparent pass (R16). |
| Approval classes "Layout & islands", "New / overwrite spec files" | `MCP/ToolClass.swift` has `.layout`, `.newFiles`, `.overwriteCode` (resolved per call), `.projects` and `.removeNotesMarks`.<br>"New / overwrite spec files" **does not exist**. | `compile_blueprint` is `.newFiles`, resolved per call to an overwrite class, as `apply_edit` and `save_code_flow` already are. |
| Bundled `Resources/Shapes/*.json` | `Package.swift:27` copies only `AppIcon.icns` and `Sounds`. The Xcode target, pinned by `XcodeProjectTests`, would need the files added separately. | The built-in shapes are written in Swift (R14). |
| `~/.config/verbinal-code/shapes/` | The app is sandboxed (`native/VerbinalCode.entitlements`: user-selected read-write and app-scope bookmarks). `~/.config` is outside the container. | Global shapes go in the app's Application Support folder (R12). |
| `SystemGitRunner` runs `git init` and `commit` | It runs the installed git with `core.fsmonitor=false` and sets **no HOME** (`Git/GitRunner.swift`).<br>Sandboxed, git cannot read the person's `~/.gitconfig`, so there is no identity.<br>Git *writing* inside a folder granted through the Open panel is **still unproven** (sandbox memory, 2026-11-30). | Phase 0 spike; and the app never commits under an invented identity (R12). |
| Output follows the `szautkin/psl` grammar | The repo has `reference/grammar-summary.md`, which says it is "not a formal EBNF (that's on the roadmap)". There is no validator to run. | Golden files, plus a pinned keyword list (R11). |
| Okabe-Ito-safe hues | The six hex values are the Tailwind ones `ArchitectureRecipes` already uses, not Okabe-Ito. | Acceptable, because the silhouette carries the role redundantly. Drop the claim, or adopt the palette in `arc-dec/07` (§4, D10). |

---

## 2. Review findings

Ranked: design-changing first, then gaps, then sandbox, then delivery.

### Design-changing

**R1. One edge means two different things: data flow and dependency.**

The spec's `RuleDeriver` emits "A may depend on B" for every edge A → B and sets `defaultAllow = false`. The worked
example shows why that is wrong.
- **The wrong permission:** `account_store → route_dashboard` means the outcome flows to the router. Derived this way,
  it **allows the store to import the router**. Yet the same example's BuildPacket says "FORBIDDEN outgoing to …
  route_dashboard", and the store's own system prompt forbids it.
- **The false break:** with `defaultAllow = false`, the real direction (the router or orchestrator calls the store) is
  flagged as a break. That is a false positive, against the project's false-positive-free bar.

**Fix:** an edge carries a `kind`.
- **`call`:** A uses B's interface, so A may depend on B.
- **`flow`:** A hands its result onward. It grants no import either way; B reads A's output record from the contracts.
- **`feedback`:** a deliberate loop; see R6.

**The default comes from the tiers:**
- An edge to the same tier or a lower one is a `call` (entry → process, process → store, process → external).
- An edge to a higher tier is a `flow` (store → decision).

**Where rules come from:**
- **Layer rules:** from the catalog's `defaultDependencyRule`. A lower tier never depends on a higher one.
- **Node rules:** only `call` edges add them.

The example then comes out right:
- the router (or an orchestrator) importing the store is allowed;
- the store importing the router is a break.

**R2. A blueprint node should be a slab, not a new kind of scene object.**

The spec stores node `x, y, z` in `architecture.json`, invents `bp:` pick ids, and adds blueprint instances to
`BoardBuildRequest`. Page 06 also says that implemented nodes "bind their `boundPaths` files as a slab/footprint".
Take that seriously all the way.

**The node is projected as one slab:**
- id `slab:bp-<nodeId>`, named after the node;
- coloured by its archetype;
- tagged `[<nodeId>, <archetype tag>, blueprint]`;
- with the rule `under: boundPaths`;
- placed at its tier height.

**What comes free:**
- The ghost renders where islands render, because an empty slab already shows.
- Position, drag, `move_plate`, `set_island`, overlap avoidance and undo all work.
- Files that appear under `boundPaths` land on the slab by its rule. That is the convergence of page 06, with no new
  code.
- Rules match by `tag:<nodeId>`, with no new selector.
- CodeFlow plays `focus: slab:<name>` today.
- The name pill, the island card, selection and Center & Fit all apply, and so does the pass-4 card solver for the
  BlueprintCard.

**Who owns what:**
- `architecture.json` owns the meaning: intent, contracts, edges, `boundPaths`, the shape.
- The slab in the committable `overlay.json` owns **where** the node stands.
- One append-only field, `Slab.blueprintNode` (written only when set, so older layout files stay byte-identical, the
  same pattern as `placed`), marks a slab as projected: it is renamed, recoloured or deleted only through the
  blueprint.
- A node with no placed slab is auto-placed: x by topological rank, height by tier, z by branch lane. MCP agents never
  have to choose coordinates.

**The archetype silhouette (cone, cylinder, octahedron…)** renders as a ghost **shell** standing on the slab, at island
scale. When files land, it thins to an outline and the files become the solid. This keeps it from competing with the
function glyphs in the "Both" view; see R17.

**R3. The lifecycle status is stored, but most of it is derived data.**

`implemented` (bound files exist and parse) and `verified` (zero lint findings and zero rule breaks) are facts about
the repository. Stored, they go stale: an agent says "verified", then someone adds an illegal import.

**Fix:**
- **Stored:** only what cannot be derived: `building: Bool`, an agent's claim that it is working on the node.
- **Shown:** the state the verifier works out on every analysis: planned → building → implemented → verified.
- `update_blueprint_node(status:)` accepts only `planned` and `building`.
- `building` clears itself when the bound files appear.

This is DRY, and Norman: what the board shows is true.

### Gaps and contradictions

**R4. The MCP surface has no inverse edits.**

The spec's 13 tools miss these:
- **No tool to remove or update an edge.** BP-W06 asks for an edge label that no tool can then add.
- **No way to edit flows.**
- **No way to edit the project's summary or global invariants after init.**

The UI will need every one of these, and parity requires the MCP side too.
- **Add:** `update_blueprint_edge`, `remove_blueprint_edge`, and `update_blueprint` (project meta and flows).
- **Drop:** `lint_blueprint`, because its output is part of `get_blueprint` and of every edit's answer (DRY).

That makes 15 tools in all (§5, Phase 3).

**R5. Flow membership is undefined.**

`flows[]` appears in the JSON but is not in the Swift types, and nothing says which nodes belong to which flow.

**Define:** a flow is `{id, name, trigger, entry: <nodeId>}`.
- Its steps are the nodes reachable from `entry`, in topological order with id order breaking ties.
- No per-flow node lists to keep in step (DRY).

**R6. The cycle marker does not exist.**

BP-E04 exempts a "STATE MACHINE / feedback marker", but `BlueprintEdge` has no such field.

**Fix:** use `kind: "feedback"` (R1). It is left out of the topological order, and drawn and compiled as a loop.

**R7. The worked example fails its own linter.**

- **The decision has no outgoing edges.** `route_dashboard` is a decision with zero, so BP-W03 fires. Yet Phase 1's
  definition of done demands "zero false positives on the valid Sign-Up chain".
- **Define a decision's branches** as its named outgoing edges plus its `states` taken as terminal outcomes. It must
  have two or more.
- **The heights disagree.** The entry stands at y = 12 in the example but on the top tier in the table.
- **Use the recipes' heights.** Use 0 / 10 / 20, the tiers the recipes and walk-throughs already use.

Fix the fixture before it becomes the golden file.

**R8. The compiler cannot derive the names the example prints.**

`contracts.psl` shows names that are nowhere in the data model:
- `INTERFACE AccessValidator.validate(…)`;
- `AccountRepository.createAccount(…)`;
- the records `ValidatedIdentity` and `AccountCreationOutcome`.

`EXPORTS` also lists `DashboardRouter` and two records that are never defined.

**Fix:**
- **An optional `exports: {interface, operation}` per node.** When it is absent, it defaults deterministically:
  PascalCase(id) plus the archetype's noun (store → `Repository`, process → `Service`, …), and camelCase(id) for the
  operation.
- **Every edge's `payloadType` becomes a `RECORD`.** Its fields come from the source node's `outputs`. With no outputs
  it is a stub (`-- fields to be specified`), which also raises a warning (BP-W08).

**R9. Numbered module files churn.**

With `spec/modules/03-account-store.psl`, inserting one node renames every file after it: noisy diffs, and a stale
`pslSpecPath` in packets already handed out.

**Fix:**
- **One file per node, named by id:** `spec/modules/account_store.psl`.
- **Order lives elsewhere:** in `IMPLEMENTATION_PLAN.md` and `get_build_plan`.
- **One slug style:** the node ids as written (snake_case), for flows too.

**R10. Stale and hand-edited outputs.**

The spec says "detect dirty hand-edits via content hash" but does not say where the hash lives. It also never removes
the file of a deleted node.

**Fix: the header carries the hash of the body.** `-- GENERATED FROM .verbinal-code/architecture.json · sha256:<12 hex>`.
- **A hand-edited file is protected.** A mismatch means a hand edit, so that file is not overwritten, and the answer
  names it. `overwrite: true` replaces it anyway.
- **Stale files are removed.** A file whose header is valid but which the compiler no longer produces is deleted.
- **Other files are left alone.** A file without a valid header is never touched.

The check is self-contained: no manifest file.

**R11. The example's PSL drifts from the grammar.** Measured against `reference/grammar-summary.md`:
- **ENTITY:** fields take `[column: …, nullable]`. The example writes `[primary_key]` and puts an `INVARIANT` inside
  the ENTITY.
- **QUERY:** the grammar's form is `QUERY name(params) -> Type:` followed by a body. The example adds `END QUERY` and
  DbC clauses.
- **SERVICE `REQUIRES:` means *dependencies* in PSL, not preconditions.** Emitting DbC `REQUIRES` at service level
  would be misread.
  - DbC clauses go on `FUNCTION` and `QUERY`.
  - Service dependencies come from the `call` edges.

With no formal grammar, the tests are:
- **a pinned copy of `reference/keyword-inventory.md`:** every block opener and closer the compiler emits must be in
  it;
- **golden files the person reviews once.**

### Sandbox and App Store

**R12. Creating a project from MCP does not work as written in the sandbox.**
- **(a) Location.** `init_architecture_project {path}` cannot create a folder at an arbitrary path.
  - Its approval opens a **Save panel** with the name and location filled in; the panel's grant is the access.
  - The unsandboxed dev build takes the path directly.
- **(b) Global shapes.** They go in the app's Application Support folder, not `~/.config`. `list_shape_catalog`
  answers with each shape's folder.
- **(c) No invented identity.** The app never commits under an identity it made up. The spec's fallback,
  `blueprint@verbinal.local`, would be the author of every first commit in the store build, and would then be pushed
  to GitHub.
  - **Init and stage, but don't commit:** run `git init -b main` and stage the files.
  - **Commit only when `git config user.email` resolves.** Otherwise answer "staged, commit when ready".
- **(d) Spike first.** Git *writing* inside a granted folder is unproven, so it is a Phase 0 spike.

**R13. Generated rules must not clobber the person's rules, or break an existing repository.**

`set_dependency_rules` replaces the whole set. And `defaultAllow = false` turns every island outside the blueprint
into a break; that is exactly the "add a feature to an existing repository" case the README promises.

**Fix:**
- **Merge.** Generated rules are marked (`why` starts with `Blueprint:`), go first, and are replaced only as a block.
- **Scope.** They name `tag:` selectors of blueprint nodes only, so the person's default is never changed.

### Delivery

**R14. Built-in shapes as resources means two build systems.**

SwiftPM copies only listed resources, and the Xcode target is pinned by tests.

**Fix:**
- **Built-ins:** written as Swift values, one source.
- **Custom shapes:** the JSON format is for these.
- **One format for agents:** `list_shape_catalog` emits the built-ins in that same JSON.
- **No drift:** a test round-trips every built-in through the JSON format.

**R15. An empty project has never been a target.**

The code has `files.isEmpty` guards in many places, for example the call graph (`AppModel.swift:1518`) and sizing
(`BoardScene.swift:583`), but no test loads a repository with zero source files. A new architecture project has
exactly that: zero files and a handful of empty slabs.
- **Check:** the board builds, Center & Fit frames the slabs, and nothing says "no repository".
- **When:** a Phase 0 spike, because everything visible rests on it.

**R16. Ghost rendering with no transparent pass.**

**Ghost = flag bit `0x400`**, with three effects in the existing opaque pass:
- an ordered-dither discard (screen-door translucency);
- a strong Fresnel rim, which reuses the selection rim;
- for "building", a pulse driven by `params0.x` (time), which honours Reduce Motion.

**Why:**
- no sorting and no new pipeline;
- SSAO, shadows and picking stay consistent;
- the instance stride stays 112.

The bloom of the existing emissive gives the rim its glow against the sky. That answers the spec's "muddy ghosts"
risk.

**R17. The six-silhouette ceiling in the "Both" view.**

CodeWorld already spends silhouettes on function glyphs. Blueprint shapes must read as a different layer:
- **Island-scale shells, never glyph-scale solids** (R2).
- **Fading as code arrives:** the key's Ghost / Building / Built / Verified rows say so.

**R18. The spec's Phase 1 is horizontal, not a tracer bullet.**

It builds every compiler before anything shows, yet the compilers are pure functions with little risk.

**The real unknowns:**
- git in the sandbox;
- the empty board;
- the ghost look;
- a node as a slab.

**Fix:** prove these first (Phase 0), then a thin slice from JSON to ghosts on the board (Phase 2), then widen.

---

## 3. The corrected data model (deltas against page 03)

```swift
struct BlueprintGraph: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var project: BlueprintProjectMeta
    var nodes: [BlueprintNode] = []
    var edges: [BlueprintEdge] = []
    var flows: [BlueprintFlow] = []            // R5
}
struct BlueprintNode {                          // as page 03, except:
    // no `position`: where it stands is its slab's (R2)
    // no `status`: replaced by `building` (R3)
    var building = false
    var exports: BlueprintExports?              // R8, defaulted deterministically
}
struct BlueprintEdge {                          // as page 03, plus:
    var kind: Kind?                             // R1/R6; nil = by tiers (call down or level, flow up)
    enum Kind: String, Codable { case call, flow, feedback }
}
struct BlueprintFlow: Codable, Equatable, Sendable { var id, name, trigger, entry: String }   // R5
struct BlueprintExports: Codable, Equatable, Sendable { var interface: String?; var operation: String? }
enum BlueprintLifecycle { case planned, building, implemented, verified }   // derived only, never stored (R3)
```

The decode is tolerant: only `id`, `shapeID` and `name` are required, and unknown keys are reported, never dropped
silently. This is the `CodeFlowSpec.problems` pattern.

---

## 4. Decisions taken in this plan

Each decision can be overruled; each says where it bites.

| # | Decision | Why | Overrule cost |
| :-: | :-- | :-- | :-- |
| D1 | Node = projected slab; position in `overlay.json` | R2: reuses the whole island stack | High: blueprint objects get their own scene path, picking, card and convergence |
| D2 | Edge `kind` (`call` / `flow` / `feedback`), defaulted by tiers | R1: correct rules, no false breaks | — (without it the rules are wrong) |
| D3 | Store `building` only; lifecycle derived | R3: DRY, nothing stale | Low |
| D4 | Module files named by id, no order prefix | R9 | Low |
| D5 | Built-in shapes in Swift | R14 | Low: resources in two build systems |
| D6 | Generated header carries a body hash | R10 | Low |
| D7 | Init through a Save panel; stage, and commit only with a real identity | R12 | Product call: the person may prefer the spec's fallback identity |
| D8 | Generated rules marked and merged, scoped to blueprint tags | R13 | — |
| D9 | `lint_blueprint` dropped; three tools added (15 total) | R4 | Low |
| D10 | Keep the recipes' Tailwind hues for the six roles; drop "Okabe-Ito" | Consistent with the board today; silhouette is the redundant cue | Low |
| D11 | Tiers 0 / 10 / 20, matching the recipes and walk-throughs | R7 | Low |

---

## 5. Phases

Every phase:
- ends green, with one always-green commit per item and local commits only;
- is checked against the parity suite (`InteractionMatrixTests`, `UIMCPParityTests`) and `docs/agent-ui-parity.md`
  for every new tool or control.

**How the spec's phases map onto these:**
- spec 1 → Phases 1 and 4;
- spec 2 → Phases 2 and 3;
- spec 3 → Phase 5;
- spec 4 → Phase 6.

### Phase 0: spikes for the four unknowns

Each spike either ships a fix or writes a finding into §7.

| # | Spike | How | Done when |
| :-- | :-- | :-- | :-- |
| 0.1 | Git writes in the sandbox | On the signed `.app`, with a repo folder in the container's `Data/tmp` and `--args --repo` (the trick from the sandbox memory), run `init -b main`, `add` and `commit`, with and without an identity. Read denials with `/usr/bin/log show`. | We know which of init, add and commit work sandboxed, and D7 is confirmed or changed. |
| 0.2 | The empty board | Load a repository with zero source files and four placed empty slabs on three tiers. `capture_view`, then Center & Fit, the first-run text and the island cards. | It renders, fits and explains itself. Every early return that blanks it is fixed, with tests. |
| 0.3 | The ghost look | Flag `0x400`: dither, rim and pulse on one archetype shell standing on a slab. Run `RenderSnapshotTests` on the GPU, plus the hero shot. | A ghost reads clearly against the sky and against solid islands, at home zoom and close up. The person signs off the look. |
| 0.4 | Node as slab | Build the sign-up chain by hand as four slabs with `ArchitectureRecipes`-style steps (slabs, `set_island`, tags), then add files under one slab's folder. | The files land on the slab, and the walk-through `focus: slab:` frames it. This proves R2 before any model code exists. |

### Phase 1: model, catalog, store and linter (headless)

- **`Core/BlueprintModel.swift`:** the types of §3, with a tolerant decode and `problems(in:)`.
- **`Core/ShapeCatalog.swift`:**
  - the six built-ins as Swift values, each carrying the spec's system prompts verbatim;
  - a JSON loader for the project's `.verbinal-code/shapes/` and the app's Application Support folder;
  - precedence order: built-in, then global, then project;
  - broken files listed with their problem;
  - geometry names mapped onto `ShapeClass`.
- **`MetaRepo/BlueprintStore.swift`:** the `CodeFlowStore` pattern, `RepoPaths.write`, `Entry(graph, problem)`.
- **`Analysis/BlueprintLinter.swift`:**
  - errors BP-E01–E04 and warnings BP-W01–W07, with R7's decision rule and R6's feedback exemption;
  - a new warning, BP-W08 (R8);
  - every finding carries a suggestion.
- **`AuthoredState.blueprint`:** undo, provenance and batch rollback for free; `entityKeys` gains `bp:<id>`.
- **Fixture:** `Tests/Fixtures/blueprint-signup.json`, the corrected sign-up chain (R7).

**Tests:**
- the catalog loads, overrides in order, and surfaces problems;
- every built-in round-trips through the JSON format;
- the store encodes byte-deterministically, and a broken file surfaces its problem;
- each lint rule fires once on a crafted graph, and **zero** fire on the fixture;
- the linter takes under 1 ms on a 200-node graph.

### Phase 2: the tracer bullet, from JSON to ghosts on the board

- **`App/BlueprintProjection.swift`:** graph to slabs, by the D1 projection rules.
  - **Unplaced nodes:** placed by rank, tier and lane.
  - **Re-running it:** it is idempotent, and it only touches slabs it owns (`blueprintNode` set).
- **The shells:** each node's archetype shell rendered as a ghost on its slab (the look from 0.3).
- **The edges:** arcs drawn by the existing `EdgePass` hop path, labelled with the edge label.
  - `call` arcs are solid.
  - `flow` arcs are beaded.
  - `feedback` arcs are dashed.
- **Load:** a repository with `.verbinal-code/architecture.json` shows its blueprint. The watcher reloads on an edit
  outside the app.
- **MCP:**
  - `get_blueprint` (read): the graph plus diagnostics;
  - `add_blueprint_node` and `connect_blueprint_nodes` (layout): both can be batched;
  - every answer carries the live lint summary.

**Done when:**
- An MCP script builds the four-node chain in **one** `apply_changes` call.
- One undo takes it all back.
- `capture_view` shows four ghosts on three tiers with labelled arcs.

### Phase 3: the complete MCP authoring surface

- **The tools:**
  - nodes: `update_blueprint_node` and `remove_blueprint_node`;
  - edges: `update_blueprint_edge` and `remove_blueprint_edge`;
  - project and flows: `update_blueprint`;
  - shapes: `list_shape_catalog` and `register_shape_type`.
- **Classes:**
  - remove is `.removeNotesMarks`, resolved per call to "the assistant's own";
  - `register_shape_type` is `.newFiles`, since it writes into the repository.
- **Validation:** each edit checks shape ids, edge ends, `boundPaths` (relative paths inside the repository) and port
  names.
- **A cycle answers with the loop it would close,** and suggests `kind: feedback`.
- **The parity rows and the `docs/agent-ui-parity.md` rows** are added for all of these.

**Done when:**
- Every field of the model is reachable by a tool.
- A test builds the same chain through two different tool orders and gets byte-identical `architecture.json` (the
  page-01 symmetry test, MCP side).

### Phase 4: compilers, rules, walk-through and build packets

- **`Analysis/PSLCompiler.swift`:**
  - writes `spec/interfaces/contracts.psl`, `spec/modules/<id>.psl` and `spec/flows/<flow>.psl`;
  - follows the grammar (R11);
  - uses R8's names.
- **`Analysis/PlanCompiler.swift`:**
  - `ARCHITECTURE.md`: 5W+1H, a Mermaid chain, the shape table, the invariants and the rules;
  - `IMPLEMENTATION_PLAN.md`: in topological order, one section per node, each with its role, intent, interfaces and
    contract checklist.
- **BuildPlan and BuildPacket:** pure functions of the graph, the catalog and the node id. The acceptance tests are
  derived:
  - `ENSURES` becomes a check;
  - `THROWS` becomes "raises X when …";
  - `INVARIANT` becomes a property;
  - each forbidden dependency becomes "imports nothing from …".
- **`RuleDeriver`:** R1 and R13.
- **`FlowDeriver`:** builds a `CodeFlowSpec` over the node slabs and saves it through `CodeFlowStore`.
- **`compile_blueprint`:**
  - its class is `.newFiles`, resolved per call to overwrite;
  - it refuses while any BP-E finding stands, and lists them;
  - it applies R10's hash header and stale-file removal;
  - its options are `generateCodeFlow` and `updateDependencyRules`.
- **`get_build_plan` and `get_build_packet`** (read).

**Tests:**
- golden files for the sign-up chain, which the person reviews once;
- compiling twice gives zero diff;
- inserting a node changes only the new file and its neighbours (R9);
- a hand-edited file is refused, and a removed node's file is deleted (R10);
- the pinned keyword check (R11);
- rules: the router importing the store is allowed, and the store importing the router is flagged (R1);
- the person's own rules survive a recompile (R13).

**Done when:** the spec's Phase 2 end-to-end test passes:
- init a temporary project;
- build the chain in one batch;
- compile, then `get_build_plan` and `get_build_packet("account_store")`;
- every file matches its golden copy.

### Phase 5: new project and the human authoring UI

- **File ▸ New Architecture Project…** opens a sheet:
  - fields: name, location (panel), one-line purpose, and a starter (Blank or Sign-up example);
  - it creates the project through `GitInit`, as Phase 0.1 decides.
- **`init_architecture_project`:** class `.projects`; its approval opens the Save panel (R12).
- **The Shape Dock** sits at the bottom of the board.
  - **Layout:** it gives way to the walk-through bar and the Center & Fit reserve.
  - **Contents:** the six shapes with labels, then the custom shapes, then `+ Custom`, then `Compile` with a lint
    badge.
  - **Placing:** click places a shape right of the selection and opens its card; drag places it where it is dropped.
  - **For the pointer:** every control is pointable.
  - Grounded in NN/g #6: recognition, not recall.
- **Wiring:** click an out-port bead, then a target. The edge label is asked for inline. There are no hidden gestures
  (Norman: signifiers).
  - **Esc cancels.**
  - **An invalid target** (a cycle, or the node itself) refuses visibly (NN/g #5).
- **The BlueprintCard** reuses `PlacedCard`, `CardPlacement` (the pass-4 solver: bounds, chrome, own island) and the
  island card's chrome. It has these sections:
  - a header: glyph, name, status pill, PSL chips;
  - **What to build**, always open;
  - Contracts, collapsed;
  - Role prompt, collapsed: read-only, plus a per-node override;
  - a live PSL preview;
  - a footer: Open .psl, Compile, Connect →, Delete;
  - this node's lint lines, each clickable to its fix (NN/g #9).
- **The HUD pill:** `Blueprint · 4 shapes · 0/4 built · ⚠ 1 gap ⌄`, beside the selection and git pills. Its list flies
  to a node and opens its card (NN/g #1). It is registered with `uiPresented` and `pointable` like the pass-4 pills.
- **The key:** Ghost, Building, Built and Verified rows.
- **The view toggle:** Blueprint | Code | Both.
- **The starter cue:** shown on an empty blueprint, and dismissible.

**Done when:**
- The pointer harness exercises it: dock, place, wire, card, compile, with no synthesized keystrokes.
- The card is checked at the four corners with the `check_cards` logic.
- The `capture_view` review is done.
- The UI-side symmetry test passes: building by the UI equals building by MCP.

### Phase 6: convergence and verification

- **`Analysis/BlueprintVerifier.swift`** runs in the existing analysis and watch cycle.
  - **Per node:** are the bound files present and parsed, and does the node's island have any rule breaks?
  - **It derives the lifecycle** (R3) and clears `building` when the files land.
- **`verify_blueprint`** (read): the nodes not yet implemented, the bound-file coverage, and rule breaks named by file
  pair.
- **The card:** live file counts, tests present, rule breaks, and "Play as walk-through".

**Done when:** the spec's Phase 4 scenario passes in a temporary repository.
- Files written for `entry_signup` and `validate_access` turn those two solid.
- An illegal import from `account_store` to `entry_signup` lights red.
- `verify_blueprint` names the file pair.

### Phase 7: QA pass and docs

- **A fresh-domain run, with the first-run trick:**
  - the five-second test of page 01: role, direction, ghost or solid, gaps;
  - a new project from nothing to compile, by hand and by an agent.
- **Docs:**
  - `docs/agent-ui-parity.md`;
  - a Blueprint page;
  - an agent recipe: build from packets, in plan order.
- **Video:** a Blueprint chapter for the tour script.

---

## 6. Risks

| Risk | Mitigation |
| :-- | :-- |
| Git cannot write in a granted folder (0.1) | The project still opens: the files are written and the card says to run `git init` (spec 05 §4 already allows this). |
| Ghosts read as noise next to real islands | 0.3 needs the person's sign-off, and the Blueprint \| Code \| Both toggle stays. |
| Projected slabs collide with the person's own slabs or bases | `blueprintNode` marks ownership. Auto-placement keeps clear of placed islands, as `set_island` already does. |
| The PSL grammar changes upstream | The keyword list is pinned to a commit, and a bump is a reviewed change to the golden files. |
| Over-specification slows sketching | Only BP-E findings block a compile; everything else is a calm warning (the spec's own mitigation, kept). |
| Adding 15 tools makes the catalog harder to search | One "Blueprint" group in `list_apps` and `man`. Every answer names the next useful tool. |

## 7. Status

Each phase's commits, measurements and deviations are recorded here as they land.

### Phase 0: done (2026-12-05)

**0.1 Git writes in the sandbox: they work.**
- **The probe:** a throwaway app, ad-hoc signed with `app-sandbox` and `user-selected.read-write` and confirmed
  sandboxed (its home was its container). It ran the installed git, found the same way `SystemGitRunner` finds it.
- **What worked:** `init -b main`, writing a file, `add` and `commit`, both in its container's `tmp` and in a folder
  granted by Launch Services (`open -a Probe.app <folder>`, the same kind of grant the Open panel gives).
- **Identity:** inside the sandbox, `git config user.email` is unset, because HOME is the container, and passing the
  real HOME did not change that.
  - **Git then invents an identity.** The commit still succeeded, authored `Serhii Zautkin <szautkin@<host>.local>`:
    git guessed a name and address from the system.
  - (This Mac has no global git config, so reading a real `~/.gitconfig` from the sandbox stays untested.)
- **D7, refined:**
  - `GitInit` commits with `-c user.useConfigOnly=true`, so git never invents an identity.
  - When that fails for want of one, the files stay staged and the answer says "staged — commit when ready".
- **Leftover:** the probe left an empty container (`~/Library/Containers/dev.local.verbinal-gitprobe`, which
  containermanagerd protects). It is harmless and can be deleted in Finder.

**0.2 The empty board: it works, with one bug fixed.**
- **What works:** a repository with zero files and four slabs, set up as one `apply_changes` batch.
  - It lays the four out as four islands and nothing else.
  - They stand at heights 20 / 10 / 0 / 10, and none collide.
  - Each has a plate footprint and draws its plate.
  - `EmptyProjectBoardTests`.
- **Bug found:** an **empty slab stood on the water whatever height it was set to.**
  - **Cause:** `BoardScene` takes a plate's height from its files (`memberFileElevations` only lifts files), and an
    empty slab has none. `islandGeometry` reported the height while the render ignored it.
  - **Fix:** `SlabZone.lift` (the slab's own height). `BoardScene` uses it when no file gives one.
  - **Not in this spike:** the live first-run text on a real empty folder. That is checked in Phase 2's capture.

**0.3 The ghost look: done.**
- **Flag `0x400` (ghost)** in the scene shader:
  - a 4×4 Bayer screen-door on the faces, solid at the silhouette;
  - the role's colour, glowing at the rim;
  - dropped from the shadow and SSAO depth passes, so a planned part casts no shadow and darkens nothing.
- **Flag `0x800` (building)** adds a slow breath.
- **What did not change:** the instance stride (112), the pipelines, picking.
- **The render:** `RenderSnapshotTests.testBlueprintGhostsOffscreen` renders the sign-up chain as ghosts and as solids:
  - `/tmp/verbinal-blueprint-ghosts.png`;
  - `/tmp/verbinal-blueprint-ghosts-solid.png`;
  - 12,458 pixels differ.
- **The judgement:** the four silhouettes read clearly against the sky at overview distance, each on its tier.

**0.4 A node as a slab: it works.**
- **Files arrive:** files that appear later under a slab's folder land on that slab, and a file outside every part
  stays off.
- **Walk-throughs:** one focuses empty slabs by `slab:<name>`, with a hop between two of them.
- R2 holds without any new scene path.

**Suite:** 1,287 tests, 0 failures.

### Phase 1: done (2026-12-05)

**What was built** (headless; nothing on screen yet):
- **`Core/BlueprintModel.swift`:** the graph of §3, with a part's `building` flag, a wire's `kind`, a flow's `entry`
  and a part's `exports`.
  - **Tolerant decode:** only a part's `id`, `shapeID` and `name` are required, and a wire's `from` and `to`.
  - **Compact encode:** a key is written only when it says something.
  - **Checking a file:** `problems(in:)` reports a misspelt key (it names the valid ones) and an unknown `kind`.
  - **Order and flows:** `topologicalOrder()` is Kahn's algorithm with ties broken by id. It names the loop when
    there is one, and leaves feedback wires out. `steps(of:)` gives a flow's parts in that order.
  - **Records:** `recordFields(of:)` is R8's rule for the fields a wire's record has.
  - **Undo names:** `describe(before:after:)` names a change for Undo: Add Part, Connect a → b, Edit “…”.
- **`Core/ShapeCatalog.swift`:** the six built-in roles, written in Swift with the spec's prompts verbatim.
  - **What each role carries:** tiers 20 / 10 / 0 / 10 / 20 / 20, ports, a lint policy and `neverDependsOn`. The
    last is drawn from each prompt's MUST NOT lines; for example, a store never depends on an entry or a view.
  - **Loading:** from the app's support folder, then from `.verbinal-code/shapes/`. A later file replaces an earlier
    one with the same id.
  - **Broken files** stay listed with their problem and are never used.
  - **Geometry names** map onto the renderer's meshes.
  - **`kind(of:in:)`** decides a wire's default kind from the tiers (R1).
- **`MetaRepo/BlueprintStore.swift`:** the `CodeFlowStore` pattern. It writes byte-deterministically (no write when
  the bytes are already there), and a broken file loads as `Entry(problem:)`.
- **`Analysis/BlueprintLinter.swift`:** errors BP-E01–E04 and warnings BP-W01–W09.
  - BP-W08 is a record with no fields (R8).
  - BP-W09 is a call that its source's role forbids (R1).
  - Every finding carries a suggestion.
  - Parts and wires are indexed once per lint.
- **`AppModel.blueprint`** is part of `AuthoredState`, so undo, redo, history names, an assistant's take-back,
  provenance (`bp:<id>`) and a batch's rollback all cover it.
- **The fixture:** `Tests/VerbinalCodeTests/Fixtures/blueprint/signup.json`, the corrected sign-up chain.
  - **R7:** the decision's three `states` count as its outcomes, and no part has a position.
  - **R8:** `validate_access` and `account_store` declare their `outputs`.
  - The test target excludes `Fixtures`, which is read by path from the source tree.

**Measurements:** linting 200 parts takes 1.38 ms in a debug build, down from 17 ms before the parts and wires were
indexed.

**Side fix:** `MenuTargets.list` read `NSApp.mainMenu` in a default argument, which is evaluated off the main actor.
That gave four warnings whenever the file recompiled. It now reads the menu inside the function.

**Tests:** `BlueprintModelTests` (11).
- The fixture is clean and round-trips.
- Order, kinds, flows and records.
- Each lint rule fires where it should.
- The catalog's precedence and its broken files.
- The store's determinism and its problems.
- Ids made from names.
- Undo and history names.

Suite: 1,298 tests, 0 failures.

### Phase 2: done (2026-12-05) — the tracer bullet, from JSON to ghosts on the board

**What was built:**
- **`App/BlueprintProjection.swift`:** a pure function, (blueprint, catalog, overlay) → overlay. Each part becomes a
  slab, `slab:bp-<id>`, with these properties:
  - **What it carries:** the part's name, its role's colour, a caption naming the role (“△ Entry”), the tags
    `[<id>, bp-<role>, blueprint]` and the rule `under: boundPaths`.
  - **Where it stands:** on its role's tier.
  - **Ownership:** the new append-only field `Slab.blueprintNode` marks it as projected.
  - **Placement:** a new part goes right of the rightmost part already planned; several new at once go in build
    order. Its slab gets radius 7, so the silhouette reads from overview. A part is placed only when its slab is
    new: where the person puts it stays theirs.
  - **Removal:** removing a part removes its slab and everything the overlay kept for that island.
- **`App/BlueprintController.swift`:**
  - **`applyBlueprint`:** the graph, then its slabs, then the file. It is one change and one undo.
  - **The `blueprint` observer:** rebuilds the board and writes the file. It never writes while loading, so a
    hand-formatted file stays as written. A blueprint undone whole removes its file, but only while the file still
    holds exactly what the app wrote.
  - **`loadBlueprintFromRepo`:** runs on load, after the overlay. The repository watcher adopts a teammate's edit;
    our own write reads back equal. A broken file is reported, and the board keeps the blueprint it had.
  - **The shape catalog** is cached per repository and reloaded when `.verbinal-code/shapes/` changes.
- **The ghosts:**
  - **`BoardScene.emitBlueprintShells`:** a planned part whose slab holds no code yet gets its role's silhouette on
    its plate, flagged ghost (`0x400`), plus building (`0x800`) when claimed. It picks as its island (`.base`), so
    a click opens the island card and a drag carries it.
  - **`Renderer.keepBits`:** `writeFlag` rewrote the whole flags word, so hovering a ghost would have turned it
    solid. Each pick's persistent bits now survive every state write.
- **The wires:** drawn through the walk-through hop path: an arc, beads running the way the data goes, and a label
  pill “→ SignupRequest”.
  - A `call` wire is in its source's colour.
  - A `flow` wire is paler.
  - A `feedback` wire is dashed (`FlowHopPath.dashed`).
- **The MCP tools:** `get_blueprint` (read), and `add_blueprint_node` and `connect_blueprint_nodes` (Layout &
  islands; they can be batched).
  - **Checked first:** an unknown role, a bad or taken id, a misspelt contracts key, a non-relative bound path, an
    unknown part (with “did you mean”), a duplicate wire, a bad kind.
  - **A wire that would close a loop** is refused unless it is `kind: feedback`.
  - **Every answer** carries the lint line.
  - **Discoverability:** a new “Blueprint” area in `list_apps`, rows in `docs/agent-ui-parity.md`, and the tool
    classes.

**Live check:** the app was run on a fresh git repository whose only file is a project-only `architecture.json`
(what Phase 5's New Architecture Project will write).
- One `apply_changes` built the sign-up chain: four ghosts on three tiers (cone, box, cylinder, octahedron) with
  three labelled arcs ([capture](architecture-builder-plan/captures/phase2-signup-chain-live.png)).
- `list_islands` showed the four parts with their tags, heights 20 / 10 / 0 / 10, and 0 files.
- `get_blueprint` reported `lint: clean`, and the file was written.

**Finding:** a completely empty repository still says “Nothing to show yet”.
- That is right: git lists nothing, so there is nothing to open.
- A repository with only `.verbinal-code/architecture.json` opens, because git lists untracked files.
- So the way in is the new-project flow (Phase 5) that writes the file first, not a change to the loader.

**Tests:** `BlueprintBoardTests` (7):
- one batch makes the parts, their tiers, tags, colours, rules and the file, and one undo takes it all back (redo
  brings it back);
- a placed part is kept, and projecting again changes nothing;
- a removed part takes its slab;
- a ghost stands only while there is no code;
- a hovered or selected ghost stays a ghost (GPU);
- the file loads, is watched and is never rewritten by a load;
- every refusal says why;
- `get_blueprint` reports what is there.

Suite: 1,305 tests, 0 failures.

### Phase 3: done (2026-12-05) — the complete MCP authoring surface

**The tools** (15 in all, with Phase 2's three):
- **`update_blueprint_node`:**
  - **What it changes:** name, role, intent, `customSystemPrompt` (`""` clears it), `boundPaths`, `exports` (null
    clears them), and `building` / `status`.
  - **Contracts are patched by section:** the sections given replace those sections and leave the rest.
  - **`status` takes only `planned` and `building`.** `implemented` and `verified` are refused with the reason
    (R3: worked out from the repository).
  - **The id stays.** The specs, the slab and the wires name it.
- **`remove_blueprint_node`:** the part, its slab, its wires and any flow it started. It is one change, and one undo
  brings all of it back.
- **`update_blueprint_edge`:** label, payload, error and cancel policy, ports, kind (`""` reverts to the tiers).
  - **Naming a wire:** by id, or by from and to (refused, with the ids, when two wires share both ends).
  - **Loops:** un-marking a loop's feedback wire is refused, with the loop named.
- **`remove_blueprint_edge`:** one wire.
- **`update_blueprint`:** the project's name, summary, invariants and stack notes, and its flows (validated, and the
  list replaces). It starts a blueprint when there is none.
- **`list_shape_catalog`:** every role with its full system prompt, its source, and the problem of each broken
  file.
- **`register_shape_type`:**
  - **Checking:** unknown keys are refused by name, and the shape is checked like any catalog file.
  - **Project scope** writes `.verbinal-code/shapes/<id>.json`; **global** writes into the app's own shapes folder.
    The catalog reloads and the parts re-project.
- **Classes:**
  - the updates are Layout & islands;
  - the removals are removals; removing an assistant's own part is “take back what an assistant made” (`bp:<id>`);
  - `register_shape_type` is New files, or Overwrite for an existing project shape, or Settings for global.
- **Docs:** every tool is in the parity doc's Blueprint rows.

**Deviation: canonical order.** Parts, wires and flows are kept and written in id order (`BlueprintGraph.canonical`)
so that the same blueprint built in any order is the same file (spec 01's symmetry). The build order is still worked
out from the wires. Phase 1 and 2 tests that read insertion order now read the build order.

**Tests:** `BlueprintAuthoringTests` (8):
- **Every field reachable:** the whole sign-up fixture is rebuilt through the tools alone, equal to the fixture,
  and the fields it leaves out are set by updates.
- **Symmetry:** the same blueprint built in reverse order, one call at a time, with a part made bare and filled in
  after, is byte-identical.
- Patching a part section by section, and the refusals.
- Removal and its one-step undo.
- Wires: naming, ambiguity, loops.
- Flows.
- The catalog, and registering a role (new, overwrite, global).
- Removing an assistant's own part.

Suite: 1,313 tests, 0 failures.

### Phase 4: done (2026-12-05) — compilers, rules, walk-throughs and build packets

**What was built:**
- **`Analysis/PSLCompiler.swift`:**
  - **The names (R8):** `BlueprintNames` derives every name the same way every time.
    - A part's `exports` wins.
    - Otherwise the id's subject (a trailing role word dropped) plus the role's noun: `account_store` →
      `AccountRepository` and entity `Account`.
    - A parameter is named after its type: `SignupRequest` → `request`.
  - **`BlueprintCompileContext`:** a part's roles, its wires' kinds, its records (R8's field rule), and its
    signature.
    - **Two orders:** the flow order (entry first), and the build order (foundation first: a call's target before
      its caller, a flow's source before its consumer).
  - **The files:** `contracts.psl` (records, a decision's outcome enum, an interface per invoked part), and
    `modules/<id>.psl` with each role in its own PSL:
    - **entry:** FUNCTION, with a DETAIL that calls on;
    - **process:** SERVICE, where `REQUIRES:` is its dependencies (R11) and the DbC clauses sit on its FUNCTION;
    - **external:** EXTERNAL SERVICE;
    - **store:** ENTITY (PRIMARY KEY, attributes in brackets, INDEX) plus REPOSITORY / QUERY `…:` (no END QUERY);
    - **decision:** FUNCTION with a MATCH over its branches and states;
    - **view:** COMPONENT, with a phase enum (loading, empty, success, error) and a HANDLER per wire out;
    - plus an EXCEPTION per error, and the part's invariants.
  - **Flows:** `flows/<flow>.psl` has TRIGGER, numbered STEPS, an ERROR AT per error (a wire's policy only where
    the part declares none, so nothing repeats), CANCEL AT, and the global invariants.
- **`Analysis/PlanCompiler.swift`:**
  - **`ARCHITECTURE.md`:** 5W+1H, the chain as a Mermaid diagram (a shape per role; calls solid, flows dotted,
    feedback ↺), the parts table, the invariants, and the dependency rules in words.
  - **`IMPLEMENTATION_PLAN.md`:** contracts first, then each part in build order, with spec, role, intent, what it
    offers and uses, where its code goes, and a “done when” checklist.
  - **The build packet** (spec 04 §5's shape) and the build plan, both pure: there are no cache files.
- **`Analysis/BlueprintDerivers.swift`:**
  - **`RuleDeriver` (R1/R13):**
    - each role's MUST NOT, between the roles used, is forbidden;
    - a call allows caller → callee; a flow allows consumer → source;
    - anything else between two parts is forbidden ("not on the chain");
    - all over slab tags, marked `Blueprint:`, first, and replaced as a block. The person's rules and default are
      kept.
  - **`FlowDeriver`:** a walk-through per named flow, with a step per part framed on its slab, the wire to the
    next part as a hop, and `links: flowOnly`.
- **`MetaRepo/SpecFiles.swift` (R10):** each file's header carries the hash of its body.
  - **Hand edits:** a file edited by hand is kept unless `overwrite: true`.
  - **Stale files:** the compiler's own files it no longer makes are removed, but only while unedited.
  - **Other files:** a file without the header is never touched.
  - There is no manifest.
- **The tools:**
  - **`compile_blueprint`:** refused on BP-E findings. It writes the specs, puts the rules on the board and saves
    the walk-throughs, and answers with what was written, unchanged, removed and kept. Its class is New files the
    first time, then Overwrite.
  - **`get_build_plan` and `get_build_packet`:** read.

**The PSL check (R11):** `Fixtures/psl/` holds the PSL repository's keyword inventory and grammar summary, pinned to
commit `2f4c5e8`. Every line the compiler writes, for all six roles, leads with a keyword those name.

**Golden files** (`Fixtures/blueprint/golden/`): the sign-up chain's eight spec files and the `account_store`
packet. They were reviewed, and the review fixed three things:
- the router's interface returned `Nothing` while its module returned an outcome enum (the enum now lives in the
  contracts, and both use it);
- the flow listed each error twice;
- the rules read “a entry”.

**Tests:** `PSLCompilerTests` (8).
- **Goldens and purity:** the golden files, and compiling as a pure function (the order parts were added in
  changes nothing).
- **The two orders.**
- **R9:** a new part rewrites only its own file, its neighbour's, the contracts, the flow and the two docs. The
  other modules are byte-identical.
- **R10:** hand edits, stale files, and files that aren't the compiler's.
- **R11:** keywords.
- **R1/R13:** rule verdicts: router → store allowed; store → router, process → entry and entry → store break; the
  person's rule and default kept; idempotent.
- **End to end:** compile → recompile (0 written) → plan → packet → play the saved walk-through (steps framed on
  `slab:bp-…`). A loop the blueprint didn't mark refuses the compile (BP-E04).

Suite: 1,321 tests, 0 failures.

### Phase 5: done (2026-12-05) — a new project and authoring by hand

**A new project:**
- **`Git/GitInit.swift`:** creates the folder (it must be new or empty), then:
  - writes `.gitignore`, the blueprint, `.verbinal-code/shapes/.gitkeep`, and a committable `overlay.json` that skips
    `spec/` from the board (see the finding below; it also makes part positions shared from the first minute, R2);
  - compiles the first specs, so `spec/` is the compiler's;
  - runs `git init -b main` and `add -A`, then commits with `user.useConfigOnly=true`. Without an identity the files
    stay staged and the answer says so (Phase 0.1). Without git, it is a plain folder, and that is said too.
- **`BlueprintExamples.signup`:** the starter. A test keeps it equal to the fixture.
- **File ▸ New Architecture Project… (⇧⌘N):** a small window (name, purpose, blank or the sign-up example), then the
  system's Save panel for where. In the sandbox, the panel's grant is the access, and the bookmark is kept like an
  opened folder's.
- **`init_architecture_project`:** class Open or switch projects. The Save panel is used in the sandbox; the
  development build creates at `path`.

**Authoring on the board.** Every edit goes through the tool an assistant calls.
- **The dock:** bottom-centre, and part of the board's chrome, so cards and Center & Fit keep off it.
  - **Roles:** the six roles and the project's, each with glyph, name and summary on hover. Clicking one adds a
    part and opens its card.
  - **Layer:** Blueprint · Both · Code. Code alone hides the ghosts and wires; the plan alone hides every island
    that isn't a part.
  - **Compile:** with the lint's count and colour.
- **The part's card:** the island card's place and chrome (`PlacedCard`, the pass-4 solver), with:
  - name, status, role and PSL chips;
  - What to build (always open);
  - Contracts, as one-entry-per-line forms (`BlueprintCardText`, round-trip tested);
  - Role discipline, with the prompt and a box for this part;
  - the PSL;
  - the part's gaps;
  - Connect →, Open .psl, Delete.
  - Each field is saved when the person leaves it: one undo step, and no half-typed word reaches the specs.
- **Wiring:** Connect →, then a click on the next part.
  - The mode is said in a banner with Cancel (Esc). A click on anything else stops it.
  - The new wire asks what travels on it.
- **The Blueprint pill:** “Blueprint · 4 parts · 0 with code · ✓”. Its list shows the gaps (each with its
  suggestion) and the parts; a row opens that part's card.
- **The key:** a ghost row, a breathing-ghost row, and a wire row (call, result, loop).
- **The starter cue:** on an empty blueprint, it says what to do first, with “Load the sign-up example”.

**Findings fixed on the way:**
- **Compiled specs showed as code islands.** The compiled `spec/` showed on the board as islands of `.psl` and
  `.md`, crowding the parts.
  - Now `spec/` is skipped at project creation and when a blueprint starts in a repository.
  - It is skipped through the existing skip mechanism, which is reversible in the Bases panel.
  - A `spec/` folder of the person's own is left alone.
- **Pre-existing, from pass 4: Center & Fit could frame into a phantom corner.**
  - **Symptom:** `boardFrame`, reported by a SwiftUI geometry callback inside the split view, kept the window's
    first layout (480 × 400 at (−190, −98)) after the window grew. The fit then framed the parts into the top
    corner, under the status column.
  - **Fix:** `liveBoardFrame` reads the board's frame from its live view (AppKit), falling back to the reported
    frame.
  - **Diagnostic:** `get_current_view.fit` now reports the free band, the chrome, both frames and the shown box, so
    where a fit lands is explained.

**Live check (the real app, MCP only, no synthesized input), all six pass:**
- `init_architecture_project` creates and opens the project with its blueprint on the board.
- The dock's roles, layer and Compile are pointable.
- The Blueprint pill opens its list.
- Every part's card lands whole, on screen, and clear of the chrome, the dock included.
- Compile works from the app.
- Captures: [the project with the dock](architecture-builder-plan/captures/phase5-project-dock.png), and
  [a part's card](architecture-builder-plan/captures/phase5-part-card.png).
- On the first runs, macOS's accessibility service was not answering (the screen was locked), so the UI-target
  checks waited for the person's screen.

**Deviation: drawn ports and drag-and-drop placement are deferred.** There are no 3-D port beads and no drag from the
dock to a spot on the board.
- **Instead:** wiring is Connect → then a click, said in the banner (a visible mode, no hidden gesture). A part is
  placed right of the chain, then moved like any island.
- **Why:** both deferred items need a new picking or drop path, and the click flow already covers the job.

**Tests:**
- `BlueprintUITests` (9):
  - a new project, with a fake git for both commit outcomes and with real git;
  - the spec/ skip, and its exception;
  - the example equals the fixture;
  - the tool;
  - by hand = by tool, byte for byte: the dock, the card's updates, Connect → and a click, the label;
  - the card's text forms;
  - the layer toggle, the key, the dock as chrome;
  - the dock and the card rendered offscreen.
- `CenterFitTests` adds the live-frame test.

Suite: 1,331 tests, 0 failures.

### Phase 6: done (2026-12-05) — convergence and verification

**What was built:**
- **`Analysis/BlueprintVerifier.swift`:** pure convergence check over the live repository — per-part lifecycle
  (`planned` · `building` · `implemented` · `verified`), live file count, test count (`isTestFile` across Swift,
  TS/JS, Python, Go, Rust, Java and C# — counting both colocated tests on the slab and external tests referencing
  the part's files), lint gaps on the part or its wires, and broken dependency rules with `from → to` file pairs.
  - Once `files > 0`, derived code state supersedes `building` (R3: never fake done or stuck building).
- **`App/BlueprintController.swift` & `App/AppModel.swift`:**
  - `blueprintStates` memoized per `sceneVersion` (feeds the card, the pill, `blueprintShellsForBuild` and
    `verify_blueprint`).
  - `clearLandedBlueprintBuilding()` runs at the end of live analysis and file-watcher updates (never during History
    time-travel), clearing `building` both in memory and in `.verbinal-code/architecture.json` once code lands on a
    part's slab.
  - `playBlueprintWalkThrough(through:)` plays the first flow passing through the part, falling back to
    `FlowDeriver.wholeChain`.
- **`MCP/BlueprintActions.swift` (`verify_blueprint`):** read tool reporting per-part lifecycle, `files`, `tests`,
  `gaps`, `boundPaths` (or `unbound` reminder), broken dependency rules by file pair, overall summary, and a reminder
  when the blueprint's rules haven't been compiled onto the board yet.
- **`Shell/BlueprintViews.swift`:**
  - `BlueprintPill` shows `built` count and `⛔︎ N broken rules` (red tint on errors or rule breaks).
  - `BlueprintCard` shows live file count + test count (`no tests yet` when unverified by tests), red rule-break rows
    naming the offending file pair, and a **Play** button (`blueprintCard.play`).

**Tests:** `BlueprintConvergenceTests` (4):
- End-to-end Phase 6 convergence scenario in a temporary repository: compiled Sign-Up chain → mark `entry_signup`
  `building` → write real Swift files for `entry_signup`, `validate_access` and `Tests/SignupTests.swift` → both
  turn solid, `building` clears on disk and in memory, `tests == 1`, both `verified`, `account_store` &
  `route_dashboard` remain ghosts → write illegal call from `account_store` to `entry_signup` → rule verdict
  `.breaks` (lights red), involved parts drop to `implemented`, and `verify_blueprint` names
  `src/store/AccountRepo.swift → src/entry/SignupForm.swift`.
- `isTestFile` conventions (and non-test false-positive guards like `contest.swift` and `spec/modules/*.psl`).
- `playBlueprintWalkThrough` (named flow and `wholeChain` fallback).
- `verify_blueprint` reminders for unbound parts and uncompiled rules.

### Phase 7: docs & parity done (2026-12-05)

- **`docs/blueprint.md`:** full Blueprint Mode reference (starting a project, the 6 roles & custom `.verbinal-code/shapes/*.json`, authoring & lifecycle convergence, the **Agent Recipe: Building from Packets in Plan Order**, and the **~60s Blueprint Video Tour Chapter**).
- **`docs/agent-ui-parity.md`:** updated Blueprint rows for `verify_blueprint` (lifecycles, file & test counts, broken rules) and the card's **Play** button.
- **Remaining live check:** launch the rebuilt GUI app for the fresh-domain 5-second visual QA pass (`capture_view`) once built outside the sandbox.

Suite: 1,335 tests (all 41 Blueprint tests + every parity/matrix/compiler/UI test passing; 2 sandbox-restricted tests — clipboard & Unix socket — require unsandboxed `swift test` to run).
