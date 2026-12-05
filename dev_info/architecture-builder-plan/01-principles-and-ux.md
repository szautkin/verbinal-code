# 01 — Design Principles & Human-Centered UX

> Back to [Plan Index](./README.md) · Next: [02 — Shape Catalog & Prompts](./02-shape-catalog-and-prompts.md)

Every feature in **Architecture / Blueprint Mode** must satisfy two complementary disciplines: **Don Norman’s Design Principles** (so humans understand and operate the visual system effortlessly without reading a manual) and **The Pragmatic Programmer** (so the underlying artifacts and implementation stay clean, maintainable, and trustworthy as systems grow).

---

## 1. Don Norman’s 7 Principles Applied to Blueprint Mode

Verbinal Code already invokes Norman in its own codebase (see `CodeFlowStore.swift`: *"an error you can see is one you can fix"*). Architecture Mode elevates all seven principles into explicit UX requirements:

### 1.1 Discoverability
- **Zero blank-void paralysis:** Opening a newly initialized Architecture Project never drops the user into an empty grey screen with no clue what to do. A quiet, dismissible **starter canvas cue** shows the 6-shape **Shape Dock** at the bottom with 1-line micro-labels (`△ Entry`, `▭ Process`, `⌭ Store`, `◇ Decision`, `▯ View`, `⬭ External`, `+ Custom`) and an optional *"Load Sign-Up Example"* button.
- **Hover-to-learn everywhere:** Hovering any shape in the dock or on the 3D canvas displays its role title, PSL construct badge, and one-sentence mandate. No secret keybindings are required to discover core operations.

### 1.2 Affordances & Signifiers
- **Shape silhouette = architectural role** (redundant with hue, honoring colorblind-safe Okabe-Ito discipline from `arc-dec/07-vision-visual-grammar-strata.md`).
- **Explicit port signifiers on every 3D shape:**
  - **Left/incoming rim socket** (recessed ring): signals *"connect upstream data here."*
  - **Right/outgoing rim port** (protruding glowing bead): signals *"drag or click from here to wire downstream."*
  - **Diamond (`◇ decision`) multi-ports:** separate labeled branch outlets (e.g., `granted` green port, `denied` red port) physically signifying branching outcomes.
- **Material & opacity signify lifecycle state** (never decorative):
  - **Translucent holographic wireframe ("Ghost")** = `planned` (specification only, no bound code yet).
  - **Pulsing wireframe + construction shimmer** = `in_progress` (an AI agent or human is actively building files for this node).
  - **Solid tinted geometry rising inside the footprint** = `implemented` (bound source files exist and are parsed by `Analyzer`).
  - **Solid + crisp check crest / clean links** = `verified` (bound files + zero `BlueprintLinter` issues + zero `DependencyRuleSet` violations).

### 1.3 Natural Mappings
- **Spatial axis mapping:**
  - **X-axis (Left → Right):** Temporal / data-flow progression (`Entry → Validate → Store → Decision → View`).
  - **Y-axis (Elevation):** Architectural layer elevation (Ground `y = 0` = Domain/Store, Mid `y = 12` = Process/Controller, Top `y = 24` = Entry/View/External), reusing Verbinal Code’s existing `set_island` elevation tiers and `KEY`.
- **Direct 1-to-1 panel synchronization:** Clicking a 3D shape opens its **Blueprint Card** right beside it (with clamped viewport bounds per `QA4-04`) AND selects its compiled `spec/modules/<node>.psl` file in the right-hand `Code` tab. Editing the intent box immediately updates the live PSL preview.

### 1.4 Conceptual Model
- Users never need to understand compilers, ASTs, or MCP schemas to use Architecture Mode. Their mental model is three intuitive concepts:
  1. **A Shape** = a specialist teammate with a fixed engineering discipline (*System Prompt*) and a clear job (*What to Build*).
  2. **A Wire** = a contract (*what data travels from A to B, and what happens if it fails*).
  3. **The Blueprint** = a living contract in Git that any AI agent can read and build against — and watch solidify into real 3D code.

### 1.5 Feedback
- **Immediate visual response (< 100 ms):** Placing a shape animates a crisp settle; wiring `A → B` immediately pulses a directional preview bead along the arc; typing intent updates the live PSL preview and lint status pill without blocking the UI.
- **Visible, non-blocking diagnostics:** Missing contracts or dangling ports appear as calm amber pills (`2 spec gaps ⌄`) rather than modal error popups. Clicking the pill flies directly to the affected shape.
- **No silent disappearance:** Just like `CodeFlowStore.list()`, malformed custom shape JSON files in `.verbinal-code/shapes/` remain listed in the Shape Catalog with an inline red problem summary so the user can fix them immediately.

### 1.6 Constraints (Forcing Functions Against Weak Specs)
Good architecture tools prevent ambiguity *before* an agent writes a single line of code:
- **Structural constraints:**
  - Every `FLOW` warns if it has no `entry` trigger node.
  - Every `decision` (`◇`) node requires at least 2 named outgoing branches (or 1 branch + an explicit terminal outcome) before passing `lint_blueprint` cleanly.
  - Every fallible edge (`process`, `store`, `external`) prompts for an explicit `errorPolicy` (`ERROR AT step N`) so unhappy paths are never forgotten.
- **Architectural constraints:**
  - Edges in the blueprint automatically synthesize a `DependencyRuleSet` (e.g., `entry` may call `process`, `process` may call `store`, `store` must **never** depend on `entry` or `view`).

### 1.7 Error Tolerance & Reversibility
- **Every authoring step is undoable** (single undo transaction per drag, connect, edit, or MCP batch).
- **Non-destructive compilation:** Compiling `architecture.json` writes exclusively into `spec/` (with a clear `// GENERATED FROM .verbinal-code/architecture.json — DO NOT HAND-EDIT` header on derived files, while preserving optional user-authored notes in dedicated sections or in `architecture.json`).
- **Git safety net:** Because the project initializes Git on creation, every architectural revision is diffable, branchable, and reversible with standard `git`.

---

## 2. The Pragmatic Programmer Tenets Baked Into the Plan

| Pragmatic Tenet | How It Governs Our Design & Implementation |
| :--- | :--- |
| **DRY (Don’t Repeat Yourself)** | **Rule 1 (Data):** `.verbinal-code/architecture.json` is the single source of truth. `spec/*.psl`, `spec/ARCHITECTURE.md`, `spec/IMPLEMENTATION_PLAN.md`, `DependencyRuleSet`, `CodeFlowSpec`, and MCP `BuildPacket`s are pure deterministic projections of it. **Rule 2 (Code):** Reuse Verbinal Code’s existing `BoardScene`, `Shaders`, `EdgePass`, `CodeFlowStore`, `DependencyRuleSet`, `RepoPaths`, `SystemGitRunner`, and `MCPServer` — zero duplicate infrastructure. |
| **Orthogonality** | Shapes are strictly decoupled units. Each shape owns ONE PSL responsibility and interacts with neighbors solely via compiled `INTERFACE` contracts. Changing a `store` node’s internal schema notes never breaks an `entry` node unless the connecting `INTERFACE` changes — and when it does, `BlueprintLinter` flags the exact downstream consumer. |
| **Design by Contract (DbC)** | Every shape node carries structured `REQUIRES` (preconditions), `ENSURES` (postconditions), `INVARIANT` (always-true guarantees), and `THROWS` / `ERROR AT` failure contracts. Agents later implement against explicit contracts rather than guessing from prose. |
| **Tracer Bullets** | Phase 1 builds a complete end-to-end vertical pipeline (`GitInit` → `ShapeCatalog` → `BlueprintModel` → `BlueprintLinter` → `PSLCompiler` → `PlanCompiler`) fully covered by unit tests *before* investing in Metal ghost shaders or drag-and-drop UI. Every phase leaves a working, testable artifact. |
| **Plain Text Power** | `architecture.json`, custom shape JSONs, `.psl` specs, `ARCHITECTURE.md`, and `IMPLEMENTATION_PLAN.md` are all UTF-8, byte-deterministic (`sortedKeys`, trailing newline, no escaped slashes — matching `CodeFlowStore.encode`) plain text files. No binary lock-in. |
| **Reversibility (No Framework Lock-In)** | PSL describes *what* the system does (types, invariants, flows, state machines, routes, entities) independently of Swift, TypeScript, Python, or Go. Switching target stacks later requires zero changes to the architecture blueprint. |
| **Don’t Live with Broken Windows** | `BlueprintLinter` runs continuously on every edit and before every compile, catching dangling nodes, empty intents, unnamed branches, missing error handlers, and circular blueprint dependencies immediately. |
| **Good-Enough Software & Incremental Extensibility** | Start with **6 crisp, battle-tested V1 shapes** covering 90%+ of software architectures, backed by a clean JSON `ShapeCatalog` extension seam so specialized shapes (`cache`, `queue`, `scheduler`, `auth_guard`, `llm_node`) drop in cleanly later. |

---

## 3. Primary User Journeys (State Machine)

```mermaid
stateDiagram-v2
    [*] --> NewProject: "File -> New Architecture Project / MCP init"
    NewProject --> EmptyCanvas: "git init + .verbinal-code/ scaffolded"
    EmptyCanvas --> Authoring: "Place shapes from ShapeDock or MCP"
    Authoring --> Authoring: "Connect ports / edit Intent & Contracts"
    Authoring --> Linting: "Live BlueprintLinter check"
    Linting --> Authoring: "Fix highlighted spec gaps"
    Linting --> Compiled: "Compile -> spec/*.psl + IMPLEMENTATION_PLAN.md + CodeFlow"
    Compiled --> ReplayFlow: "Play Blueprint as CodeFlow"
    ReplayFlow --> Compiled: "Exit preview"
    Compiled --> AgentBuild: "External AI Agent consumes MCP get_build_packet"
    AgentBuild --> Converged: "Real files written -> Ghost morphs to Solid + Rules verified"
    Converged --> Authoring: "Evolve architecture for next feature"
```

### Key UX Acceptance Criteria (Testable in QA)
1. **5-Second Understanding Test:** A developer who has never used Architecture Mode opens a blueprint and immediately identifies: (a) what each shape’s role is, (b) which direction data flows, (c) which shapes are planned ghosts vs. implemented solids, and (d) whether any spec gaps remain.
2. **Zero-Clip Card Guarantee:** Opening a `BlueprintCard` on any shape near the bottom, left, right, or top of the viewport always clamps cleanly inside the canvas safe area (respecting the bottom status bar, `ShapeDock`, and `CodeFlowPlayer`).
3. **Human ↔ AI Symmetry:** Any chain created by clicking in the UI produces the exact same `architecture.json` and compiled `spec/*.psl` as creating it via MCP tools, and vice versa.
