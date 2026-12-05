# 07 — Tracer-Bullet Roadmap, File Manifest & Verification Matrix

> Previous: [06 — 3D Rendering & Authoring UI](./06-3d-rendering-and-authoring-ui.md) · Back to [Plan Index](./README.md)

Following **The Pragmatic Programmer’s Tracer Bullet** discipline, delivery is split into **4 vertical, independently testable phases**. Every phase compiles cleanly, ships passing tests, and delivers immediate end-to-end value without speculative dead code.

---

## 1. Phase-by-Phase Delivery Plan

### Phase 1 — Tracer Bullet: Core Model, Extensible Catalog, Git Init & PSL Compilers
**Goal:** A complete, headless, unit-tested engine that initializes a new git repository, validates a shape chain, and deterministically compiles `.verbinal-code/architecture.json` into `spec/*.psl`, `spec/ARCHITECTURE.md`, `spec/IMPLEMENTATION_PLAN.md`, `DependencyRuleSet`, and `CodeFlowSpec`.

- **New Files:**
  - `native/Sources/VerbinalCode/Core/ShapeCatalog.swift` — built-in 6 V1 archetypes + project/global JSON loader (surfacing parse errors cleanly).
  - `native/Sources/VerbinalCode/Core/BlueprintModel.swift` — `BlueprintGraph`, `BlueprintNode`, `BlueprintEdge`, `BlueprintContracts`, `BlueprintStatus`.
  - `native/Sources/VerbinalCode/Resources/Shapes/{entry,process,store,decision,view,external}.json` — V1 core palette + dedicated System Prompts.
  - `native/Sources/VerbinalCode/MetaRepo/BlueprintStore.swift` — confined deterministic read/write via `RepoPaths.write`.
  - `native/Sources/VerbinalCode/Git/GitInit.swift` — sandbox-safe `git init` + initial commit via `SystemGitRunner`.
  - `native/Sources/VerbinalCode/Analysis/BlueprintLinter.swift` — rules `BP-E01`..`BP-E04` & `BP-W01`..`BP-W07`.
  - `native/Sources/VerbinalCode/Analysis/PSLCompiler.swift` — deterministic `spec/flows/*.psl`, `spec/interfaces/contracts.psl`, `spec/modules/*.psl`.
  - `native/Sources/VerbinalCode/Analysis/PlanCompiler.swift` — `spec/ARCHITECTURE.md`, `spec/IMPLEMENTATION_PLAN.md`, `BuildPlan`, `BuildPacket`, plus `RuleDeriver` (`DependencyRuleSet`) & `FlowDeriver` (`CodeFlowSpec`).
- **Definition of Done (Phase 1):**
  - Unit tests build the 4-shape Sign-Up chain (`△ → ▭ → ⌭ → ◇`), verify `BlueprintLinter` catches missing error paths / unnamed branches, compile twice and assert **0-byte diff**, and verify `GitInit` produces a valid git repo with 1 clean commit (and degrades cleanly when `git` is mocked unavailable).

---

### Phase 2 — Full MCP Tool Surface (Agent-First Authoring & Build Consumption)
**Goal:** Any MCP-connected AI assistant can initialize an architecture project, co-author shapes/chains, register custom shapes, lint, compile PSL specs, and later pull `get_build_plan` / `get_build_packet` — all governed by Verbinal Code’s existing `AgentSession`, `SessionApprovals`, `Proposals`, and `SessionLog`.

- **New / Updated Files:**
  - `native/Sources/VerbinalCode/MCP/BlueprintTools.swift` — registers all 13 MCP tools under area `"blueprint"` (`init_architecture_project`, `list_shape_catalog`, `register_shape_type`, `get_blueprint`, `add_blueprint_node`, `update_blueprint_node`, `remove_blueprint_node`, `connect_blueprint_nodes`, `lint_blueprint`, `compile_blueprint`, `get_build_plan`, `get_build_packet`, `verify_blueprint`).
  - `native/Sources/VerbinalCode/MCP/AppActions.swift` — wire `blueprint` actions + enable `add_blueprint_node` / `update_blueprint_node` / `connect_blueprint_nodes` inside `apply_changes` atomic batches.
- **Definition of Done (Phase 2):**
  - End-to-end MCP integration test creates a temp project via `init_architecture_project`, constructs the Sign-Up chain via a single `apply_changes` batch, runs `lint_blueprint` + `compile_blueprint`, reads back `get_build_plan` and `get_build_packet("account_store")`, and verifies all `spec/*.psl` files exist and match golden fixtures.

---

### Phase 3 — 3D Ghost Blueprint Canvas & Norman-Grounded Authoring UI
**Goal:** Humans can visually design, wire, edit, lint, and compile shape chains directly inside Verbinal Code’s 3D viewport with full parity against MCP.

- **New / Updated Files:**
  - `native/Sources/VerbinalCode/Scene/BoardScene.swift` — render blueprint nodes (`ghost` vs. `solid`), port signifier beads, and blueprint chain arcs via `EdgePass`.
  - `native/Sources/VerbinalCode/Render/Shaders.swift` — translucent holographic wireframe/rim shader branch driven by per-instance `ghostFactor` + `inProgress` pulse.
  - `native/Sources/VerbinalCode/Render/ScenePicker.swift` — hit-testing for `bp:<nodeId>` and `bp-port:<nodeId>:<port>`.
  - `native/Sources/VerbinalCode/Shell/NewArchitectureSheet.swift` — `File ▸ New Architecture Project…` modal sheet.
  - `native/Sources/VerbinalCode/Shell/ShapeDock.swift` — bottom floating 6-shape + custom palette with `+ Custom` and `Compile Spec`.
  - `native/Sources/VerbinalCode/Shell/BlueprintCard.swift` — viewport-clamped popover (System Prompt viewer/override, plain-English Intent editor, Contracts editor, live PSL preview, lint badges).
  - `native/Sources/VerbinalCode/App/AppModel.swift` & `ContentView.swift` — Blueprint HUD pill (`Blueprint · N shapes · M gaps ⌄`), `Blueprint | Code | Both` toggle, `KEY` entries, and `Pointable` registrations.
- **Definition of Done (Phase 3):**
  - Live Visual QA pass (mandatory `capture_view` inspection!) verifying:
    - Empty new project opens with starter cue + `ShapeDock` (zero blank-void confusion).
    - Placing and wiring 4 shapes renders crisp ghost silhouettes, port beads, and animated preview edges.
    - Opening `BlueprintCard` at all 4 viewport corners never clips off-screen or behind the bottom status bar / `ShapeDock`.
    - Clicking `Open .psl` opens the compiled `.psl` file immediately in the right-hand `Code` tab.

---

### Phase 4 — Blueprint ↔ Live CodeWorld Convergence & Verification
**Goal:** Close the loop so the architecture stays alive while AI agents or humans implement real code in the repository.

- **New / Updated Files:**
  - `native/Sources/VerbinalCode/Analysis/BlueprintVerifier.swift` — matches `boundPaths` against live `CodeGraph` + `DependencyRuleSet` verdicts (`check_dependencies`), auto-advancing visual readiness (`planned` → `inProgress` → `implemented` → `verified`).
  - `native/Sources/VerbinalCode/App/AppModel.swift` — re-runs `BlueprintVerifier` inside the existing `ChangeBatcher` / `WatchController` live-reload cycle.
  - `native/Sources/VerbinalCode/Shell/BlueprintCard.swift` — displays live bound file count, test presence, and any red dependency rule breaks right on the shape card + 1-click **"Play as CodeFlow"**.
- **Definition of Done (Phase 4):**
  - Test scenario simulating an external agent creating files for `entry_signup` and `validate_access`: ghost silhouettes automatically solidify into 3D buildings with `GitGlow`, adding an illegal import from `account_store → entry_signup` lights up red via `DependencyRuleSet`, and `verify_blueprint` reports the exact offending file pair.

---

## 2. Verification & QA Test Matrix

| Layer | Test Type | Key Assertions |
| :--- | :--- | :--- |
| `ShapeCatalog` | Unit | Built-in 6 shapes load; project `.verbinal-code/shapes/*.json` overrides built-in; invalid JSON surfaces `problem` instead of crashing or disappearing. |
| `BlueprintLinter` | Unit | Triggers every rule (`BP-E01`..`BP-E04`, `BP-W01`..`BP-W07`) accurately; zero false positives on valid Sign-Up chain. |
| `PSLCompiler` & `PlanCompiler` | Golden / Determinism | Compiling twice produces identical bytes; all PSL blocks follow `szautkin/psl` grammar (`MODULE`, `INTERFACE`, `ENTITY`, `REPOSITORY`, `FLOW`, `ERROR AT`, `INVARIANT`). |
| `GitInit` | Integration | Real sandbox-safe `git init` + commit via `SystemGitRunner`; graceful fallback when `git` is absent; refuses non-empty target folders. |
| `BlueprintTools` (MCP) | Integration | Atomic `apply_changes` rollback on invalid shape ID; `compile_blueprint` refuses `BP-E*` errors cleanly; `get_build_packet` embeds full role system prompt + neighbor contracts. |
| 3D & UI | Visual QA (`capture_view`) | Ghost vs. solid contrast, port affordances, `BlueprintCard` safe-area clamping at bottom/sides, `KEY` accuracy, `Center & Fit` framing. |

---

## 3. Explicit Non-Goals (Keeping V1 Focused & Pragmatic)

To protect simplicity and velocity, V1 explicitly **does NOT** include:
- **No built-in LLM API client or API-key management** inside Verbinal Code (100% MCP-driven).
- **No stack-specific code generator templates** (e.g., no hardcoded React/FastAPI emitters in Verbinal Code — PSL specs remain framework-neutral; external AI agents translate PSL to whichever stack the user chooses).
- **No freeform diagramming bloat** (no arbitrary sticky-note shapes, UML class-box editors, or 40-icon palettes — stay strictly within the PSL shape grammar + extensible JSON catalog).
- **No bidirectional hand-edited `.psl` → `architecture.json` parser in V1** (DRY: `architecture.json` is the single editable source of truth; `spec/*.psl` is a clean compiled artifact clearly stamped as generated. Bidirectional PSL parsing can be a Phase 5 enhancement once `ParserKit` adds a Tree-sitter PSL grammar!).

---

## 4. Risk Register & Mitigations

| Risk | Likelihood | Mitigation |
| :--- | :---: | :--- |
| **Users hand-edit generated `spec/*.psl` and lose edits on recompile** | Medium | Stamp clear header `-- GENERATED FROM .verbinal-code/architecture.json`, detect dirty hand-edits via content hash before overwriting in `compile_blueprint`, and warn/ask before clobbering. |
| **App Sandbox blocks `git init` or folder creation** | Medium | Always use `NSOpenPanel` / security-scoped bookmarks for user-picked folders and `SystemGitRunner.gitPath` (never `/usr/bin/git`). |
| **3D Ghost nodes look muddy against neutral grey sky** | Medium | Give ghost shapes high-contrast luminous rim edges (reusing `BloomPass` / `PlateGlowPass`) + crisp floating HUD pills (`△ Sign-Up Entry · PLANNED`). |
| **Over-specification friction slows quick brainstorming** | High | Only hard structural errors (`BP-E01`..`BP-E04`) block compilation; missing contracts/error policies are calm amber warnings (`BP-W*`) so users can sketch fast and refine iteratively. |
